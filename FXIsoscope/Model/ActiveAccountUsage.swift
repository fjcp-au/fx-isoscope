import Foundation
import MacsSharedCore
import MicroProtocol

/// The Claude subscription's figures are the active account's only (152921; fx-agents-arch
/// `docs/2026-12-02-pacer-switches-accounts-design.md`, "The gauge after a switch", mitp's
/// gauge rule made strict). The boards keep the newest figures per source, which after a
/// switch are the old account's; the `claude-accounts` line names the active account, with
/// its figures and extra usage, or none.
enum ActiveAccountUsage {
  /// The figures to show from the boards' newest (`board`) and the newest `claude-accounts`
  /// line: with no line (an older harness), the board as it is; with one, the board's other
  /// sources and the active account's `usage` as the Claude subscription's, or no Claude
  /// figures when it has none (or no single account is active). In order of source.
  static func limits(_ board: [MicaUsageLimits], accounts: ClaudeAccounts?) -> [MicaUsageLimits] {
    guard let accounts else { return board }
    let claude = MicaUsageLimits.claudeSubscription
    var shown = board.filter { $0.source != claude }
    if var usage = accounts.active?.usage {
      usage.source = claude
      shown.append(usage)
    }
    return shown.sorted { $0.source < $1.source }
  }

  /// The extra usage to show, by the same rule as `limits`: with a line, the Claude
  /// subscription's is the active account's `spend`, or none.
  static func spends(_ board: [UsageSpend], accounts: ClaudeAccounts?) -> [UsageSpend] {
    guard let accounts else { return board }
    let claude = MicaUsageLimits.claudeSubscription
    var shown = board.filter { $0.source != claude }
    if var spend = accounts.active?.spend {
      spend.source = claude
      shown.append(spend)
    }
    return shown.sorted { $0.source < $1.source }
  }

  /// The newest `claude-accounts` line of several harnesses', by the order they came in
  /// (`HarnessConnection.claudeAccountsOrder`, which only grows): the record is the
  /// machine's, so they agree but for timing.
  static func newest(_ lines: [(accounts: ClaudeAccounts, order: Int)]) -> ClaudeAccounts? {
    lines.max { $0.order < $1.order }?.accounts
  }

  /// The placeholder's words when the active account has no figures yet: "No figures yet for
  /// anthropic2"; nil with no line, or when no single account is active or it has figures.
  static func noFiguresYet(_ accounts: ClaudeAccounts?) -> String? {
    guard let active = accounts?.active, active.usage == nil else { return nil }
    return "No figures yet for \(active.shown)"
  }
}
