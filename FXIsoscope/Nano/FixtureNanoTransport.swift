import Foundation
import NanoChat

/// A pretend Anthropic, for the demo and the UI tests (no real key, no network). It answers
/// a streamed request with a canned answer, and the words in the last message pick another:
///
/// - `slow`: the answer comes piece by piece, half a second apart (time to press Stop)
/// - `flaky`: the first such message gets a 529 (busy); the next gets the answer
/// - `overload`: always a 529
/// - `toolong`: a 413, "too long for the model"
/// - `markdown`: an answer with a code block and a table
actor FixtureNanoTransport: NanoTransport {
  private var flakyFailed = false
  private(set) var requests: [URLRequest] = []

  func open(_ request: URLRequest) async throws -> NanoHTTPResponse {
    requests.append(request)
    if request.url?.path.hasSuffix("/models") == true {
      return Self.response(200, lines: [Self.modelsBody])
    }
    let text = Self.lastUserText(in: request.httpBody).lowercased()
    if text.contains("overload") { return Self.busy() }
    if text.contains("flaky"), !flakyFailed {
      flakyFailed = true
      return Self.busy()
    }
    if text.contains("toolong") {
      return Self.response(
        413,
        lines: [
          #"{"type":"error","error":{"type":"request_too_large","message":"Request exceeds the maximum size."}}"#
        ])
    }
    if text.contains("markdown") { return Self.streaming(Self.markdownPieces, delay: nil) }
    if text.contains("slow") { return Self.streaming(Self.slowPieces, delay: .milliseconds(500)) }
    return Self.streaming(["Hello", " from the", " fixture."], delay: nil)
  }

  // MARK: Canned answers

  static let modelsBody =
    #"{"data":[{"id":"claude-demo-large","display_name":"Claude Demo Large","created_at":"2026-05-01T00:00:00Z","type":"model"},{"id":"claude-demo-small","display_name":"Claude Demo Small","created_at":"2026-02-01T00:00:00Z","type":"model"}],"has_more":false,"last_id":"claude-demo-small"}"#

  static let markdownPieces = [
    "Here is some code:\n\n```swift\nlet answer = 42\n```\n\n",
    "| Name | Value |\n|------|-------|\n| one  | 1     |\n| two  | 2     |\n",
  ]

  static let slowPieces = (1...20).map { "word\($0) " }

  // MARK: Building responses

  private static func response(_ status: Int, lines: [String]) -> NanoHTTPResponse {
    NanoHTTPResponse(
      status: status,
      lines: AsyncThrowingStream { continuation in
        for line in lines { continuation.yield(line) }
        continuation.finish()
      })
  }

  private static func busy() -> NanoHTTPResponse {
    response(
      529, lines: [#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#])
  }

  private static func streaming(_ pieces: [String], delay: Duration?) -> NanoHTTPResponse {
    let lines = AsyncThrowingStream<String, Error> { continuation in
      let task = Task {
        continuation.yield(
          #"data: {"type":"message_start","message":{"id":"msg_f","type":"message","role":"assistant","content":[],"model":"claude-demo-large","stop_reason":null,"usage":{"input_tokens":10,"output_tokens":1}}}"#
        )
        continuation.yield(
          #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
        for piece in pieces {
          if let delay {
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
          }
          continuation.yield(
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"#
              + jsonString(piece) + "}}")
        }
        continuation.yield(#"data: {"type":"content_block_stop","index":0}"#)
        continuation.yield(
          #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":15}}"#
        )
        continuation.yield(#"data: {"type":"message_stop"}"#)
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    return NanoHTTPResponse(status: 200, lines: lines)
  }

  /// `text` as a JSON string literal, quotes included.
  private static func jsonString(_ text: String) -> String {
    guard let data = try? JSONEncoder().encode(text), let string = String(data: data, encoding: .utf8)
    else { return "\"\"" }
    return string
  }

  /// The text of the last user message in an Anthropic request body.
  static func lastUserText(in body: Data?) -> String {
    guard let body,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let messages = object["messages"] as? [[String: Any]],
      let last = messages.last(where: { $0["role"] as? String == "user" })
    else { return "" }
    if let text = last["content"] as? String { return text }
    let blocks = last["content"] as? [[String: Any]] ?? []
    return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
  }
}
