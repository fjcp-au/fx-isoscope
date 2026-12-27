import Foundation
import NanoChat
import Observation

/// The user's say before a nanoagent pushes (commits and pulls go ahead without one): the question
/// the conversation's screen shows as a sheet, answered by Allow or Cancel. A Stop while it is
/// asked counts as Cancel, and so do swiping the sheet away and a newer question; the audit
/// record keeps them apart (`onEvent`).
@MainActor
@Observable
final class PushConfirmation {
  struct Question: Identifiable, Equatable {
    let id = UUID()
    let repo: String
    /// The last commit message this conversation made, when it made one.
    let message: String?
  }

  /// What the audit record hears: a question shown, and how it ended and after how long.
  enum Event: Equatable {
    case asked(Question)
    case ended(Question, NanoAuditPushOutcome, waited: TimeInterval)
  }

  /// The question on screen; nil when none is asked.
  private(set) var question: Question?
  @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?
  @ObservationIgnored private var askedAt = Date()
  /// The last commit message `guarded` let through, shown with the next push's question.
  @ObservationIgnored private(set) var lastCommitMessage: String?
  /// Told when a question is shown and when it ends (the session's audit record).
  @ObservationIgnored var onEvent: (@MainActor (Event) -> Void)?

  /// What the push tool returns when the user says no: an error, so the agent tells him and carries on.
  static let declined = "Error: The user declined the push, so nothing was pushed. Tell him, and carry on."

  /// Asks, and waits for the answer: true to push. False when cancelled, stopped, or replaced by another question.
  func ask(repo: String, message: String?) async -> Bool {
    answer(false, outcome: .replaced)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        guard !Task.isCancelled else {
          continuation.resume(returning: false)
          return
        }
        self.continuation = continuation
        let asked = Question(repo: repo, message: message)
        question = asked
        askedAt = Date()
        onEvent?(.asked(asked))
      }
    } onCancel: {
      Task { @MainActor in self.answer(false, outcome: .stopped) }
    }
  }

  /// Runs a git command, asking first for a push: `run` is never called when the user declines.
  func guarded(
    _ command: WorkingCopyCommand, repo: String, message: String?,
    run: @MainActor () async -> String
  ) async -> String {
    if command == .push {
      guard await ask(repo: repo, message: lastCommitMessage) else { return Self.declined }
    }
    let result = await run()
    // Only a commit that went through is the one a push would carry.
    if command == .commit, result == "Done." { lastCommitMessage = message }
    return result
  }

  /// The user's answer (Allow or Cancel); nothing when no question is asked.
  func answer(_ allow: Bool) {
    answer(allow, outcome: allow ? .allowed : .cancelled)
  }

  /// The question ends: Allow, or a no that `outcome` names (Cancel, a Stop, a swipe-away, a
  /// newer question). Nothing when no question is asked.
  func answer(_ allow: Bool, outcome: NanoAuditPushOutcome) {
    if let asked = question {
      onEvent?(.ended(asked, allow ? .allowed : outcome, waited: Date().timeIntervalSince(askedAt)))
    }
    question = nil
    continuation?.resume(returning: allow)
    continuation = nil
  }
}
