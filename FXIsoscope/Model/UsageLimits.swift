import Foundation
import MicroProtocol

/// The account's usage limits as this app gathers them (fx-microprotocol 1.79.0's
/// `usage-limits`, `docs/usage-limits.md`). A session's core sends them, and its harness
/// forwards them as the session's `event` (replaying the last one to a watcher that
/// attaches later); the figures are the account's, so each harness connection keeps the
/// newest per source, and the app shows the newest per source across them. The type and
/// the gauge's wording are MicroProtocol's `MicaUsageLimits` and `UsageGauge`, shared with
/// the Mac app (FXMacroscope 1.37.0).
///
/// The app and its tests say `UsageLimits` and `UsageLimitsGauge`, so a file needn't
/// import MicroProtocol (and risk its names clashing with another package's) to use them.
typealias UsageLimits = MicaUsageLimits
typealias UsageLimitsGauge = UsageGauge

extension UsageGauge {
  /// What a screen reader says for one source's gauge: each window in full, then overage.
  var accessibilityText: String {
    (lines.map(\.spoken) + [overage].compactMap { $0 }).joined(separator: "; ")
  }
}

extension UsageGauge.Line {
  /// `5-hour 24% · resets 4:30 pm · 40% of the time gone`: the window in full, then how
  /// far through its time we are, when known.
  var spoken: String {
    [full, timeGone.map { "\(Int(($0 * 100).rounded()))% of the time gone" }]
      .compactMap { $0 }.joined(separator: " · ")
  }
}
