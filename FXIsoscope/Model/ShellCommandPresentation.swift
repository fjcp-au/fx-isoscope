import Foundation
import MacroHarness
import MacsSharedCore

/// How a shell's command reads on the phone (arch's `docs/background-tasks-design.md`, S3
/// and S7): the agent row's background badge, the busy shells under the row, and each one's
/// age and state mark, the same in the list's shell rows and the terminal bar. Pure, for the
/// tests.
enum ShellCommandPresentation {
  /// A state's mark: an SF Symbol (nil for none; `running` draws a spinner instead), its
  /// words, and whether it reads as a failure (red).
  struct Mark: Equatable {
    let symbol: String?
    let text: String
    var isFailure = false
    /// Drawn as a spinner (a command that runs with the agent waiting on it).
    var spins = false
  }

  /// The badge's symbol: a small gear, as the Mac's.
  static let badgeSymbol = "gearshape.fill"
  /// A sleeping command's mark, the cog's own `zzz` badge (arch's shell sleeping design).
  static let sleepSymbol = "zzz"

  /// The shells on an agent's screen, each its own row that opens that shell's screen (arch
  /// backlog 20261127085858). Every shell, whatever the filter bar says (013930): the screen is
  /// what is under the agent, as the Mac's tree shows it, so an idle shell is there too.
  static func agentShells(_ summary: HarnessSessionSummary?) -> [HarnessShell] {
    summary?.shells ?? []
  }

  /// The shell's command's text, for the row's context menu (the phone's tooltip); nil for
  /// none or an empty one.
  static func commandText(_ shell: HarnessShell) -> String? {
    guard let text = shell.command?.text, !text.isEmpty else { return nil }
    return text
  }

  /// The busy shells: those with a command queued, running or in the background (idle
  /// shells, and those holding only an ended command, are left out). A shell with no
  /// `command` (a harness before fx-microprotocol 6.1.0) has nothing to show.
  static func busyShells(_ summary: HarnessSessionSummary?) -> [HarnessShell] {
    (summary?.shells ?? []).filter(isBusy)
  }

  /// Whether a shell is busy: a command queued, running or in the background.
  static func isBusy(_ shell: HarnessShell) -> Bool {
    guard let state = shell.command?.state else { return false }
    return !state.hasEnded
  }

  /// The mark for a command's state (S3); a running command whose shell is `sleeping`
  /// (scopekit 24.2.0, arch's `docs/2026-12-05-shell-sleeping-design.md`) reads "Sleeping
  /// until 00:35" (`wakes`, in `timeZone`), or "Sleeping" with no wake time.
  static func mark(
    _ command: HarnessShellCommand, shell status: WorkerStatus? = nil,
    timeZone: TimeZone = .current
  ) -> Mark {
    if status == .sleeping, !command.state.hasEnded {
      return Mark(symbol: sleepSymbol, text: sleepingText(wakes: command.wakes, timeZone: timeZone))
    }
    return switch command.state {
    case .queued: Mark(symbol: nil, text: "Queued")
    case .running: Mark(symbol: nil, text: "Running", spins: true)
    case .background: Mark(symbol: badgeSymbol, text: "Background")
    case .finished: Mark(symbol: "checkmark", text: "Done, not collected")
    case .failed:
      Mark(symbol: "xmark", text: command.status.map { "Failed (\($0))" } ?? "Failed", isFailure: true)
    case .stopped: Mark(symbol: "stop.fill", text: "Stopped")
    }
  }

  /// "Sleeping until 00:35", on the 24-hour clock; "Sleeping" with no wake time.
  static func sleepingText(wakes: Date?, timeZone: TimeZone = .current) -> String {
    guard let wakes else { return "Sleeping" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "HH:mm"
    return "Sleeping until \(formatter.string(from: wakes))"
  }

  /// The command's age, as the Mac's rows say it: `<1m`, `4m`, `1h 12m`; nil for a queued
  /// command, or one with no start.
  static func age(_ command: HarnessShellCommand, now: Date = Date()) -> String? {
    command.elapsed(now: now).map(age)
  }

  /// An age in minutes and hours: `<1m`, `4m`, `1h`, `1h 12m`.
  static func age(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    let rest = minutes % 60
    return rest == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(rest)m"
  }

  /// What a screen reader says for a shell's row or bar: "sandboxed 2, npm run dev,
  /// background, 4m, 1 more queued" (its name as `ShellLabelView.words` speaks it).
  static func label(_ shell: HarnessShell, now: Date = Date()) -> String {
    let name = ShellLabelView.words(shell.name, label: shell.label)
    guard let command = shell.command else { return "\(name), idle" }
    return [
      name, command.text.isEmpty ? nil : command.text,
      mark(command, shell: shell.status).text.lowercased(),
      age(command, now: now), shell.queued > 0 ? "\(shell.queued) more queued" : nil,
    ]
    .compactMap { $0 }.joined(separator: ", ")
  }

  /// The badge's words for a screen reader: "2 background commands"; nil for none.
  static func badgeLabel(_ count: Int) -> String? {
    guard count > 0 else { return nil }
    return count == 1 ? "1 background command" : "\(count) background commands"
  }
}
