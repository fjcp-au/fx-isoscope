import MacroHarness
import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI

/// One of an agent's shells, the body of its shell screen (`HarnessShellScreen`, opened from
/// the shell's row under the agent in the tree): the shell drawn by SwiftTerm from its bytes
/// (`HarnessAgentWatch`'s `ShellEvent` routing). One slim bar sits over it (`TerminalBar`):
/// the shell's label, Take Control while another watcher sizes the terminal, and "idle"
/// while no command runs. Keys reach the shell only while a command runs, as on the Mac.
struct FolderTerminalPane: View {
  let watch: HarnessAgentWatch
  /// The shell it shows.
  let shell: String
  /// The label the shell had while it was last listed ("" for none), so the words for it
  /// once it has closed name it as its bar did.
  @State private var lastLabel: String?

  /// The shell's label while it is listed ("" for none); nil while it isn't.
  private var listedLabel: String? {
    watch.shells?.first { $0.name == shell }.map { $0.label ?? "" }
  }

  var body: some View {
    VStack(spacing: 0) {
      if let terminal = watch.terminal(shell) {
        TerminalBar(watch: watch, shown: shell, terminal: terminal)
        TerminalPaneBody(terminal: terminal)
          .id(ObjectIdentifier(terminal))  // a reopened shell is another terminal
      } else {
        Text(Self.absentWords(shell, shells: watch.shells, label: lastLabel))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("shell-absent")
      }
    }
    // A container, so its identifier is its own and not its children's (without this the
    // bar's Take Control button took "terminal-pane" and was seen as one pane-sized
    // button that outlived the real one).
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-pane")
    .onChange(of: listedLabel, initial: true) { _, label in
      if let label { lastLabel = label }
    }
  }

  /// What the pane says while shell `name` has no terminal: the shells aren't known yet
  /// (nil), or it has closed, named by the label it last had.
  static func absentWords(_ name: String, shells: [HarnessShell]?, label: String? = nil) -> String {
    shells == nil
      ? "Waiting for the shell…" : "The shell \(ShellLabelView.shown(name, label: label)) is no longer open."
  }
}

/// One shell's problem line and emulator.
private struct TerminalPaneBody: View {
  let terminal: HarnessTerminalWatch

  var body: some View {
    VStack(spacing: 0) {
      if let problem = terminal.problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
          .padding(.vertical, 6)
          .background(.bar)
      }
      TerminalHost(
        watch: terminal, pinned: terminal.inControl ? nil : terminal.size, visible: true,
        margin: true)
    }
  }
}

/// The one bar over the terminal (it replaces the shell strip and the two bars under and
/// over the emulator):
/// - **left:** the shell's label, as the Mac's tabs say it, with a dot while a command
///   runs (another shell is another row in the tree, so no menu of them);
/// - **right:** the shell's command state as the list's shell rows say it (the age and the
///   state's mark, `ShellCommandPresentation`), or "idle" while no command runs (its hint
///   says that keys reach the shell only while one does); Stop while the command runs or is
///   in the background (`HarnessShell.canStop`: a ^C to that command, `shell-stop`); and
///   Take Control while another watcher sizes the terminal.
private struct TerminalBar: View {
  let watch: HarnessAgentWatch
  let shown: String
  let terminal: HarnessTerminalWatch

  var body: some View {
    HStack(spacing: 10) {
      label
      Spacer(minLength: 0)
      if let command = shownShell?.command {
        commandState(command)
      } else if !terminal.busy {
        Text("Idle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("shell-idle")
          .accessibilityHint("Idle: keys reach the shell while a command runs.")
      }
      if let shell = shownShell, shell.canStop, let id = shell.command?.id {
        Button("Stop", role: .destructive) { terminal.stop(command: id) }
          .font(.footnote.weight(.semibold))
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("shell-stop")
          .accessibilityHint("Sends a Control-C to the command.")
      }
      if let size = terminal.size, !terminal.inControl {
        Button("Take Control") { terminal.takeControl() }
          .font(.footnote.weight(.semibold))
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityHint(
            "Sized by another watcher at \(size.cols) by \(size.rows). Fits the terminal to this screen.")
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 5)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-bar")
  }

  /// The shown shell, from the summary.
  private var shownShell: HarnessShell? { watch.shells?.first { $0.name == shown } }

  /// The command's age and state's mark, ticking a minute at a time.
  private func commandState(_ command: HarnessShellCommand) -> some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      ShellCommandStateView(command: command, shellStatus: shownShell?.status, now: context.date)
    }
    .accessibilityIdentifier("shell-command-state")
  }

  private var label: some View {
    HStack(spacing: 6) {
      ShellLabelView(name: shown, label: shownShell?.label)
      if terminal.busy {
        Circle()
          .fill(Color.orange)
          .frame(width: 7, height: 7)
          .accessibilityLabel("Busy")
      }
    }
  }

}

/// A command's age and its state's mark (`ShellCommandPresentation`): `4m` and a spinner
/// while it runs, `12m ⚙ background`, `queued`, `✓ done, not collected`, `✗ failed (1)`,
/// `3m zzz Sleeping until 00:35` while its shell sleeps. In a list's shell row (`inRow`) the
/// row's cog stands for the spinner, the background gear and the `zzz`, so none is drawn.
struct ShellCommandStateView: View {
  let command: HarnessShellCommand
  /// The shell's own state (`HarnessShell.status`): `sleeping` gives the Sleeping mark.
  var shellStatus: WorkerStatus? = nil
  let now: Date
  var inRow = false

