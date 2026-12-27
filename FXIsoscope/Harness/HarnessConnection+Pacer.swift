import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol

/// What the phone decides for the Pacer row (isos-1 of fx-agents-arch
/// `docs/2026-11-29-pacer-entity-design.md`, "The Pacer pane"), as FXMacroscope 1.224.0's
/// `PacerRow` decides it; the row's words and the screen are scopekit's `PacerPane`.
/// Every harness paces (scopekit 23.0.0 dropped the old harness's "needs a newer"): before the
/// first `pacing` event the row reads `—`, with no figures yet.
enum PacerRow {
  /// The pane at `now`: the window's pacer, the account's Claude subscription figures (the
  /// newest across the windows, as the gauges show them), its spend's currency, the Claude
  /// accounts and the names of the agents held for pace.
  static func pane(
    pacing: Pacing?, limits: [MicaUsageLimits], spends: [String: UsageSpend],
    accounts: ClaudeAccounts?, held: [String], now: Date, timeZone: TimeZone = .current
  ) -> PacerPane {
    let source = MicaUsageLimits.claudeSubscription
    let extra = spends[source]
    let money = extra?.used ?? extra?.limit ?? extra?.balance
    return PacerPane(
      pacing, limits: limits.first { $0.source == source },
      accounts: accounts, currency: money?.currency, exponent: money?.exponent ?? 2,
      held: held, now: now, timeZone: timeZone)
  }
}

extension HarnessConnection {
  /// The agents held for pace (their summaries' `held: "pace"`), in the list's order, for the
  /// screen's Slots section, each a link to its agent.
  var heldForPace: [HarnessSessionInfo] {
    sessions.filter { summaries[$0.session]?.paceHold == .pace }
  }

  /// The Pacer row and screen at `now`, with the app's figures (`AppState.usageLimits`,
  /// `usageSpends`).
  func pacerPane(limits: [MicaUsageLimits], spends: [String: UsageSpend], now: Date) -> PacerPane {
    PacerRow.pane(
      pacing: pacing, limits: limits, spends: spends,
      accounts: claudeAccounts,
      held: heldForPace.map { HarnessRowText.title($0, summaries[$0.session]) }, now: now)
  }
}
