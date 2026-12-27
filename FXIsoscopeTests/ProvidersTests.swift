import Foundation
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The Providers row and screen (isos-1 of fx-agents-arch
/// `docs/2026-11-29-providers-item-design.md`): the row's inputs taken from the window (the
/// accounts, the `claude-subscription` figures, the emergency status), its tint, and the
/// screen's order of accounts.
@MainActor
struct ProvidersTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private static func usage(_ share: Double, source: String = MicaUsageLimits.claudeSubscription)
    -> MicaUsageLimits
  {
    MicaUsageLimits(
      source: source, observedAt: now,
      windows: [.init(name: "five_hour", utilization: share, resetsAt: now.addingTimeInterval(3600))])
  }

  @Test func withNoFiguresTheRowReadsProvidersAloneGreyed() {
    let row = ProvidersRowView.row(accounts: nil, limits: [], emergency: EmergencyStatus(), now: Self.now)
    #expect(row.text == "Inference")
    #expect(row.isGreyed)
  }

  @Test func anOlderHarnessShowsTheSubscriptionFigures() {
    let row = ProvidersRowView.row(
      accounts: nil, limits: [Self.usage(0.9, source: "other"), Self.usage(0.42)],
      emergency: EmergencyStatus(), now: Self.now)
    #expect(row.text == "Inference · 5-hour 42%", "the claude-subscription figures, not another source's")
    #expect(!row.isGreyed)
  }

  @Test func theRowNamesTheActiveAccount() {
    let accounts = ClaudeAccounts(accounts: [
      .init(name: "work", usage: Self.usage(0.1)), .init(name: "home", active: true, usage: Self.usage(0.3)),
    ])
    let row = ProvidersRowView.row(
      accounts: accounts, limits: [Self.usage(0.9)], emergency: EmergencyStatus(), now: Self.now)
    #expect(row.text == "Inference · home · 5-hour 30%", "the active account's own figures win")
  }

  @Test func agentsOnTheEmergencyProviderTurnTheRowRed() {
    let emergency = EmergencyStatus(providers: ["fireworks"], switched: 3)
    let row = ProvidersRowView.row(
      accounts: nil, limits: [Self.usage(0.42)], emergency: emergency, now: Self.now)
    #expect(row.text == "Inference · 3 on fireworks")
    #expect(row.tint == .error)
    #expect(!row.isGreyed)
  }

  /// Navigation states: the row's state is scopekit's Providers table; near the cap only the
  /// words differ, so the icon is blue and filled whenever there are figures.
  @Test func theRowsStateIsOffWithNoFiguresRedInAnEmergencyElseBlue() {
    func state(_ limits: [MicaUsageLimits], switched: Int = 0) -> NavState {
      let emergency = EmergencyStatus(providers: ["fireworks"], switched: switched)
      return ProvidersRowView.row(accounts: nil, limits: limits, emergency: emergency, now: Self.now)
        .navState
    }
    #expect(state([]).name == "No figures")
    #expect(state([]).look == NavLook(tone: .ended, filled: false), "an outline (blue since scopekit 12.3.0)")
    #expect(state([Self.usage(0.42)]).words == "Normal")
    #expect(state([Self.usage(0.9)]).words == "Near the cap")
    #expect(state([Self.usage(0.9)]).look == state([Self.usage(0.42)]).look, "no orange")
    #expect(state([Self.usage(0.42)]).look == NavLook(tone: .idle, filled: true))
    #expect(state([Self.usage(0.42)], switched: 2).name == "Emergency in use")
    #expect(state([Self.usage(0.42)], switched: 2).look == NavLook(tone: .needsYou, filled: true))
  }

  /// The icon is `person.2.circle`, its `.fill` form when on.
  @Test func theIconIsPeopleInACircleFilledWhenOn() {
    #expect(ProvidersRowView.symbol == "person.2.circle")
    let on = NavLook(tone: .idle, filled: true)
    #expect(NavIconView.symbolName(ProvidersRowView.symbol, look: on) == "person.2.circle.fill")
    let off = NavLook(tone: .ended, filled: false)
    #expect(NavIconView.symbolName(ProvidersRowView.symbol, look: off) == "person.2.circle")
  }

  @Test func aNamedProviderWithNoAgentSwitchedLeavesTheFigures() {
    let emergency = EmergencyStatus(providers: ["fireworks"], switched: 0)
    let row = ProvidersRowView.row(
      accounts: nil, limits: [Self.usage(0.42)], emergency: emergency, now: Self.now)
    #expect(row.text == "Inference · 5-hour 42%")
  }

  /// The nav row reads Inference; the screen and the menus keep Providers (items 082749, 103643).
  @Test func theRowReadsInferenceAndTheScreenProviders() {
    #expect(ProvidersRow.rowTitle == "Inference")
    #expect(ProvidersRow.title == "Providers")
  }

  @Test func theScreenListsTheActiveAccountFirst() {
    let accounts = ClaudeAccounts(accounts: [
      .init(name: "work"), .init(name: "home", active: true), .init(name: "spare"),
    ])
    #expect(ProvidersScreen.ordered(accounts).map(\.name) == ["home", "work", "spare"])
    #expect(ProvidersScreen.ordered(nil).isEmpty)
  }
}
