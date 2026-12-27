import MacroHarness
import MacsSharedSwiftUI
import MacsSharedCore
import Observation
import SwiftUI

/// Restarting a session from the phone, as the Mac's Restart does: a live session asks
/// first with the Mac's own question (MacsShared's `RestartQuestion`); an ended one
/// restarts at once. The restart itself is the harness's stop and start
/// (`HarnessConnection.restart`); `done` gets the new session's id.
@MainActor
@Observable
final class RestartFlow {
  /// A restart waiting for the user's yes.
  struct Pending {
    let question: RestartQuestion
    let target: HarnessConnection.RestartTarget
    let harness: HarnessConnection
    let done: @MainActor (HarnessSessionID) -> Void
  }

  /// The question on screen, if any.
  var pending: Pending?
  /// Why the last restart failed, for the alert.
  var failure: String?
  private(set) var inFlight = false

  /// What the question cares about in a session's status: an ask open, ended, or live.
  nonisolated static func situation(_ status: SessionStatusKind?) -> RestartQuestion.Situation {
    switch status {
    case .approval?: .approval
    case .waiting?: .waiting
    case .exited?, .failed?, nil: .ended
    default: .running
    }
  }

  /// What to ask before restarting `target`, titled `title`: the Mac's question for an
  /// agent session; for a terminal, that its shell is hung up. Nil once it has ended.
  nonisolated static func question(
    _ target: HarnessConnection.RestartTarget, title: String, status: SessionStatusKind?
  ) -> RestartQuestion? {
    let situation = situation(status)
    guard target.kind == HarnessKinds.terminal else {
      return RestartQuestion.session(title, situation: situation)
    }
    guard situation != .ended else { return nil }
    return RestartQuestion(
      title: "\u{201C}\(title)\u{201D} is still active.",
      message:
        "Restarting hangs up its shell for everyone watching it, the Mac included, and starts a new one in the same place."
    )
  }

  /// Starts a restart of `target`, titled `title`: asks first unless `status` has ended.
  func begin(
    _ target: HarnessConnection.RestartTarget, title: String, status: SessionStatusKind?,
    on harness: HarnessConnection, done: @escaping @MainActor (HarnessSessionID) -> Void = { _ in }
  ) {
    guard !inFlight else { return }
    if let question = Self.question(target, title: title, status: status) {
      pending = Pending(question: question, target: target, harness: harness, done: done)
    } else {
      Task { await perform(target, on: harness, done: done) }
    }
  }

  /// The user said yes.
  func confirm(_ pending: Pending) async {
    self.pending = nil
    await perform(pending.target, on: pending.harness, done: pending.done)
  }

  private func perform(
    _ target: HarnessConnection.RestartTarget, on harness: HarnessConnection,
    done: @MainActor (HarnessSessionID) -> Void
  ) async {
    guard !inFlight else { return }
    inFlight = true
    defer { inFlight = false }
    // Where the hub offers `restart-agent` for a running session, it restarts the agent in
    // place, mid-turn too, and the session's screens follow its `replaced_by`; no new id
    // comes here, so `done` isn't called.
    if harness.canRestartInPlace(target) {
      if let refusal = await harness.restartAgent(target.session) { failure = refusal }
      return
    }
    switch await harness.restart(target) {
    case .success(let session): done(session)
    case .failure(let failure): self.failure = failure.message
    }
  }
}

extension View {
  /// The restart question (the Mac's own words) and the alert for a failed restart.
  /// Alerts, not confirmation dialogs: iOS 26 shows those as a popover with no Cancel.
  func restartAlerts(_ flow: RestartFlow) -> some View {
    self
      .alert(
        flow.pending?.question.title ?? "",
        isPresented: Binding(get: { flow.pending != nil }, set: { if !$0 { flow.pending = nil } }),
        presenting: flow.pending
      ) { pending in
        Button("Cancel", role: .cancel) {}
        Button(pending.question.confirmButton, role: .destructive) {
          Task { await flow.confirm(pending) }
        }
      } message: { pending in
        Text(pending.question.message)
      }
      .alert(
        "Couldn\u{2019}t restart",
        isPresented: Binding(get: { flow.failure != nil }, set: { if !$0 { flow.failure = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(flow.failure ?? "")
      }
  }
}
