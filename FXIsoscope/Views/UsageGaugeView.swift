import MacsSharedCore
import MacsSharedSwiftUI
import MicroProtocol
import SwiftUI

/// The account's usage limits, at the top of the window's Providers screen (`ProvidersScreen`;
/// until the Providers item, at the top of the list; fx-agents-arch backlog
/// 20261111052139-claude-usage-display): one line per window, its
/// share used as a thin bar and a percentage, and when it resets (in the phone's time zone),
/// tinted orange nearing the cap and red at it; overage only while it's in use. Until a
/// session reports figures (an API-key provider never does), a greyed-out placeholder in
/// their place, not nothing (1.33.0, the user's "grey out, don't hide", arch's
/// `docs/ui-principles.md`; FXMacroscope 1.45.0's). The same figures in every window:
/// they're the account's (`AppState.usageLimits`). Redrawn each minute, so a window whose
/// reset has passed says so. Under each source's windows, the Extra usage row and the
/// balance line (isos-7, fx-agents-arch `docs/2026-11-27-credit-balance-design.md`), drawn
/// from scopekit's `ExtraUsageRow` as the Mac draws them. No pacing here: the gauges are usage
/// alone, and the pacer has a row and a screen of its own (`PacerRowView`; fx-agents-arch
/// `docs/2026-11-29-pacer-entity-design.md`).
struct UsageGaugeView: View {
  let limits: [MicaUsageLimits]
  /// Whether the provider reports figures at all (`MicaTranscript.providerReportsUsageLimits`,
  /// fx-microprotocol 1.109.0): false says so in the placeholder; nil, from a MICA that
  /// doesn't say, keeps "No usage figures yet".
  var providerReports: Bool?
  /// The account's extra usage by source (`AppState.usageSpends`).
  var spends: [String: UsageSpend] = [:]
  /// The window's emergency provider (`HarnessConnection.emergencyStatus`): its line and
  /// the all-agents menu, shown only when a provider is named or an agent is switched.
  var emergency = EmergencyStatus()
  /// Sends Emergency Provider for All (`true`) or Emergency Off for All.
  var setEmergencyForAll: (Bool) -> Void = { _ in }
  /// The Claude accounts (`claude-accounts`): one line per account but the active one.
  var accounts: ClaudeAccounts? = nil
  /// Whether to draw those lines: the Providers screen lists every account in its own
  /// section, so it leaves them out.
  var showsAccountLines = true

  /// A line under the gauge for an account other than the active one (em-isos-1): `work:
  /// 5-hour: 24% · resets 23:40+08:00 · Weekly: …`, orange while a window is used up.
  struct AccountLine: Equatable {
    let name: String
    let text: String
    let limited: Bool
  }

  /// The other accounts' lines at `now`, in the file's order; none before a
  /// `claude-accounts` line, or with one account. `name` is the stored one (the row's id);
  /// the text says the shown one (`default` reads `anthropic1`, scopekit 20.3.0).
  static func accountLines(
    _ accounts: ClaudeAccounts?, now: Date, timeZone: TimeZone = .current
  ) -> [AccountLine] {
    (accounts?.accounts ?? []).filter { !$0.active }.map { account in
      let rows = account.rows(now: now, timeZone: timeZone)
      let words = rows.isEmpty ? "no figures yet" : rows.map(\.full).joined(separator: " · ")
      return AccountLine(
        name: account.name, text: "\(account.shown): \(words)", limited: rows.contains(where: \.isLimited))
    }
  }

  /// The active account's name, the gauge's heading (080729: The user read another account's
  /// line as the gauge's), as shown; nil with no other account, where there is nothing to
  /// tell apart.
  static func activeName(_ accounts: ClaudeAccounts?) -> String? {
    guard let accounts, accounts.accounts.contains(where: { !$0.active }) else { return nil }
    return accounts.accounts.first(where: \.active)?.shown
  }

