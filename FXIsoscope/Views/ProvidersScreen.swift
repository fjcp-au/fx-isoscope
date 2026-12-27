import MacroHarness
import MacsSharedCore
import MicroProtocol
import SwiftUI

/// The Providers row, a section of its own under the Auditor's (isos-1 of fx-agents-arch
/// `docs/2026-11-29-providers-item-design.md`): scopekit's `ProvidersRow` words
/// (`Inference · anthropic2 · 5-hour 42%`, `Inference · 3 on fireworks`; scopekit 25.1.0's
/// `rowTitle`, items 082749 and 103643) in the text colour. Its screen keeps `title`,
/// `Providers`.
/// Its icon is `person.2.circle` from scopekit's Providers table (`navState`, navigation states
/// design): a blue outline with no figures, red and filled while agents use the emergency
/// provider, blue and filled otherwise; near or at the cap only the words differ. Always there,
/// an anonymous window's too.
struct ProvidersRowView: View {
  let row: ProvidersRow

  static let symbol = "person.2.circle"

  /// The row from what the window knows: the Claude accounts (`claude-accounts`, nil from an
  /// older harness), the account's newest `claude-subscription` figures, and the window's
  /// emergency status (its agents switched, and the provider named).
  static func row(
    accounts: ClaudeAccounts?, limits: [MicaUsageLimits], emergency: EmergencyStatus,
    now: Date = .now, timeZone: TimeZone = .current
  ) -> ProvidersRow {
    ProvidersRow(
      accounts: accounts,
      usage: limits.first { $0.source == MicaUsageLimits.claudeSubscription },
      emergencyCount: emergency.switched, emergencyProvider: emergency.provider,
      now: now, timeZone: timeZone)
  }

  var body: some View {
    Label {
      Text(row.text).lineLimit(1)
    } icon: {
      NavIconView(symbol: Self.symbol, look: row.navState.look)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(row.text), \(row.navState.words)")
  }
}

/// The window's Providers screen: the usage gauge for the active account with its Extra usage
/// and emergency line (moved here from the top of the list), then the Claude Code section,
/// each account with its windows in scopekit's `accountRows` words, the active one first with
/// a check. The gauge leaves out its own lines for the other accounts, so none shows twice.
/// Accounts are shown, not switched. Redrawn each minute, so the resets stay true. A window
/// unpaired while the screen is open shows Not Paired, as the window's list does.
struct ProvidersScreen: View {
  @Environment(AppState.self) private var state
  let ref: HarnessProvidersRef

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  static let accountsTitle = "Claude Code Accounts"

  /// The accounts in the screen's order: the active one first, then the rest as listed.
  static func ordered(_ accounts: ClaudeAccounts?) -> [ClaudeAccounts.Account] {
    let all = accounts?.accounts ?? []
    return all.filter(\.active) + all.filter { !$0.active }
  }

  var body: some View {
    Group {
      if let harness {
        list(harness)
      } else {
        ContentUnavailableView("Not Paired", systemImage: "rectangle.on.rectangle.slash")
      }
    }
    .navigationTitle(ProvidersRow.title)
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier("providers-screen")
  }

  private func list(_ harness: HarnessConnection) -> some View {
    let accounts = Self.ordered(harness.claudeAccounts)
    return List {
      Section {
        UsageGaugeView(
          limits: state.usageLimits, providerReports: state.providerReportsUsageLimits,
          spends: state.usageSpends,
          emergency: harness.emergencyStatus,
          setEmergencyForAll: { on in _ = harness.setEmergencyForAll(on) },
          accounts: state.claudeAccounts,
          showsAccountLines: false)
      }
      if !accounts.isEmpty {
        Section {
          TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 10) {
              ForEach(accounts, id: \.name) { account in
                accountRow(account, now: context.date)
              }
            }
          }
        } header: {
          Text(Self.accountsTitle).textCase(nil)
        }
      }
    }
  }

  private func accountRow(_ account: ClaudeAccounts.Account, now: Date) -> some View {
    let rows = account.rows(now: now)
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Image(systemName: account.active ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(account.active ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .accessibilityLabel("Active")
          .accessibilityHidden(!account.active)
        Text(account.shown).fontWeight(.medium)
      }
      if rows.isEmpty {
        Text("No accounts' figures yet").font(.footnote).foregroundStyle(.tertiary)
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { _, window in
        Text(window.full)
          .font(.footnote)
          .foregroundStyle(
            window.isLimited ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("providers-account:" + account.name)
  }
}
