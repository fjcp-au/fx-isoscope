import Foundation
import NanoChat

/// A nanoagent's answer with tools (a repo attached): the request goes out without streaming,
/// with the tools; while the model calls tools, each is run and its result sent back, until the
/// model answers in words (or `maxTurns`). Anthropic's Messages API and the OpenAI-compatible
/// Chat Completions API alike, over the same `NanoTransport` as the streaming clients. The
/// messages are plain JSON dictionaries: tool turns are never saved, only the final words.
@MainActor
struct NanoToolLoop {
  let provider: NanoProvider
  let model: String
  let key: String?
  let transport: any NanoTransport
  let system: String
  let tools: [NanoToolSpec]
  var maxTurns = 25
  /// The most tokens of one reply: room for a whole file in a write-file call.
  var maxTokens = 16000

  struct Outcome {
    var text = ""
    var stopReason: NanoStopReason?
    var usage = NanoUsage()
    /// Each call made, in a few words, in order.
    var calls: [String] = []
  }

  /// The outcome so far, kept up to date as the loop goes, so a caller still has the words,
  /// usage and calls of a run that ends in an error or a Stop.
  @MainActor
  final class Record {
    var outcome = Outcome()
  }

  /// What a call cut off at the token limit gets back, instead of being run: its input may be
  /// incomplete (a half-written file).
  static let cutOffCallResult =
    "Cut off at the token limit, so not run: write the file in smaller edits."

  /// Runs the loop. `execute` runs one call; `progress` is told the text so far and the call
  /// under way. Throws `NanoError` for the provider's errors, `CancellationError` when stopped;
  /// `record` then still holds the outcome so far. A reply cut off at the token limit runs none
  /// of its calls: each is answered with `cutOffCallResult`.
  func run(
    history: [NanoMessage],
    record: Record? = nil,
    execute: @MainActor (NanoToolCall) async -> (text: String, isError: Bool),
    progress: @MainActor (_ text: String, _ step: String?) -> Void
  ) async throws -> Outcome {
    if provider.requiresKey && (key ?? "").isEmpty { throw NanoError.noKey }
    var outcome = Outcome() {
      didSet { record?.outcome = outcome }
    }
    var messages: [[String: Any]] = history.filter { !$0.text.isEmpty }.map {
      ["role": $0.role == .user ? "user" : "assistant", "content": Self.content($0, kind: provider.kind)]
    }
    if provider.kind == .openAICompatible {
      messages.insert(["role": "system", "content": system], at: 0)
    }
    for _ in 0..<maxTurns {
      try Task.checkCancellation()
      let body = try await post(messages: messages)
      let reply = try Self.parse(body, kind: provider.kind)
      if let usage = reply.usage { outcome.usage = Self.adding(outcome.usage, usage) }
      if !reply.text.isEmpty {
        outcome.text += (outcome.text.isEmpty ? "" : "\n\n") + reply.text
      }
      outcome.stopReason = reply.stopReason
      guard !reply.calls.isEmpty else { return outcome }
      messages.append(reply.assistantMessage)
      var results: [[String: Any]] = []
      let cutOff = reply.stopReason == .maxTokens
      for call in reply.calls {
        try Task.checkCancellation()
        let result: (text: String, isError: Bool)
        if cutOff {
          result = (Self.cutOffCallResult, true)
        } else {
          let step = RepoTools.summary(call)
          outcome.calls.append(step)
          progress(outcome.text, step)
          result = await execute(call)
        }
        switch provider.kind {
        case .anthropic:
          var block: [String: Any] = ["type": "tool_result", "tool_use_id": call.id, "content": result.text]
          if result.isError { block["is_error"] = true }
          results.append(block)
        case .openAICompatible:
          messages.append(["role": "tool", "tool_call_id": call.id, "content": result.text])
        }
      }
      if provider.kind == .anthropic { messages.append(["role": "user", "content": results]) }
      progress(outcome.text, nil)
    }
    outcome.text += (outcome.text.isEmpty ? "" : "\n\n")
      + "(Stopped after \(maxTurns) rounds of tools: say \"go on\" to carry on.)"
    outcome.stopReason = .other
    return outcome
  }

  // MARK: The request