  /// The Extra usage row for the windows of `source`: that source's spend, hidden when the
  /// provider reports no figures, and hidden too until a harness or session sends a
  /// `usage-spend` for it (an older harness shows nothing new, rather than the grey
  /// `Extra usage —`), as on the Mac.
  static func extraRow(
    _ spends: [String: UsageSpend], source: String, providerReports: Bool?, now: Date
  ) -> ExtraUsageRow {
    let spend = spends[source]
    return ExtraUsageRow.make(
      spend: spend, providerReportsFigures: spend == nil ? false : providerReports, now: now)
  }

  /// What stands in for the gauge until a session reports figures (the Mac's words).
  static let placeholder = "No usage figures yet"
  /// What stands in for it when the provider never will (an API key's).
  static let noFiguresFromProvider = "This provider reports no usage figures"

  /// The words in the gauge's place: the provider's never, else the active account's not yet
  /// ("No figures yet for anthropic2", 152921: after a switch the old account's are not
  /// shown), else none yet.
  static func placeholder(providerReports: Bool?, accounts: ClaudeAccounts? = nil) -> String {
    if providerReports == false { return noFiguresFromProvider }
    return ActiveAccountUsage.noFiguresYet(accounts) ?? placeholder
  }

  /// The sources with a spend but no limits yet (none at all, before the first figures):
  /// their Extra usage rows still show, after the gauges or the placeholder.
  static func spendOnlySources(_ limits: [MicaUsageLimits], spends: [String: UsageSpend]) -> [String] {
    let withLimits = Set(limits.map(\.source))
    return spends.keys.filter { !withLimits.contains($0) }.sorted()
  }

  var body: some View {
    if limits.isEmpty {
      let words = Self.placeholder(providerReports: providerReports, accounts: accounts)
      VStack(alignment: .leading, spacing: 3) {
        activeHeading
        Text(words)
          .foregroundStyle(.tertiary)
          .accessibilityLabel("Usage limits")
          .accessibilityValue(words)
          .accessibilityIdentifier("usage-gauge-placeholder")
        spendOnlyRows
        TimelineView(.everyMinute) { context in
          VStack(alignment: .leading, spacing: 3) { accountRows(now: context.date) }
        }
        emergencyRow
      }
      .font(.caption2)
    } else {
      TimelineView(.everyMinute) { context in
        VStack(alignment: .leading, spacing: 3) {
          VStack(alignment: .leading, spacing: 3) {
            activeHeading
            ForEach(limits, id: \.source) { source in
              gauge(UsageGauge(source, now: context.date))
            }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Usage limits")
          .accessibilityValue(
            ((Self.activeName(accounts).map { [$0] } ?? [])
              + limits.map { UsageGauge($0, now: context.date).accessibilityText })
              .joined(separator: "; "))
          .accessibilityIdentifier("usage-gauge")
          ForEach(limits, id: \.source) { limits in
            ExtraUsageView(
              row: Self.extraRow(
                spends, source: limits.source, providerReports: providerReports, now: context.date))
          }
          spendOnlyRows
          accountRows(now: context.date)
          emergencyRow
        }
        .font(.caption2)
      }
    }
  }

  /// The active account's name over the gauge, when there are others to tell it from.
  @ViewBuilder private var activeHeading: some View {
    if let name = Self.activeName(accounts) {
      Text(name)
        .fontWeight(.semibold)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityIdentifier("usage-gauge-account")
    }
  }

  /// The other accounts' lines (`accountLines`), set apart from the gauge by a thin divider.
  @ViewBuilder private func accountRows(now: Date) -> some View {
    let lines = showsAccountLines ? Self.accountLines(accounts, now: now) : []
    if !lines.isEmpty {
      Divider()
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }
    ForEach(lines, id: \.name) { line in
      Text(line.text)
        .lineLimit(2)
        .foregroundStyle(line.limited ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
        .accessibilityIdentifier("account-line:" + line.name)
    }
  }

  /// The emergency line, red with its count while agents are switched, and its menu.
  @ViewBuilder private var emergencyRow: some View {
    if emergency.shows, let line = emergency.line {
      EmergencyLineView(line: line, status: emergency, send: setEmergencyForAll)
    }
  }

  @ViewBuilder private var spendOnlyRows: some View {
    let sources = Self.spendOnlySources(limits, spends: spends)
    if !sources.isEmpty {
      TimelineView(.everyMinute) { context in
        VStack(alignment: .leading, spacing: 3) {
          ForEach(sources, id: \.self) { source in
            ExtraUsageView(
              row: Self.extraRow(spends, source: source, providerReports: providerReports, now: context.date))
          }
        }
      }
    }
  }

  private func gauge(_ gauge: UsageGauge) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(Array(gauge.lines.enumerated()), id: \.offset) { _, line in
        HStack(spacing: 6) {
          Text(line.label)
            .frame(width: 52, alignment: .leading)
          UsageBar(
            share: Double(line.percent ?? 0) / 100, fill: Self.fill(line.level),
            timeGone: line.timeGone)
          .frame(maxWidth: 80)
          Text(line.percent.map { "\($0)%" } ?? "–")
            .monospacedDigit()
            .frame(width: 34, alignment: .trailing)
          if let resets = line.resets {
            Text(resets)
              .lineLimit(1)
          }
        }
        .foregroundStyle(Self.style(line.level))
      }
      if let overage = gauge.overage {
        Text(overage).foregroundStyle(Self.colour(.warning))
      }
    }
  }

