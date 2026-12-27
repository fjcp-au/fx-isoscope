import Foundation
import MacroHarness
import MicroProtocol
import Observation

/// The phone watching one editor session through its harness (fx-macroharness's
/// `docs/protocol.md`, "Editor sessions"; the frames are fx-microprotocol's
/// `docs/editor-protocol.md`): one file's text, held by a process that saves it, with one
/// writer and any number of readers. The harness relays the frames; this hands them to the
/// session's `EditorDocument` (MicroProtocol), and carries the document's own frames (a
/// refresh, a Take Over, the writer's steps) up. The document is the whole state machine,
/// reader's and writer's; the screen's text controller drives it as the human types.
///
/// - **Nothing comes on attach:** a watcher that joins an editor already running asks for
///   the text (`editor-refresh`). The one that started it is sent the text unasked, and asks
///   only if nothing has come after `refreshDelay`.
/// - **A resumed stream** (an `attached` for a session the phone holds, with its text) asks
///   for nothing; the document sends again what it was waiting on (`resume()`).
/// - **Closing** is the connection's `stop`, sent only when the human closes the editor:
///   this never sends one. An editor stays open in the harness with no watcher.
/// - **No agent of its own:** an editor is a plain view (maha-7). A file's agent is an agent
///   session of its own, attached by its package's `about` (item 084222), and the screen
///   watches it as any agent (`AttachedAgent`).
@MainActor
@Observable
final class HarnessEditorWatch {
  let session: HarnessSessionID
  /// The text as the editor process last gave it, its state and this phone's role.
  let document = EditorDocument()
  /// The harness has answered the attach (or the start).
  private(set) var isAttached = false
  /// The editor was closed (here, on the Mac, or its process exited).
  private(set) var hasEnded = false
  /// Why the phone couldn't watch it (the attach was refused).
  private(set) var problem: String?
  /// The harness's last diagnostic about it.
  private(set) var diagnostic: String?
  /// The session's summary as last sent (its microspace, for the header).
  private(set) var summary: HarnessSessionSummary?

  /// The session's summary changed (`session-started`, `session-updated`).
  func summaryChanged(_ summary: HarnessSessionSummary?) {
    self.summary = summary
  }

  /// The phone started it (not joined it): the first `attached` waits for the text to come
  /// unasked.
  @ObservationIgnored var startedHere = false
  /// How long the starter waits for the first `editor-state` before asking for it.
  @ObservationIgnored var refreshDelay: Duration = .seconds(1)

  /// Sends one editor input frame (JSON text) as the session's `input`; the closure it's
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

  private func send(_ input: EditorInput) {
    sendInput(input.wireLine) { [weak self] message in
      Task { @MainActor in
        self?.document.fail("fx-macroharness refused the editor's request: \(message)")
      }
    }
  }

  func receive(_ message: HarnessMessage) {
    switch message {
    case .event(_, let payload):
      // The view's frames are the document's; a plain view carries nothing else.
      if case .editor(let event) = SessionFrame(payload: payload) { document.take(event) }
    case .diagnostic(_, let text):
      diagnostic = text
    default:
      break
    }
  }

  /// The harness counts the phone among the editor's watchers. It sends nothing with that,
  /// so the text is asked for, unless the phone has it already (a resumed stream attaches
  /// again, having missed nothing: the document sends what it waits on again).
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
    if wasAttached, document.state != nil {
      document.resume()
      return
    }
    // A first attach, or a new stream's: the text may have moved on unseen.
    document.refresh()
  }

  /// The harness no longer counts the phone among its watchers (a new client): it
  /// attaches again, and asks for the text again.
  func lostAttachment() {
    isAttached = false
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch this editor: \(message)."
  }

  /// The editor is closed: nothing more goes up.
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    document.send = nil
  }
}