  /// A stored message as the provider takes it (scki 6.31.0's `modelContent`): its text, then
  /// its app's lines (`context`, the `[now: …]` it was sent at) in a `<turn-context>` block;
  /// text blocks for Anthropic, one joined string for an OpenAI-compatible provider. A message
  /// with no context is its text alone, as before.
  static func content(_ message: NanoMessage, kind: NanoProviderKind) -> Any {
    let content = message.modelContent
    switch kind {
    case .anthropic:
      guard content.blocks.count > 1 else { return message.text }
      return content.blocks.map { ["type": "text", "text": $0] as [String: Any] }
    case .openAICompatible:
      return content.text
    }
  }

  /// Two rounds' usage together, count by count: a count neither has stays unknown (nil).
  static func adding(_ one: NanoUsage, _ other: NanoUsage) -> NanoUsage {
    func sum(_ a: Int?, _ b: Int?) -> Int? { a == nil && b == nil ? nil : (a ?? 0) + (b ?? 0) }
    return NanoUsage(
      inputTokens: sum(one.inputTokens, other.inputTokens), outputTokens: sum(one.outputTokens, other.outputTokens),
      cacheReadTokens: sum(one.cacheReadTokens, other.cacheReadTokens),
      cacheWriteTokens: sum(one.cacheWriteTokens, other.cacheWriteTokens))
  }

  /// The messages with Anthropic's prompt-cache breakpoint on the last block of the last one
  /// (as scki's streaming `AnthropicClient` puts it, 1.146.0): the tools, the system prompt and
  /// every message up to it are cached, so the next round, and the next answer, read them from
  /// the cache. A text content becomes one text block to carry it.
  static func withCacheBreakpoint(_ messages: [[String: Any]]) -> [[String: Any]] {
    guard var last = messages.last else { return messages }
    var blocks: [[String: Any]]
    if let text = last["content"] as? String {
      blocks = [["type": "text", "text": text]]
    } else if let content = last["content"] as? [[String: Any]], !content.isEmpty {
      blocks = content
    } else {
      return messages
    }
    blocks[blocks.count - 1]["cache_control"] = ["type": "ephemeral"]
    last["content"] = blocks
    var marked = messages
    marked[marked.count - 1] = last
    return marked
  }