  static func colour(_ level: UsageGauge.Level) -> Color {
    level.color  // scopekit's one mapping, shared with the status line (175623)
  }

  /// A bar's used part (040516): the standard blue when normal; a warning and an error keep
  /// their colours. `colour(_:)` stays for the words, grey when normal.
  static func fill(_ level: UsageGauge.Level) -> Color {
    level == .normal ? .standardBlue : colour(level)
  }

  static func style(_ level: UsageGauge.Level) -> AnyShapeStyle {
    level == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(colour(level))
  }
}

/// The Extra usage row: its label and bar (when there is a cap), its words ("left" under the
/// cap, never a balance), then the balance line, or `Balance —` greyed and linked to
/// claude.ai's Settings › Usage, where the balance is. Nothing for a provider without figures.
struct ExtraUsageView: View {
  let row: ExtraUsageRow

  var body: some View {
    if row.state != .hidden {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text("Extra")
            .frame(width: 52, alignment: .leading)
          if let bar = row.bar {
            UsageBar(share: bar, fill: Self.fill(row.cue))
              .frame(maxWidth: 80)
          }
          Text(row.text)
            .lineLimit(2)
            .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Extra usage")
        .accessibilityValue(row.text)
        .accessibilityIdentifier("usage-extra")
        if let balance = row.balance {
          Group {
            if let link = balance.link {
              Link(destination: link) { Text(balance.text) }
                .accessibilityHint(balance.help ?? "")
            } else {
              Text(balance.text)
            }
          }
          .foregroundStyle(Self.style(balance.cue))
          .accessibilityIdentifier("usage-balance")
        }
      }
      .foregroundStyle(Self.style(row.cue))
    }
  }

  /// The text's tint for a cue: unknown, off and stale are greyed, never orange.
  static func style(_ cue: ExtraUsageRow.Cue) -> AnyShapeStyle {
    switch cue {
    case .normal: AnyShapeStyle(.secondary)
    case .orange: AnyShapeStyle(Color.orange)
    case .red: AnyShapeStyle(Color.red)
    case .grey: AnyShapeStyle(.tertiary)
    }
  }

  /// The bar's used part, as the windows' bars draw theirs: the standard blue when normal
  /// (040516).
  static func fill(_ cue: ExtraUsageRow.Cue) -> Color {
    switch cue {
    case .normal: .standardBlue
    case .orange: .orange
    case .red: .red
    case .grey: Color.primary.opacity(UsageBar.trackOpacity * 2)
    }
  }
}

