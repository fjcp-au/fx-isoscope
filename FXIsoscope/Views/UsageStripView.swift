import MacsSharedCore
import MicroProtocol
import SwiftUI

/// What the usage strip says (022955; arch design `2026-12-11-022955-isos-provider-spend-strip-design.md`):
/// one line under the filter row of the macrospace screen with the active account's limiting
/// window as a thin bar and its percent, the Extra usage as a few words only while it is low,
/// and a grey placeholder with no figures. A plain value from the same figures as the
/// Providers screen's gauge (scopekit's `UsageGauge`, `ExtraUsageRow`), so it is tested
/// without drawing it.
struct UsageStrip: Equatable {
  enum Look: Equatable {
    /// A window's bar and percent.
    case figures
    /// The grey words in the bar's place: no figures yet, or the provider reports none.
    case placeholder
    /// Agents run on the emergency provider: `3 on fireworks`, in red.
    case emergency
  }

  var look: Look
  /// The window's name (`5-hour`, `Weekly`), or the words of a placeholder or the emergency line.
  var label: String
  /// Whole percent used; nil for the placeholder and the emergency line.
  var percent: Int?
  /// The window's level: the bar's and the words' tint.
  var level: UsageGauge.Level
  /// `Extra 85%`, only while the extra usage is at or over the gauge's orange mark of its cap.
  var extra: String?
  var extraLevel: UsageGauge.Level = .normal
  /// What VoiceOver says after "Usage limits".
  var spoken: String

  static let accessibilityLabel = "Usage limits"

  /// The window that limits: the highest percent used among those with a figure (a window
  /// whose reset has passed has none); a tie goes to the weekly one.
  static func limiting(_ gauge: UsageGauge) -> UsageGauge.Line? {
    func rank(_ line: UsageGauge.Line) -> (Int, Int) { (line.percent ?? 0, line.label == "Weekly" ? 1 : 0) }
    return gauge.lines.filter { $0.percent != nil }.max { rank($0) < rank($1) }
  }

  /// The strip at `now`: the emergency count when agents are switched, else the active
  /// account's limiting window, else the placeholder (the gauge's own words).
  @MainActor static func make(
    limits: [MicaUsageLimits], spends: [String: UsageSpend], providerReports: Bool?,
    accounts: ClaudeAccounts?, emergency: EmergencyStatus, now: Date, timeZone: TimeZone = .current
  ) -> UsageStrip {
    if let count = emergency.count {
      return UsageStrip(look: .emergency, label: count, percent: nil, level: .error, spoken: count)
    }
    let source =
      limits.first { $0.source == MicaUsageLimits.claudeSubscription } ?? limits.first
    guard let source, let line = limiting(UsageGauge(source, now: now, timeZone: timeZone)),
      let percent = line.percent
    else {
      let words = UsageGaugeView.placeholder(providerReports: providerReports, accounts: accounts)
      return UsageStrip(look: .placeholder, label: words, percent: nil, level: .normal, spoken: words)
    }
    let row = UsageGaugeView.extraRow(
      spends, source: source.source, providerReports: providerReports, now: now)
    var extra: String?
    var extraLevel = UsageGauge.Level.normal
    if row.state != .hidden, row.cue == .orange || row.cue == .red {
      extraLevel = row.cue == .red ? .error : .warning
      extra = row.bar.map { "Extra \(Int(($0 * 100).rounded()))%" } ?? "Extra low"
    }
    return UsageStrip(
      look: .figures, label: line.label, percent: percent, level: line.level, extra: extra,
      extraLevel: extraLevel, spoken: ([line.full] + (extra.map { [$0] } ?? [])).joined(separator: "; "))
  }
}

/// The strip's line, to be the label of a link to the Providers screen: window name, thin bar,
/// percent, then the extra words when they show. One line at any text size.
struct UsageStripView: View {
  let limits: [MicaUsageLimits]
  var providerReports: Bool?
  var spends: [String: UsageSpend] = [:]
  var accounts: ClaudeAccounts?
  var emergency = EmergencyStatus()

  var body: some View {
    TimelineView(.everyMinute) { context in
      let strip = UsageStrip.make(
        limits: limits, spends: spends, providerReports: providerReports, accounts: accounts,
        emergency: emergency, now: context.date)
      line(strip)
    }
  }

  @ViewBuilder private func line(_ strip: UsageStrip) -> some View {
    HStack(spacing: 6) {
      switch strip.look {
      case .figures:
        Text(strip.label)
          .lineLimit(1)
          .minimumScaleFactor(0.5)
          .layoutPriority(1)
        UsageBar(
          share: Double(strip.percent ?? 0) / 100, fill: UsageGaugeView.fill(strip.level),
          thickness: 8)
          .frame(maxWidth: 120)
        Text("\(strip.percent ?? 0)%")
          .monospacedDigit()
          .lineLimit(1)
          .fixedSize()
          .foregroundStyle(strip.level == .normal ? Color(uiColor: .secondaryLabel) : UsageGaugeView.colour(strip.level))
        if let extra = strip.extra {
          Text(extra)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(UsageGaugeView.colour(strip.extraLevel))
        }
      case .placeholder:
        Text(strip.label)
          .lineLimit(1)
          .truncationMode(.tail)
          .foregroundStyle(Color(uiColor: .secondaryLabel))
      case .emergency:
        Text(strip.label)
          .lineLimit(1)
          .fontWeight(.semibold)
          .foregroundStyle(Color.red)
      }
    }
    .font(.caption)
    // A tap target to Providers (144916): at least 44 pt tall, the whole row tappable.
    .frame(minHeight: 44)
    .contentShape(Rectangle())
    // Explicit greys: inside a link the hierarchical `.secondary` is a dim of the accent colour.
    .foregroundStyle(Color(uiColor: .secondaryLabel))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(UsageStrip.accessibilityLabel)
    .accessibilityValue(strip.spoken)
    .accessibilityIdentifier("usage-strip")
  }
}
