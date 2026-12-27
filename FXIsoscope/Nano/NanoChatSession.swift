import Foundation
import MacsShared
import MacsSharedCore
import NanoChat
import Observation
import UIKit

/// One nano conversation, live: its messages, the answer streaming in, and what went wrong.
/// `NanoAgents` keeps these while the app runs, so an answer carries on when its screen is
/// left, and arrives in the background (`beginBackgroundTask`) for as long as iOS allows.
@MainActor
@Observable
final class NanoChatSession: Identifiable {
  private(set) var conversation: NanoConversation
  /// The answer so far while one streams (empty before its first piece); nil when none does.
  private(set) var streamingText: String?
  /// What stopped the last request, shown under the last message with a Retry.
  private(set) var failure: NanoError?
  /// A note that isn't a provider's error (no model chosen, the provider removed).
  private(set) var notice: String?

  /// A constant (not read through `conversation`), so `Identifiable` needs no main-actor hop.
  let id: String
  var isStreaming: Bool { streamingText != nil }

  /// Told of the answer as it comes, with no throttle: the CarPlay voice loop speaks from it.
  @ObservationIgnored var onProgress: (@MainActor (_ answer: Int, _ progress: CarAnswerProgress) -> Void)?
  /// The number the voice loop gave the next answer; each progress report carries the number
  /// its answer started with.
  @ObservationIgnored var answerNumber = 0
  /// A system prompt sent in place of the conversation's own, for the requests made while it is
  /// set: the voice loop's driving rules. Never saved, so the conversation's own prompt (or none)
  /// is what a send from the phone carries once the loop lets go.
  @ObservationIgnored var systemOverride: String?

  /// The question before a push, which the screen shows as a sheet.
  let pushConfirmation = PushConfirmation()

  @ObservationIgnored private weak var agents: NanoAgents?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
  @ObservationIgnored private var lastShown = Date.distantPast
  @ObservationIgnored private var isDeleted = false
  /// This conversation's answer is waiting on a Working Copy command (Working Copy in front).
  @ObservationIgnored private var waitingOnWorkingCopy = false
  /// The audit record's number for the latest answer (`NanoAgents.auditAnswerNumber`), kept
  /// until the next one starts, so a push question's end that comes after the answer's still
  /// joins it; nil when it isn't recorded.
  @ObservationIgnored private var auditAnswer: Int?
  /// Its end is recorded already (a deletion records it before the task ends).
  @ObservationIgnored private var auditAnswerEnded = false
  @ObservationIgnored private var auditStarted = Date()
  /// A Stop (or a deletion) ended the answer: recorded `stopped`, not `cut-off`.
  @ObservationIgnored private var stopRequested = false

  /// How often the streaming text is published to the screen, at most.
  static let publishInterval: TimeInterval = 0.06

  init(conversation: NanoConversation, agents: NanoAgents) {
    self.id = conversation.id
    self.conversation = conversation
    self.agents = agents
    pushConfirmation.onEvent = { [weak self] in self?.recordPush($0) }
  }

  // MARK: What the screen shows

  /// The transcript's rows, in scopekit's `TranscriptRow` shapes, so the harness path's views
  /// draw them: The user's text as a human row, the assistant's as an answer (markdown,
  /// code, tables); under an answer that reported its usage, a `usage:` line with it (the
  /// phone has no hover to put it in). Entry ids rise with the messages, two to a message.
  var rows: [TranscriptRow] {
    conversation.messages.enumerated().flatMap { index, message -> [TranscriptRow] in
      let id = index * 2
      var rows = [
        TranscriptRow(
          id: "\(id)", entry: id,
          kind: message.role == .user ? .human(message.text, context: nil) : .answer(message.text))
      ]
      if message.role == .assistant, let usage = message.usage, let words = Self.usageWords(usage) {
        rows.append(
          TranscriptRow(
            id: "\(id + 1)", entry: id + 1,
            kind: .line(TranscriptLine(label: "usage", detail: words))))
      }
      return rows
    }
  }

