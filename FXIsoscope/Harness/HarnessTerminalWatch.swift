import Foundation
import MacroHarness
import MicroProtocol
import Observation

/// The phone watching one terminal session through its harness (fx-macroharness's
/// `docs/protocol.md`, "Terminal sessions"): the harness owns the shell's PTY and relays
/// its bytes; the phone's emulator (SwiftTerm, in `HarnessTerminalScreen`) is fed them.
///
/// - **Output:** each `output` event's bytes go to `output`, in order. A late watcher's
///   catch-up is a `size`, then one `output` that redraws the terminal (it starts with
///   `ESC c`), then live output. Bytes that come before the screen's emulator is ready
///   wait in `pending`.
/// - **Typing:** keystrokes and pastes go up as `input` (base64).
/// - **Size:** one watcher at a time controls it, at first the starter. While the phone
///   controls it, the size follows the screen (`viewFits`: rotation, the keyboard): the
///   phone sends `resize` when its fit differs from the terminal's size. Otherwise the
///   screen shows the terminal at the controller's size, and Take Control sends
///   `take-control` with the screen's fit.
/// - **Ending:** the session ends with the shell's exit code, which the screen shows.
///
/// No SwiftTerm here, so it's tested on its own.
@MainActor
@Observable
final class HarnessTerminalWatch {
  struct Size: Equatable, Sendable {
    var rows: Int
    var cols: Int
  }

  let session: HarnessSessionID
  /// The folder-session shell it shows (`1` to `4`, `!`): nil for a terminal session of
  /// its own. A shell's frames ride in its folder session's stream (`ShellEvent`), its
  /// input goes up as `ShellInput`, and keys reach it only while a command runs (`busy`).
  let shell: String?
  /// A command runs in the shell (the session summary's `busy`); only a shell's.
  var busy = false
  /// The harness has answered the attach (or the start).
  private(set) var isAttached = false
  /// The terminal's size, from the harness's last `size`; nil until the first.
  private(set) var size: Size?
  /// Whether the phone controls the size, from the last `size`.
  private(set) var inControl = false
  /// The grid the screen would fit, as the emulator last measured it.
  private(set) var fit: Size?
  /// The session ended, for every watcher.
  private(set) var hasEnded = false
  /// How it ended, once `session-ended` has said (nil before, and after only a
  /// `session-ending`).
  private(set) var exit: HarnessExit?
  /// The shell's exit code, once it has exited by itself (nil when stopped or killed).
  var exitCode: Int32? { exit?.code }
  /// Why something didn't work (the attach, an input), for the screen.
  private(set) var problem: String?
  /// The window title the shell set (OSC 0/2), as the emulator reports it.
  var title: String?
  /// Where the shell's last finished command ended, in `Workdir`'s form (the bar's menu
  /// names it); nil before one has, or when it ended outside the microspace.
  private(set) var directory: String?

  /// Takes the terminal's bytes, in order: the screen's emulator, once it's up.
  @ObservationIgnored var output: ((Data) -> Void)? {
    didSet { flush() }
  }
  /// Bytes waiting for `output`; capped, oldest first out.
  @ObservationIgnored private(set) var pending: [Data] = []
  @ObservationIgnored private var pendingBytes = 0
  static let pendingLimit = 4 << 20

  /// Sends one terminal input payload (JSON text) as the session's `input`; the closure
  /// it's given hears the harness's refusal.
  typealias SendInput = (_ payload: String, _ refused: @escaping @Sendable (String) -> Void) -> Void
  @ObservationIgnored private let sendInput: SendInput
  /// The size last asked for (`resize` or `take-control`), so a fit isn't asked twice
  /// while the harness's `size` is on its way.
  @ObservationIgnored private var asked: Size?

  init(session: HarnessSessionID, shell: String? = nil, sendInput: @escaping SendInput) {
    self.session = session
    self.shell = shell
    self.sendInput = sendInput
  }

  // MARK: Harness → phone

  func receive(_ message: HarnessMessage) {
    switch message {
    case .event(_, let payload):
      switch HarnessTerminalEvent(payload: payload) {
      case .output(let data): deliver(data)
      case .size(let rows, let cols, let control): sized(Size(rows: rows, cols: cols), control)
      case .unknown, nil: break
      }
    case .diagnostic(_, let text):
      problem = text
    default:
      break
    }
  }

  /// A frame about this watch's shell, from its folder session's stream.
  func receive(_ event: ShellEvent) {
    guard event.shell == shell else { return }
    switch event {
    case .output(_, let data):
      marks.feed(data)
      deliver(data)
    case .size(_, let rows, let cols, let control):
      marks.resize(rows: rows, cols: cols)
      sized(Size(rows: rows, cols: cols), control)
    case .done(_, let id, _, _, let cwd):
      marks.commandEnded(id)
      directory = cwd
    case .command(_, let id, _, _, _):
      marks.commandBegan(id)
    }
  }

  // MARK: Revealing a command

  /// Where this shell's commands began and ended, kept by a headless emulator fed the same
  /// bytes whether or not a host shows them (the Mac's `ShellTerminal` does the same).
  @ObservationIgnored let marks = ShellCommandMarks()
  /// The run a transcript row asked to scroll to, until a host does it: the tap opens the
  /// shell's screen, so the host may not exist yet.
  @ObservationIgnored private(set) var pendingReveal: String?
  /// Set by the host, once it is up: told when a reveal is waiting (at once when one
  /// already is), and then takes it with `takeReveal`.
  @ObservationIgnored var onReveal: (() -> Void)? {
    didSet { if pendingReveal != nil { onReveal?() } }
  }

