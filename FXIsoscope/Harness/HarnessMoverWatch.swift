import Foundation
import MacroHarness
import MamaProtocol
import Observation

/// The phone watching the window's Macromail mover through its harness (arch's
/// `docs/phone-mail-and-reports-design.md`): the `mover` session the harness runs for the
/// window (location `.`), whose events are fx-macromail's lines, one to a frame. The phone
/// only ever joins it (an `attach`, never a `start`): FXMacroscope starts and ends it.
///
/// - **No parsing here:** each line goes to scki's `MacromailEvent(line:)` and on to its
///   `MacromailMonitor`, the same state the Mac's Macromail pane shows.
/// - **The catch-up** on attach is the hello, the latest microboxes and each held message;
///   the log is only what happened since the phone attached. A new client (the harness
///   no longer counts the phone among the watchers) makes the phone attach again: the
///   state restarts from the catch-up, because a held message that went in the gap would
///   otherwise stay on the screen.
/// - **Actions:** Deliver Now and Restart are the mover's two requests. The phone never
///   stops or starts the mover.
/// - **Detaching** is the connection's, when the Macromail screen closes.
@MainActor
@Observable
final class HarnessMoverWatch {
  let session: HarnessSessionID
  /// What the mover has said since the phone attached.
  private(set) var monitor = MacromailMonitor()
  /// The harness has answered the attach.
  private(set) var isAttached = false
  /// The mover session ended (FXMacroscope stopped it, or its process exited).
  private(set) var hasEnded = false
  /// Why the phone couldn't watch it (the attach was refused).
  private(set) var problem: String?
  /// The harness's refusal of the last request (Deliver Now, Restart), until the next one.
  private(set) var actionProblem: String?

  /// Sends one request line (JSON text) as the session's `input`; the closure it's given
  /// hears the harness's refusal.
  typealias SendInput = (_ payload: String, _ refused: @escaping @Sendable (String) -> Void) -> Void
  @ObservationIgnored private let sendInput: SendInput

  init(session: HarnessSessionID, sendInput: @escaping SendInput) {
    self.session = session
    self.sendInput = sendInput
    monitor.started()
  }

  /// The state line's words and tone.
  var presentation: MacromailPresentation {
    MacromailPresentation(phase: monitor.phase, heldCount: monitor.heldCount)
  }

  /// The held messages, oldest first by id (ids start with their timestamp).
  var held: [Hold] { monitor.held.values.sorted { $0.id < $1.id } }

  /// The log, newest first.
  var recent: [MacromailMonitor.Entry] { monitor.log.reversed() }

  /// Scan now rather than at the next interval.
  func deliverNow() { send(.collectDeliver) }

  /// Redo the mover's startup: re-read the settings and every config, walk again.
  func restart() { send(.restart) }

  private func send(_ request: MacromailRequest) {
    actionProblem = nil
    sendInput(request.wireLine) { [weak self] message in
      Task { @MainActor in
        self?.actionProblem = "fx-macroharness refused it: \(message)"
      }
    }
  }

  func receive(_ message: HarnessMessage) {
    switch message {
    case .event(_, let payload):
      guard let event = MacromailEvent(line: payload) else {
        _ = monitor.apply(.stray(payload))
        return
      }
      _ = monitor.apply(.message(event))
    case .diagnostic(_, let text):
      _ = monitor.apply(.diagnostic(text))
    default:
      break
    }
  }

  func attached() {
    isAttached = true
    problem = nil
  }

  /// The harness no longer counts the phone among the mover's watchers (a new client):
  /// it attaches again, and the catch-up brings the state again.
  func lostAttachment() {
    isAttached = false
    monitor = MacromailMonitor()
    monitor.started()
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch Macromail: \(message)."
  }

  /// The mover's session is closed: it holds nothing now.
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    if let exit {
      _ = monitor.apply(.exited(exit.code))
    } else {
      _ = monitor.stopped()
    }
  }
}