  /// The request's JSON body, for one round.
  func requestBody(messages: [[String: Any]]) -> [String: Any] {
    switch provider.kind {
    case .anthropic:
      return [
        "model": model, "max_tokens": maxTokens, "system": system, "messages": Self.withCacheBreakpoint(messages),
        "tools": tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] },
      ]
    case .openAICompatible:
      return [
        "model": model, "messages": messages,
        "tools": tools.map {
          ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.schema]]
        },
      ]
    }
  }

  private func post(messages: [[String: Any]]) async throws -> String {
    var request: URLRequest
    switch provider.kind {
    case .anthropic:
      request = URLRequest(url: provider.endpoint("messages"))
      if let key, !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
      request.setValue(AnthropicClient.apiVersion, forHTTPHeaderField: "anthropic-version")
    case .openAICompatible:
      request = URLRequest(url: provider.endpoint("chat/completions"))
      if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
    }
    request.httpMethod = "POST"
    request.timeoutInterval = 300
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONSerialization.data(withJSONObject: requestBody(messages: messages))
    let response: NanoHTTPResponse
    do {
      response = try await transport.open(request)
    } catch let error as NanoError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw NanoError.network(Self.scrub(error.localizedDescription, key: key))
    }
    var lines: [String] = []
    do {
      for try await line in response.lines { lines.append(line) }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw NanoError.network(Self.scrub(error.localizedDescription, key: key))
    }
    let body = lines.joined(separator: "\n")
    guard (200..<300).contains(response.status) else {
      throw Self.error(status: response.status, body: Self.scrub(body, key: key), headers: response.headers)
    }
    return body
  }

  static func scrub(_ text: String, key: String?) -> String {
    guard let key, !key.isEmpty else { return text }
    return text.replacingOccurrences(of: key, with: "•••")
  }

  /// A failed request's error, from its status and the body's message.
  static func error(status: Int, body: String, headers: [String: String] = [:]) -> NanoError {
    var message = body
    if let data = body.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      if let error = json["error"] as? [String: Any], let text = error["message"] as? String {
        message = text
      } else if let text = json["message"] as? String {
        message = text
      }
    }
    switch status {
    case 401, 403: return .keyRefused
    case 429, 529:
      let retry = headers.first { $0.key.lowercased() == "retry-after" }.flatMap { TimeInterval($0.value) }
      return .rateLimited(retryAfter: retry)
    default:
      let lower = message.lowercased()
      if status == 400 || status == 413,
        lower.contains("too long") || lower.contains("context length") || lower.contains("context window")
          || lower.contains("maximum context")
      {
        return .contextTooLong
      }
      return .other(status: status, message: String(message.prefix(500)))
    }
  }

  // MARK: The reply

  struct Reply {
    var text = ""
    var calls: [NanoToolCall] = []
    var stopReason: NanoStopReason?
    var usage: NanoUsage?
    /// The model's message as it goes back in the next round.
    var assistantMessage: [String: Any] = [:]
  }

  /// Either API's stop reason (scki's own mapping isn't public); a tool call's is the end of a turn.
  static func stopReason(_ reason: String) -> NanoStopReason {
    switch reason {
    case "end_turn", "stop_sequence", "stop", "tool_use", "tool_calls": .endTurn
    case "max_tokens", "length": .maxTokens
    case "refusal", "content_filter": .refusal
    default: .other
    }
  }

  /// Reads one reply: its words, its tool calls, why it stopped, and its usage.
  static func parse(_ body: String, kind: NanoProviderKind) throws -> Reply {
    guard let data = body.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw NanoError.other(status: nil, message: "The provider's reply wasn't JSON: \(body.prefix(200))")
    }
    var reply = Reply()
    switch kind {
    case .anthropic:
      let content = json["content"] as? [[String: Any]] ?? []
      for block in content {
        switch block["type"] as? String {
        case "text":
          if let text = block["text"] as? String, !text.isEmpty {
            reply.text += (reply.text.isEmpty ? "" : "\n\n") + text
          }
        case "tool_use":
          reply.calls.append(
            NanoToolCall(
              id: block["id"] as? String ?? UUID().uuidString, name: block["name"] as? String ?? "",
              input: block["input"] as? [String: Any] ?? [:]))
        default:
          break
        }
      }
      reply.assistantMessage = ["role": "assistant", "content": content]
      if let reason = json["stop_reason"] as? String {
        reply.stopReason = stopReason(reason)
      }
      if let usage = json["usage"] as? [String: Any] {
        reply.usage = NanoUsage(
          inputTokens: usage["input_tokens"] as? Int, outputTokens: usage["output_tokens"] as? Int,
          cacheReadTokens: usage["cache_read_input_tokens"] as? Int,
          cacheWriteTokens: usage["cache_creation_input_tokens"] as? Int)
      }
    case .openAICompatible:
      let choice = (json["choices"] as? [[String: Any]])?.first ?? [:]
      let message = choice["message"] as? [String: Any] ?? [:]
      reply.text = message["content"] as? String ?? ""
      for call in message["tool_calls"] as? [[String: Any]] ?? [] {
        let function = call["function"] as? [String: Any] ?? [:]
        let arguments = function["arguments"] as? String ?? "{}"
        let input =
          (arguments.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
          ?? [:]
        reply.calls.append(
          NanoToolCall(
            id: call["id"] as? String ?? UUID().uuidString, name: function["name"] as? String ?? "", input: input))
      }
      var assistant: [String: Any] = ["role": "assistant", "content": message["content"] as? String ?? NSNull()]
      if let calls = message["tool_calls"] { assistant["tool_calls"] = calls }
      reply.assistantMessage = assistant
      if let reason = choice["finish_reason"] as? String {
        reply.stopReason = stopReason(reason)
      }
      if let usage = json["usage"] as? [String: Any] {
        // As scki's streaming client reads it: the prompt's tokens include the cached ones.
        reply.usage = NanoUsage(
          inputTokens: usage["prompt_tokens"] as? Int, outputTokens: usage["completion_tokens"] as? Int,
          cacheReadTokens: (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int)
      }
    }
    return reply
  }
}