  /// Asks the terminal to scroll to run `id`'s command and flash its lines, now when a host
  /// is up, else as soon as one is. Only a command whose first line is still in the
  /// scrollback can be: the run's row still leads to the shell, with no scroll. Returns
  /// whether it will.
  @discardableResult
  func reveal(_ id: String) -> Bool {
    guard shell != nil, marks.canReveal(id) else { return false }
    pendingReveal = id
    onReveal?()
    return true
  }

  /// The waiting reveal's lines (in the host's buffer lines), once: nil when none waits,
  /// or its command has scrolled out of the scrollback since.
  func takeReveal() -> Range<Int>? {
    guard let id = pendingReveal else { return nil }
    pendingReveal = nil
    return marks.lines(of: id)
  }

  /// A shell's bytes so far (capped), for a screen that comes back: the emulator a new
  /// host makes starts empty, and the shell won't send it again.
  @ObservationIgnored private var log: [Data] = []
  @ObservationIgnored private var logBytes = 0
  static let logLimit = 1 << 20

  private func deliver(_ data: Data) {
    if shell != nil {
      log.append(data)
      logBytes += data.count
      while logBytes > Self.logLimit, log.count > 1 { logBytes -= log.removeFirst().count }
      output?(data)
      return
    }
    if let output {
      output(data)
      return
    }
    pending.append(data)
    pendingBytes += data.count
    while pendingBytes > Self.pendingLimit, pending.count > 1 {
      pendingBytes -= pending.removeFirst().count
    }
  }

  private func flush() {
    if shell != nil {
      if let output { for data in log { output(data) } }
      return
    }
    guard let output, !pending.isEmpty else { return }
    let waiting = pending
    pending = []
    pendingBytes = 0
    for data in waiting { output(data) }
  }

  private func sized(_ new: Size, _ control: Bool) {
    size = new
    inControl = control
    if asked == new || !control { asked = nil }
    // The starter controls it from the first `size` (24 by 80 by default): fit it now.
    followFit()
  }

  func attached() {
    isAttached = true
    problem = nil
  }

  /// The harness no longer counts the phone among its watchers (a new client): it
  /// attaches again.
  func lostAttachment() {
    isAttached = false
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch this terminal: \(message)."
  }

  /// The session has ended; `exit` says how (nil from `session-ending`, which comes
  /// before `session-ended`).
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    if let exit { self.exit = exit }
    inControl = false
  }

  /// What the screen says once the session has ended.
  var endedWords: String? {
    guard hasEnded else { return nil }
    return exitCode.map { "The shell exited (code \($0))." } ?? "The terminal ended."
  }

  // MARK: Phone → harness

  /// Keystrokes or a paste, from the emulator.
  func type(_ data: Data) {
    guard !hasEnded, !data.isEmpty, shell == nil || busy else { return }
    send(.input(data))
  }

  /// The grid the screen fits now (its emulator measured it: a rotation, the keyboard
  /// showing). While the phone controls the size, the terminal follows it.
  func viewFits(rows: Int, cols: Int) {
    guard rows > 0, cols > 0 else { return }
    fit = Size(rows: rows, cols: cols)
    followFit()
  }

  private func followFit() {
    guard inControl, !hasEnded, let fit, fit != size, fit != asked else { return }
    asked = fit
    send(.resize(rows: Self.clamp(fit.rows), cols: Self.clamp(fit.cols)))
  }

  /// Take Control: the phone controls the size from now on, fitted to the screen.
  func takeControl() {
    guard !hasEnded else { return }
    if let fit {
      asked = fit
      send(.takeControl(rows: Self.clamp(fit.rows), cols: Self.clamp(fit.cols)))
    } else {
      send(.takeControl(rows: nil, cols: nil))
    }
  }

  /// Stop: a ^C to the shell's command `id` (`shell-stop`, fx-microprotocol 6.1.0), through
  /// the attached session. The harness does nothing unless `id` still runs; offered only
  /// while the shell's summary says it can stop (`HarnessShell.canStop`).
  func stop(command id: String) {
    guard !hasEnded, let shell else { return }
    sendInput(ShellInput.stop(shell: shell, id: id).wireLine) { [weak self] message in
      Task { @MainActor in self?.refused(message) }
    }
  }

  /// The harness takes 1 to 1000 each way.
  private static func clamp(_ value: Int) -> Int { min(max(value, 1), 1000) }

  private func payload(_ input: HarnessTerminalInput) -> String {
    guard let shell else { return input.payload }
    switch input {
    case .input(let data): return ShellInput.input(shell: shell, data: data).wireLine
    case .resize(let rows, let cols):
      return ShellInput.resize(shell: shell, rows: rows, cols: cols).wireLine
    case .takeControl(let rows, let cols):
      return ShellInput.takeControl(shell: shell, rows: rows, cols: cols).wireLine
    }
  }

  private func send(_ input: HarnessTerminalInput) {
    sendInput(payload(input)) { [weak self] message in
      Task { @MainActor in self?.refused(message) }
    }
  }

  private func refused(_ message: String) {
    asked = nil
    problem = message
  }
}