  var body: some View {
    let mark = ShellCommandPresentation.mark(command, shell: shellStatus)
    let cogSymbols = [ShellCommandPresentation.badgeSymbol, ShellCommandPresentation.sleepSymbol]
    HStack(spacing: 4) {
      if let age = ShellCommandPresentation.age(command, now: now) {
        Text(age).monospacedDigit()
      }
      if mark.spins {
        if !inRow { ProgressView().controlSize(.mini) }
      } else if let symbol = mark.symbol, !(inRow && cogSymbols.contains(symbol)) {
        Image(systemName: symbol)
      }
      if !mark.spins { Text(mark.text) }
    }
    .font(.caption)
    .foregroundStyle(mark.isFailure ? Color.red : Color.secondary)
    .lineLimit(1)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [ShellCommandPresentation.age(command, now: now), mark.text].compactMap { $0 }
        .joined(separator: ", "))
  }
}

/// A shell's label, as the Mac's tabs and its transcript's shell rows say it: the
/// `terminal` symbol and the shell's name (fx-agents-arch's shell names design, isos-1, item
/// 042542): the label the agent gave it (arch backlog 20261124123327), else the name derived
/// from its id, the tools' handle for it: `sandboxed` for `1`, `sandboxed-N` after it (item
/// 141117). The unsandboxed shell `!` (never labelled on the wire) reads `unsandboxed`,
/// followed by the yellow danger triangle (`dangerMark(_:)`, the audit's `unsandboxedMark`,
/// item 101631; the unsandboxed-mark design: the triangle replaced the red shield). The bar,
/// the shell screen's header and the tree's shell row all draw it here, so they share
/// one mark. `name` stays the id every shell frame uses; the wire never carries the derived
/// names, so the old `sandboxed-1` and `unsandboxed-1` never reach the phone to be read.
struct ShellLabelView: View {
  let name: String
  /// The label the agent gave the shell (`HarnessShell.label`); nil when unnamed.
  var label: String? = nil
  var colour: Color? = nil
  /// The shell number's font; nil, the callout monospaced the tabs use. A transcript row
  /// passes its own (the style's monospaced) so the label matches the title beside it.
  var font: Font? = nil

  /// The unsandboxed shell's name is `!` on the wire.
  nonisolated static func isUnsandboxed(_ name: String) -> Bool { name == HarnessShell.unsandboxedName }
  /// What the unsandboxed shell's label reads.
  nonisolated static let unsandboxedWords = "unsandboxed"
  /// The first sandboxed shell's name: plain, with no number (item 141117).
  nonisolated static let sandboxedWords = "sandboxed"

  /// The mark after the name: the unsandboxed shell's yellow triangle (the audit's
  /// `unsandboxedMark`, item 101631); nil for a sandboxed shell.
  nonisolated static func dangerMark(_ name: String) -> (symbol: String, tone: StatusTone)? {
    isUnsandboxed(name) ? AuditPresentation.unsandboxedMark : nil
  }

  /// The label as words, for accessibility: the shown name alone, with a space for the
  /// hyphen before its number ("sandboxed 2", "sandboxed", "unsandboxed"; "cargo-build" as
  /// it is).
  nonisolated static func words(_ name: String, label: String? = nil) -> String {
    let text = Self.shown(name, label: label)
    guard let hyphen = text.lastIndex(of: "-"), hyphen != text.startIndex else { return text }
    let number = text[text.index(after: hyphen)...]
    guard !number.isEmpty, number.allSatisfy({ ("0"..."9").contains($0) }) else { return text }
    return "\(text[..<hyphen]) \(number)"
  }

  /// What the label shows: `unsandboxed` for `!`; else the agent's label, else the name
  /// derived from the id (`derived(_:)`).
  nonisolated static func shown(_ name: String, label: String?) -> String {
    if isUnsandboxed(name) { return unsandboxedWords }
    guard let label, !label.isEmpty else { return derived(name) }
    return label
  }

  /// The name the tools know a shell by, from its id (item 141117): `unsandboxed` for `!`,
  /// `sandboxed` for `1`, `sandboxed-N` for any other.
  nonisolated static func derived(_ name: String) -> String {
    if isUnsandboxed(name) { return unsandboxedWords }
    return name == "1" ? sandboxedWords : "\(sandboxedWords)-\(name)"
  }

  var body: some View {
    let textFont = font ?? .system(.callout, design: .monospaced)
    HStack(spacing: 3) {
      Image(systemName: "terminal")
      Text(Self.shown(name, label: label)).font(textFont)
        .lineLimit(1)
      if let mark = Self.dangerMark(name) {
        Image(systemName: mark.symbol)
          .font(textFont)
          .foregroundStyle(mark.tone.color)
          .layoutPriority(1)  // the name truncates before the mark goes
          .accessibilityIdentifier("shell-danger-mark")
      }
    }
    .foregroundStyle(colour ?? Color.primary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.words(name, label: label))
  }
}