  /// A usage in words: "1,234 in, 56 out, 1,000 cache read, 200 cache write", the counts it has
  /// (an OpenAI-compatible provider's "in" includes its cache reads); nil when it has none.
  static func usageWords(_ usage: NanoUsage) -> String? {
    let counts: [(Int?, String)] = [
      (usage.inputTokens, "in"), (usage.outputTokens, "out"), (usage.cacheReadTokens, "cache read"),
      (usage.cacheWriteTokens, "cache write"),
    ]
    let parts = counts.compactMap { count, name in count.map { "\(grouped($0)) \(name)" } }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  private static func grouped(_ count: Int) -> String {
    count.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
  }

  /// The app's lines a message is sent with, in its `<turn-context>`: the time it was sent, then
  /// the usage of the answer before it, so the agent sees what it took and whether the prompt
  /// cache held (1.146.0). The one place a message's context is made (`send`); stored with it,
  /// never recomputed. A `place` line (`placeLine`) goes above `[now: …]`, as MICA puts it.
  static func context(
    now: Date, previous: NanoUsage?, place: String? = nil, in timeZone: TimeZone = .current
  ) -> String {
    var lines = place.map { [$0] } ?? []
    lines.append(NanoMessage.nowLine(now, in: timeZone))
    if let previous, let words = usageWords(previous) {
      lines.append("[usage: your last answer: \(words)]")
    }
    return lines.joined(separator: "\n")
  }

  /// The `[place: …]` line a message carries, and the place the context shows after it: the
  /// place when none was shown yet (a conversation's first message in this run of the app),
  /// or when it moved past the 100 m rule or changed locality or zone (`Place.differs`); the
  /// withdrawal (`goneLine`) once, when a shown place is gone; else no line.
  static func placeLine(_ place: Place?, shown: Place?, gone: PlaceGone) -> (line: String?, shown: Place?) {
    switch (place, shown) {
    case (let place?, let shown?):
      return place.differs(from: shown, level: .precise) ? (place.line(level: .precise), place) : (nil, shown)
    case (let place?, nil):
      return (place.line(level: .precise), place)
    case (nil, let shown?):
      return (Place.goneLine(gone, last: shown), nil)
    case (nil, nil):
      return (nil, nil)
    }
  }

  /// The last message, an answer that was cut off (stopped, or broken off): marked, with Retry.
  var lastAnswerCutOff: Bool {
    guard let last = conversation.messages.last else { return false }
    return last.role == .assistant && last.cutOff
  }

  /// Whether a Retry is on offer: an error under the last message, a cut-off answer, or
  /// a message that never got an answer (stopped before any came).
  var canRetry: Bool {
    guard !isStreaming, let last = conversation.messages.last else { return false }
    return failure != nil || lastAnswerCutOff || last.role == .user
  }

  /// The error in plain words, with what to do about it.
  var failureWords: String? {
    if let notice { return notice }
    guard let failure else { return nil }
    return NanoAgents.words(for: failure)
  }

  /// The provider this conversation talks to, while it is still set up.
  var provider: NanoProvider? { agents?.provider(conversation.providerID) }

  // MARK: Acting

  /// Sends a message and starts the answer. False (and nothing changes) for blank text, while
  /// an answer is streaming, or when the conversation can't be sent yet; the text then stays
  /// in the composer, and `notice` or `failure` says why.
  @discardableResult
  func send(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isStreaming, canSend() else { return false }
    // The date and time it was sent, in the phone's time zone then (scki 6.31.0): stored
    // with the message and sent after it in a `<turn-context>` block, never recomputed;
    // every mode sends this way (plain chat, repo mode, the car). The transcript shows
    // the text alone.
    let now = Date()
    let previous = conversation.messages.last(where: { $0.role == .assistant })?.usage
    // Where the user is (081549), from the phone's own reporter, connected to a Mac or not.
    var placeLine: String?
    if let agents {
      let shown = Self.placeLine(agents.place(), shown: agents.placesShown[id], gone: agents.placeGone())
      placeLine = shown.line
      agents.placesShown[id] = shown.shown
    }
    // The record is opened before the message joins the conversation, so a new
    // conversation's migration doesn't write it as well (201157).
    agents?.recording?.open(conversation)
    let message = NanoMessage.user(
      trimmed, created: now, context: Self.context(now: now, previous: previous, place: placeLine))
    conversation.messages.append(message)
    agents?.recording?.user(message, in: id)
    failure = nil
    notice = nil
    agents?.save(conversation)
    start(promptBytes: trimmed.utf8.count, retry: false)
    return true
  }

  /// Sends the last message again: a cut-off answer is dropped first, so the new one replaces it.
  func retry() {
    guard !isStreaming, canSend() else { return }
    if lastAnswerCutOff { conversation.messages.removeLast() }
    guard let last = conversation.messages.last, last.role == .user else { return }
    failure = nil
    notice = nil
    agents?.save(conversation)
    start(promptBytes: last.text.utf8.count, retry: true)
  }

  /// Stops the answer. What came is kept, marked as cut off.
  func stop() {
    if task != nil { stopRequested = true }
    task?.cancel()
  }

  /// The next messages go to this model. The conversation remembers it.
  func setModel(_ model: String) {
    let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != conversation.model else { return }
    conversation.model = trimmed
    notice = nil
    if !conversation.messages.isEmpty { agents?.save(conversation) }
  }

  /// Sets the system prompt the next messages go with (the car's driving prompt).
  func setSystem(_ system: String?) {
    guard conversation.system != system else { return }
    conversation.system = system
    if !conversation.messages.isEmpty { agents?.save(conversation) }
  }

  /// Ends any answer in progress, for a conversation being deleted.
  func cancelForDeletion() {
    isDeleted = true
    pushConfirmation.answer(false, outcome: .stopped)
    if task != nil {
      stopRequested = true
      recordAnswerEnd(.stopped, why: nil, bytes: streamingText?.utf8.count ?? 0, toolCalls: 0, usage: nil)
    }
    task?.cancel()
    task = nil
    streamingText = nil
    endBackgroundTask()
  }

  private func canSend() -> Bool {
    if conversation.model.isEmpty {
      notice = "Choose a model first: it's in the menu at the top."
      return false
    }
    guard provider != nil else {
      notice = "This conversation's provider was removed from Settings. Start a new conversation."
      return false
    }
    return true
  }

  // MARK: The request

  private func start(promptBytes: Int, retry: Bool) {
    guard let agents, let provider else { return }
    stopRequested = false
    let repo = agents.repos.name(for: id)
    recordPrompt(agents: agents, provider: provider, repo: repo, bytes: promptBytes, retry: retry)
    if repo != nil {
      startWithRepo(agents: agents, provider: provider)
      return
    }
    let client = agents.makeClient(for: provider)
    let key = agents.keys.key(for: provider.id)
    var sent = conversation
    sent.system = systemOverride ?? NanoAgents.phoneSystem(over: conversation.system)
    let number = answerNumber
    streamingText = ""
    lastShown = .distantPast
    beginBackgroundTask()
    Task { await agents.notifier.requestPermissionIfNeeded() }
    task = Task { [weak self] in
      var answer = NanoAnswer()
      var finished = false
      do {
        for try await event in client.stream(sent, apiKey: key) {
          switch event {
          case .text(let piece):
            answer.text += piece
            self?.onProgress?(number, .text(answer.text))
            self?.publish(answer.text)
          case .finished(let reason, let usage):
            answer.stopReason = reason
            answer.usage = usage
            finished = true
          }
        }
      } catch is CancellationError {
        // Stopped: cut off below, with no error.
      } catch {
        answer.error = (error as? NanoError) ?? .network(error.localizedDescription)
      }
      answer.cutOff = !finished
      self?.finish(answer, number: number)
    }
  }

  /// The answer with a repo attached: the tool loop (`NanoToolLoop`), with the repo's files and
  /// Working Copy's git as tools, and its instructions in the system prompt. Only the final words
  /// are kept, with a footnote of the tools used, so later answers know what was done. The
  /// repo's open, the prompt's files and every tool's file work run off the main actor, on the
  /// folder's queue (214637), inside the answer's task, so a Stop while they wait is honoured.
  private func startWithRepo(agents: NanoAgents, provider: NanoProvider) {
    let base = systemOverride ?? NanoAgents.phoneSystem(over: conversation.system)
    let model = conversation.model
    let key = agents.keys.key(for: provider.id)
    let conversationID = id
    let repoName = agents.repos.name(for: id) ?? ""
    let git: @MainActor (WorkingCopyCommand, String?) async -> String = { [weak self, weak agents] command, message in
      guard let confirmation = self?.pushConfirmation else { return "Stopped." }
      let result = await confirmation.guarded(command, repo: repoName, message: message) {
        self?.waitingOnWorkingCopy = true
        defer { self?.waitingOnWorkingCopy = false }
        return await WorkingCopyBridge.shared.run(
          command, key: agents?.workingCopyKey, repo: repoName, message: message)
      }
      // Back from Working Copy: the background time may have been let go while it was in
      // front, so the rest of the answer gets a fresh allowance.
      if let self, self.task != nil { self.beginBackgroundTask() }
      return result
    }
    let history = conversation.messages
    let number = answerNumber
    let commits = CommitState()
    streamingText = ""
    lastShown = .distantPast
    beginBackgroundTask()
    Task { await agents.notifier.requestPermissionIfNeeded() }
    task = Task { [weak self] in
      let access: NanoRepos.Access
      let system: String
      do {
        guard let opened = try await agents.repos.open(for: conversationID) else {
          var answer = NanoAnswer()
          answer.error = .other(status: nil, message: "The repo isn't attached any more.")
          self?.finish(answer, number: number)
          return
        }
        access = opened
      } catch RepoFiles.Failure.cancelled {
        self?.finish(Self.stoppedBeforeTheModel, number: number)
        return
      } catch {
        var answer = NanoAnswer()
        answer.error = .other(
          status: nil, message: (error as? NanoRepos.OpenFailure)?.description ?? error.localizedDescription)
        self?.finish(answer, number: number)
        return
      }
      defer { access.close() }
      do {
        let name = access.name
        system = try await access.queue.perform { files, cancel in
          MicrospaceInstructions.system(repo: name, files: files, cancel: cancel)
        }
      } catch {
        // Only a Stop: the prompt's files are read with `try?`.
        self?.finish(Self.stoppedBeforeTheModel, number: number)
        return
      }
      if Task.isCancelled {
        self?.finish(Self.stoppedBeforeTheModel, number: number)
        return
      }
      let loop = NanoToolLoop(
        provider: provider, model: model, key: key, transport: agents.transport,
        system: base + "\n\n" + system, tools: RepoTools.specs + [PhoneSettingTool.spec])
      let tools = RepoTools(queue: access.queue, git: git)
      var answer = NanoAnswer()
      let record = NanoToolLoop.Record()
      do {
        _ = try await loop.run(
          history: history, record: record,
          execute: { call in
            // The phone's settings (isos-3 step 2), in reach of a repo chat's tool loop.
            let result: (text: String, isError: Bool)
            if call.name == PhoneSettingTool.name {
              result = PhoneSettingTool.run(call.input, settings: agents.settings, agents: agents)
            } else {
              result = await tools.run(call)
            }
            if call.name == RepoTools.Name.gitCommit {
              commits.waiting = result.text.hasPrefix(WorkingCopyBridge.commitWaitingPrefix)
            }
            self?.recordToolCall(call, result: result)
            return result
          },
          progress: { text, step in
            let shown = text + (step.map { (text.isEmpty ? "" : "\n\n") + "_\($0)…_" } ?? "")
            self?.onProgress?(number, .text(text))
            self?.streamingText = shown
          })
      } catch is CancellationError {
        answer.cutOff = true
      } catch {
        answer.error = (error as? NanoError) ?? .network(error.localizedDescription)
        answer.cutOff = true
      }
      // The outcome so far, finished or not: a Stop or an error keeps the words and calls made.
      let outcome = record.outcome
      answer.text = outcome.text
      answer.usage = outcome.usage
      if !answer.cutOff { answer.stopReason = outcome.stopReason }
      // The record's size is the answer's own words, before the footnotes.
      let bytes = answer.text.utf8.count
      if !outcome.calls.isEmpty { answer.text += Self.toolsFootnote(outcome.calls) }
      if commits.waiting { answer.text += Self.commitWaitingFootnote }
      self?.finish(answer, number: number, bytes: bytes, toolCalls: outcome.calls.count)
    }
  }

  /// An answer stopped while the repo opened, or its prompt's files were read: cut off, empty.
  private static var stoppedBeforeTheModel: NanoAnswer {
    var answer = NanoAnswer()
    answer.cutOff = true
    return answer
  }

  /// Whether the answer's last commit is waiting (Working Copy couldn't be opened for it); a
  /// later commit that goes through takes the edits in, so it clears.
  @MainActor
  private final class CommitState {
    var waiting = false
  }

  /// Under an answer whose last commit is waiting: The user is told, whatever the agent says.
  static let commitWaitingFootnote =
    "\n\n_Commit waiting: Working Copy couldn't be opened, so the edits aren't committed yet. They stay in the files and go in with the next commit._"

  /// The tools an answer used, under it: "Tools: read-file AGENTS.md, edit-file …".
  static func toolsFootnote(_ calls: [String]) -> String {
    var seen: [String] = []
    for call in calls where !seen.contains(call) { seen.append(call) }
    let shown = seen.prefix(20).joined(separator: ", ") + (seen.count > 20 ? ", …" : "")
    return "\n\n_Tools: \(shown)_"
  }

  /// The text so far to the screen, at most every `publishInterval`.
  private func publish(_ text: String) {
    let now = Date()
    guard now.timeIntervalSince(lastShown) >= Self.publishInterval else { return }
    lastShown = now
    streamingText = text
  }

  private func finish(_ answer: NanoAnswer, number: Int, bytes: Int? = nil, toolCalls: Int = 0) {
    guard !isDeleted else { return }
    task = nil
    streamingText = nil
    if !answer.isEmpty {
      conversation.messages.append(answer.message())
      agents?.recording?.assistant(answer, in: id)
    }
    if let error = answer.error {
      failure = error
    } else if answer.isEmpty && !answer.cutOff {
      failure = .other(
        status: nil,
        message: answer.stopReason == .refusal
          ? "The model declined to answer." : "The model sent an empty answer.")
    }
    agents?.save(conversation)
    endBackgroundTask()
    var shownBytes: Int?
    if !answer.cutOff, failure == nil, !answer.isEmpty {
      let preview = NanoNotifier.preview(answer.text)
      let shown = agents?.notifier.answerFinished(
        conversationID: conversation.id, title: agents?.title(of: conversation) ?? conversation.title,
        preview: preview)
      if shown == true { shownBytes = preview.utf8.count }
    }
    let outcome: NanoAuditAnswerOutcome =
      failure != nil ? .failed : answer.cutOff ? (stopRequested ? .stopped : .cutOff) : .done
    recordAnswerEnd(
      outcome, why: failure != nil ? failureWords : nil, bytes: bytes ?? answer.text.utf8.count,
      toolCalls: toolCalls, usage: answer.usage)
    if let shownBytes, let agents, let number = auditAnswer {
      agents.recordAudit(.shown(nano: id, answer: number, title: agents.auditTitle(id), bodyBytes: shownBytes))
    }
    onProgress?(number, .finished(text: answer.text, cutOff: answer.cutOff, failure: failureWords))
  }

  // MARK: The audit record

  /// A prompt went: a new answer's number, and its `prompt` entry (sizes only). The mode is the
  /// car's while the voice loop holds the conversation, else whether a repo is attached.
  private func recordPrompt(
    agents: NanoAgents, provider: NanoProvider, repo: String?, bytes: Int, retry: Bool
  ) {
    auditAnswer = agents.auditAnswerNumber(for: id)
    auditAnswerEnded = false
    auditStarted = Date()
    guard let number = auditAnswer else { return }
    let mode: NanoAuditMode = systemOverride != nil ? .car : repo != nil ? .repo : .chat
    agents.recordAudit(
      .prompt(
        nano: id, answer: number, title: agents.auditTitle(id), provider: provider.name,
        model: conversation.model, repo: repo, mode: mode, bytes: bytes, retry: retry))
  }

  /// The answer ended, once: how, its size (never its text), its tool calls and tokens, and how
  /// long it took.
  private func recordAnswerEnd(
    _ outcome: NanoAuditAnswerOutcome, why: String?, bytes: Int, toolCalls: Int, usage: NanoUsage?
  ) {
    guard let agents, let number = auditAnswer, !auditAnswerEnded else { return }
    auditAnswerEnded = true
    agents.recordAudit(
      .answered(
        nano: id, answer: number, title: agents.auditTitle(id), outcome: outcome, why: why,
        bytes: bytes, toolCalls: toolCalls, inputTokens: usage?.inputTokens,
        outputTokens: usage?.outputTokens, ms: Int(Date().timeIntervalSince(auditStarted) * 1000)))
  }

  /// A repo tool ran (`NanoToolLoop`'s `execute`).
  private func recordToolCall(_ call: NanoToolCall, result: (text: String, isError: Bool)) {
    agents?.recording?.tool(call, result: result, in: id)
    guard let agents, let number = auditAnswer else { return }
    agents.recordAudit(
      NanoAuditToolFields.entry(call, result: result, nano: id, answer: number, title: agents.auditTitle(id)))
  }

  /// The push question was shown, or ended.
  private func recordPush(_ event: PushConfirmation.Event) {
    guard let agents, let number = auditAnswer else { return }
    let title = agents.auditTitle(id)
    switch event {
    case .asked(let question):
      agents.recordAudit(
        .asked(
          nano: id, answer: number, title: title, ask: question.id.uuidString.lowercased(),
          repo: question.repo, message: question.message))
    case .ended(let question, let outcome, let waited):
      agents.recordAudit(
        .ended(
          nano: id, answer: number, title: title, ask: question.id.uuidString.lowercased(),
          outcome: outcome, waitedMs: Int(waited * 1000)))
    }
  }

  // MARK: Staying alive in the background

  /// iOS lets the answer carry on for a short while after the app leaves the front.
  private func beginBackgroundTask() {
    endBackgroundTask()
    background = UIApplication.shared.beginBackgroundTask(withName: "nano-answer") { [weak self] in
      MainActor.assumeIsolated { self?.backgroundTimeExpired() }
    }
  }

  /// The time ran out with the answer still coming: it is cut off, kept, and marked, with Retry.
  private func backgroundTimeExpired() {
    // Waiting on Working Copy: the app is suspended rather than the answer cut off; its
    // callback brings FXIsoscope back to the front, and the answer carries on.
    if waitingOnWorkingCopy {
      endBackgroundTask()
      return
    }
    task?.cancel()
  }

  private func endBackgroundTask() {
    guard background != .invalid else { return }
    UIApplication.shared.endBackgroundTask(background)
    background = .invalid
  }
}
