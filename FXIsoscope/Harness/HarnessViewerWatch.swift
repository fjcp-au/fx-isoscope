import Foundation
import MacroHarness
import MicroProtocol
import Observation

/// The phone watching one viewer session through its harness (fx-macroharness's
/// `docs/protocol.md`, "Viewer sessions"; the frames are fx-microprotocol's
/// `docs/viewer-protocol.md`): a read-only view of one file. The harness runs the process
/// that reads the file under the microspace's rules and relays its frames; this hands
/// them to the viewer's `ViewerDocument` (MicroProtocol), and carries the document's own
/// frames (a refresh, a linked file's request) up.
///
/// - **Nothing comes on attach:** the harness keeps no copy of the content, so a watcher
///   that joins a viewer asks for it (`viewer-refresh`), and the answer comes to it alone.
///   The one that started it is sent the file unasked, and asks only if nothing has come
///   after `refreshDelay`.
/// - **A new reading** of the file (a new `seq`) replaces the document's `file`; the
///   screen redraws in place.
/// - **Closing** is the connection's `stop`, sent only when the human closes the viewer:
///   this never sends one. A viewer stays open in the harness with no watcher.
/// - **No agent of its own:** a viewer is a plain view (maha-7). A file's agent is an agent
///   session of its own, attached by its package's `about` (item 084222), and the screen
///   watches it as any agent (`AttachedAgent`).
@MainActor
@Observable
final class HarnessViewerWatch {
  let session: HarnessSessionID
  /// The file as the viewer process last gave it, and its state.
  let document = ViewerDocument()
  /// The harness has answered the attach (or the start).
  private(set) var isAttached = false
  /// The viewer was closed (here, on the Mac, or its process exited).
  private(set) var hasEnded = false
  /// Why the phone couldn't watch it (the attach was refused).
  private(set) var problem: String?
  /// The harness's last diagnostic about it.
  private(set) var diagnostic: String?

  /// The session's summary as last sent (`session-started`, `session-updated`).
  private(set) var summary: HarnessSessionSummary?

  /// The session's summary changed.
  func summaryChanged(_ summary: HarnessSessionSummary?) {
    self.summary = summary
  }

  /// The phone started it (not joined it): the first `attached` waits for the file to
  /// come unasked.
  @ObservationIgnored var startedHere = false
  /// How long the starter waits for the first `viewer-state` before asking for it.
  @ObservationIgnored var refreshDelay: Duration = .seconds(1)

  /// Sends one viewer input frame (JSON text) as the session's `input`; the closure it's
  /// given hears the harness's refusal.
  typealias SendInput = (_ payload: String, _ refused: @escaping @Sendable (String) -> Void) -> Void
  @ObservationIgnored private let sendInput: SendInput

  init(session: HarnessSessionID, sendInput: @escaping SendInput) {
    self.session = session
    self.sendInput = sendInput
    document.send = { [weak self] input in
      MainActor.assumeIsolated { self?.send(input) }
    }
  }

  private func send(_ input: ViewerInput) {
    sendInput(input.wireLine) { [weak self] message in
      Task { @MainActor in
        self?.document.refused(
          input, message: "fx-macroharness refused the viewer's request: \(message)")
      }
    }
  }

  func receive(_ message: HarnessMessage) {
    switch message {
    case .event(_, let payload):
      // The view's frames are the document's; a plain view carries nothing else.
      if case .viewer(let event) = SessionFrame(payload: payload) { document.take(event) }
    case .diagnostic(_, let text):
      diagnostic = text
    default:
      break
    }
  }

  /// The harness counts the phone among the viewer's watchers. It sends nothing with
  /// that, so the file is asked for, unless the phone has it already (a resumed stream
  /// attaches again, having missed nothing).
  func attached() {
    let wasAttached = isAttached
    isAttached = true
    problem = nil
    if startedHere {
      startedHere = false
      let delay = refreshDelay
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: delay)
        guard let self, self.isAttached, !self.hasEnded, self.document.state == nil else { return }
        self.document.refresh()
      }
      return
    }
    if wasAttached, document.state != nil { return }
    document.refresh()
  }

  /// The harness no longer counts the phone among its watchers (a new client): it
  /// attaches again, and asks for the file again.
  func lostAttachment() {
    isAttached = false
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch this viewer: \(message)."
  }

  /// The viewer is closed: nothing more goes up.
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    document.send = nil
  }
}