/// The gauge's emergency line (em-isos-1): `3 on fireworks` in red while agents run on the
/// emergency provider, `Emergency: fireworks` greyed otherwise; a tap opens Emergency
/// Provider for All and Emergency Off for All, each shown only when it would do something.
/// No unlock: no phone action asks for one.
struct EmergencyLineView: View {
  let line: String
  let status: EmergencyStatus
  let send: (Bool) -> Void

  var body: some View {
    Menu {
      if status.offersOn {
        Button(EmergencyStatus.onForAllTitle, systemImage: "exclamationmark.triangle") { send(true) }
      }
      if status.offersOff {
        Button(EmergencyStatus.offForAllTitle, systemImage: "arrow.uturn.backward.circle") {
          send(false)
        }
      }
    } label: {
      Text(line)
        .lineLimit(1)
        .fontWeight(status.count != nil ? .semibold : .regular)
        .foregroundStyle(status.count != nil ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
    }
    .accessibilityLabel("Emergency provider")
    .accessibilityValue(line)
    .accessibilityHint("Opens the emergency provider menu")
    .accessibilityIdentifier("emergency-line")
  }
}

/// One window's share as a thin bar (the Mac's `UsageBar`): a faint track, the used part
/// in `fill`, and a thin white line at `timeGone`, how far through the window's time we
/// are, to compare with `share`. Nil: no line.
struct UsageBar: View {
  let share: Double
  let fill: Color
  var timeGone: Double?
  /// The bar's thickness: the usage strip draws a thicker one (144916).
  var thickness: CGFloat = UsageBar.height

  static let height: CGFloat = 4
  static let trackOpacity = 0.15
  static let markWidth: CGFloat = 1.5
  static let markOpacity = 0.75

  /// The line's left edge across a bar `width` wide, kept inside it.
  static func markOffset(timeGone: Double, width: CGFloat) -> CGFloat {
    min(max(width * timeGone - markWidth / 2, 0), max(width - markWidth, 0))
  }

  var body: some View {
    Capsule()
      .fill(Color.primary.opacity(Self.trackOpacity))
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(fill)
            .frame(width: proxy.size.width * min(max(share, 0), 1))
        }
      }
      .overlay {
        if let gone = timeGone {
          GeometryReader { proxy in
            Rectangle()
              .fill(Color.white.opacity(Self.markOpacity))
              .frame(width: Self.markWidth, height: proxy.size.height)
              .offset(x: Self.markOffset(timeGone: gone, width: proxy.size.width))
          }
        }
      }
      .frame(height: thickness)
  }
}


/// The full gauge for one agent's account, opened by a tap on the conversation's status line
/// (175623, design 104154): that account's windows with their reset times, titled with its
/// name. No `accounts` are passed, so the gauge's heading and placeholder never name the active
/// account; `.notReported` shows the gauge's own placeholder.
struct AgentLimitsSheet: View {
  let limits: ComposerLimits
  /// The agent's Claude account, for the title; nil when its chain names none.
  var account: String?
  /// Whether the agent runs on Claude Code's family (`ComposerLimits.isClaudeCode`).
  var isClaude = true
  @Environment(\.dismiss) private var dismiss

  /// The entry the gauge draws: a Claude account's has its `source` set to
  /// `claude-subscription`, as `ActiveAccountUsage.limits` does.
  static func entries(_ limits: ComposerLimits, isClaude: Bool) -> [MicaUsageLimits] {
    guard case .figures(var figures) = limits else { return [] }
    if isClaude { figures.source = MicaUsageLimits.claudeSubscription }
    return [figures]
  }

  static func title(account: String?) -> String {
    account.flatMap { $0.isEmpty ? nil : ClaudeAccountName.shown($0) } ?? "Usage limits"
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          UsageGaugeView(
            limits: Self.entries(limits, isClaude: isClaude),
            providerReports: nil, showsAccountLines: false)
        }
      }
      .navigationTitle(Self.title(account: account))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
    }
    .presentationDetents([.medium, .large])
    .accessibilityIdentifier("agent-limits-sheet")
  }
}
