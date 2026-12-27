import Foundation
import MacroHarness
import Observation

/// The phone watching the harness's resume queue (arch's `docs/resume-after-relaunch-design.md`,
/// "The Mac and the phone"; fx-microprotocol's `docs/resume-queue.md`): the `resume` session
/// the harness serves itself, at the macrospace root, after FXMacroscope is relaunched.
///
/// - **Started, or joined:** as the Mac does, the phone joins it when the harness's `hello`
///   lists the kind (a second `start` joins the one running), and keeps it for the
///   connection, so the window list's strip is current. It has no process: it ends when its
///   last watcher leaves.
/// - **No parsing here:** each `event` goes to scki's `ResumeQueue`, which holds the latest
///   snapshot (whole snapshots, never deltas), its words and which buttons are on.
/// - **The queue is the harness's:** Pause, Resume now and Skip send the input, and the
///   change comes back as the next snapshot, so a refused request leaves nothing wrong on
///   screen.
@MainActor
@Observable
final class HarnessResumeWatch {
  let session: HarnessSessionID
  /// What the harness last said; owned by the connection, so the strip keeps it across a
  /// watch made again (a new client).
  let queue: ResumeQueue
  /// The harness has answered the attach.
  private(set) var isAttached = false
  /// The session ended (the harness stopped serving it).
  private(set) var hasEnded = false
  /// Why the phone couldn't watch it (the attach was refused).
  private(set) var problem: String?

  init(session: HarnessSessionID, queue: ResumeQueue) {
    self.session = session
    self.queue = queue
  }

  func receive(_ message: HarnessMessage) {
    // The queue takes the snapshots; anything else on the session is not its business.
    if case .event(_, let payload) = message { queue.receive(payload: payload) }
  }

  func attached() {
    isAttached = true
    problem = nil
  }

  /// The harness no longer counts the phone among the watchers (a new client): the
  /// connection joins the session again, and its snapshot replaces what the queue holds.
  func lostAttachment() {
    isAttached = false
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch the resume queue: \(message)."
  }

  /// The session is closed: requests can't be sent now, and the strip goes.
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    queue.disconnect()
    queue.reset()
  }
}
