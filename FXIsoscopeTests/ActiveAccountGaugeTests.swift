import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The Claude subscription's gauge shows the active account only (152921; fx-agents-arch
/// `docs/2026-12-02-pacer-switches-accounts-design.md`, "The gauge after a switch"): once a
/// `claude-accounts` line has come, the gauge's figures are the active account's `usage`, or
/// none, never the board's figures from an account Claude has switched away from.
@MainActor
struct ActiveAccountGaugeTests {
  private static let observed = 1_794_390_000

  /// A `usage-limits` event of the Claude subscription, observed `at`, its five-hour window
  /// `used`, with `status` overall and on that window.
  private static func event(at observed: Int = observed, used: Double, status: String = "allowed") -> String {
    #"{"type":"usage-limits","source":"claude-subscription","observed_at":\#(observed),"status":"\#(status)","resets_at":1794402600,"limiting_window":"five_hour","windows":[{"name":"five_hour","utilization":\#(used),"resets_at":1794402600,"status":"\#(status)"}]}"#
  }

  /// A `claude-accounts` line: `default`, then `anthropic2`, with `active` the active one and
  /// `used` its five-hour window's share (no figures when nil).
  private static func accounts(active: String = "anthropic2", used: Double? = nil) -> String {
    let usage: String = used.map {
      #","usage":{"source":"claude-subscription","observed_at":\#(Self.observed - 600),"windows":[{"name":"five_hour","utilization":\#($0)}]}"#
    } ?? ""
    func one(_ name: String) -> String {
      let marks = name == active ? #","active":true"# + usage : ""
      return #"{"name":"\#(name)""# + marks + "}"
    }
    return #"{"type":"claude-accounts","accounts":["# + one("default") + "," + one("anthropic2") + "]}"
  }

  /// A `usage-spend` event of the Claude subscription: `usedMinor` US cents spent.
  private static func spend(usedMinor: Int) -> String {
    #"{"type":"usage-spend","source":"claude-subscription","fetched_at":\#(observed),"enabled":true,"used":{"amount_minor":\#(usedMinor),"currency":"USD","exponent":2}}"#
  }

  private static func state() -> AppState {
    AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      harnessSession: FakeHarness().session, probe: { _ in .harness }, demo: nil)
  }

  private static func harness(_ state: AppState, port: Int = 8123) throws -> HarnessConnection {
    let harness = state.pairHarness(try #require(PairingLink(string: "http://mac.local:\(port)/?t=a")))
    harness.suspend()
    return harness
  }

  /// The design's test: the board holds `default`'s rejected figures, then Claude switches
  /// to `anthropic2`, which has none yet. Before the fix the gauge kept the rejected figures.
  @Test func aSwitchToAnAccountWithNoFiguresShowsNone() throws {
    let state = Self.state()
    let harness = try Self.harness(state)
    harness.handle(.message(.event(session: "s1", payload: Self.event(used: 1, status: "rejected"))))
    #expect(state.usageLimits.first?.status == "rejected", "the old account's figures, before the switch")
    harness.handle(
      .message(
        .claudeAccounts(
          payload: #"{"type":"claude-accounts","accounts":[{"name":"default"},{"name":"anthropic2","active":true}]}"#)))
    #expect(state.usageLimits.isEmpty, "no Claude gauge: the active account has no figures yet")
    #expect(
      UsageGaugeView.placeholder(providerReports: true, accounts: harness.claudeAccounts)
        == "No figures yet for anthropic2")
  }

  /// The old account's extra usage goes with its figures (review of 152921): after a switch to
  /// an account with none, the gauge drew "No figures yet" over the old account's Extra row.
  @Test func aSwitchDropsTheOldAccountsExtraUsage() throws {
    let state = Self.state()
    let harness = try Self.harness(state)
    harness.handle(.message(.event(session: "s1", payload: Self.spend(usedMinor: 541))))
    #expect(
      state.usageSpends[MicaUsageLimits.claudeSubscription]?.used?.amountMinor == 541,
      "the old account's, before the switch")
    harness.handle(.message(.claudeAccounts(payload: Self.accounts())))
    #expect(state.usageSpends.isEmpty, "no extra usage: the active account has none yet")
  }

  /// The active account's figures win over the board's newer ones, which may be another's.
  @Test func theActiveAccountsFiguresAreTheGauges() throws {
    let state = Self.state()
    let harness = try Self.harness(state)
    harness.handle(.message(.event(session: "s1", payload: Self.event(used: 1, status: "rejected"))))
    harness.handle(.message(.claudeAccounts(payload: Self.accounts(used: 0.3))))
    #expect(state.usageLimits.count == 1)
    #expect(state.usageLimits.first?.source == MicaUsageLimits.claudeSubscription)
    #expect(state.usageLimits.first?.windows.first?.utilization == 0.3)
    #expect(state.usageLimits.first?.status == nil)
    #expect(UsageGaugeView.placeholder(providerReports: true, accounts: harness.claudeAccounts) == "No usage figures yet")
  }

  /// An older harness sends no `claude-accounts` line: the board's figures, as before.
  @Test func withoutALineTheBoardsFiguresShow() throws {
    let state = Self.state()
    let harness = try Self.harness(state)
    harness.handle(.message(.event(session: "s1", payload: Self.event(used: 0.4))))
    #expect(state.claudeAccounts == nil)
    #expect(state.usageLimits.first?.windows.first?.utilization == 0.4)
    #expect(UsageGaugeView.placeholder(providerReports: nil, accounts: nil) == "No usage figures yet")
  }

  /// Only the Claude subscription follows the line: another source's figures stay.
  @Test func anotherSourcesFiguresStay() {
    let other = MicaUsageLimits(object: ["source": "other", "observed_at": Self.observed])!
    let claude = MicaUsageLimits(object: ["source": "claude-subscription", "observed_at": Self.observed])!
    let accounts = ClaudeAccounts(accounts: [.init(name: "anthropic2", active: true)])
    #expect(ActiveAccountUsage.limits([claude, other], accounts: accounts).map(\.source) == ["other"])
    #expect(ActiveAccountUsage.limits([claude, other], accounts: nil).map(\.source) == ["claude-subscription", "other"])
  }

  /// Several harnesses: the newest line wins, whichever window sent it.
  @Test func theNewestLineAcrossTheHarnessesWins() throws {
    let state = Self.state()
    let one = try Self.harness(state, port: 8123)
    let two = try Self.harness(state, port: 8124)
    one.handle(.message(.claudeAccounts(payload: Self.accounts(active: "default", used: 0.2))))
    #expect(state.usageLimits.first?.windows.first?.utilization == 0.2)
    two.handle(.message(.claudeAccounts(payload: Self.accounts(active: "anthropic2"))))
    #expect(state.claudeAccounts?.active?.name == "anthropic2")
    #expect(state.usageLimits.isEmpty)
    one.handle(.message(.claudeAccounts(payload: Self.accounts(active: "anthropic2", used: 0.5))))
    #expect(state.usageLimits.first?.windows.first?.utilization == 0.5)
  }

  /// The line that came last wins, wherever its harness is in the list; none at all is no
  /// line.
  @Test func theLaterLineWins() {
    let a = ClaudeAccounts(accounts: [.init(name: "default", active: true)])
    let b = ClaudeAccounts(accounts: [.init(name: "anthropic2", active: true)])
    #expect(ActiveAccountUsage.newest([(a, 1), (b, 2)]) == b)
    #expect(ActiveAccountUsage.newest([(b, 2), (a, 1)]) == b)
    #expect(ActiveAccountUsage.newest([]) == nil)
  }

  /// Each harness's line is numbered after the one before, whichever harness took it.
  @Test func linesAreNumberedInTheOrderTheyCame() throws {
    let state = Self.state()
    let one = try Self.harness(state, port: 8123)
    let two = try Self.harness(state, port: 8124)
    one.handle(.message(.claudeAccounts(payload: Self.accounts())))
    two.handle(.message(.claudeAccounts(payload: Self.accounts())))
    let first = try #require(one.claudeAccountsOrder)
    let second = try #require(two.claudeAccountsOrder)
    #expect(first < second)
  }

  /// With a line, the active account's own extra usage shows, as the Claude subscription's.
  @Test func theActiveAccountsExtraUsageShows() throws {
    let state = Self.state()
    let harness = try Self.harness(state)
    harness.handle(.message(.event(session: "s1", payload: Self.spend(usedMinor: 541))))
    harness.handle(
      .message(
        .claudeAccounts(
          payload:
            #"{"type":"claude-accounts","accounts":[{"name":"default"},{"name":"anthropic2","active":true,"spend":{"source":"claude-subscription","fetched_at":\#(Self.observed),"enabled":true,"used":{"amount_minor":120,"currency":"USD","exponent":2}}}]}"#)))
    #expect(state.usageSpends.count == 1)
    #expect(state.usageSpends[MicaUsageLimits.claudeSubscription]?.used?.amountMinor == 120)
  }

  /// Another source's extra usage stays, line or not.
  @Test func anotherSourcesExtraUsageStays() {
    let at = Date(timeIntervalSince1970: TimeInterval(Self.observed))
    let other = UsageSpend(source: "other", fetchedAt: at)
    let claude = UsageSpend(source: MicaUsageLimits.claudeSubscription, fetchedAt: at)
    let accounts = ClaudeAccounts(accounts: [.init(name: "anthropic2", active: true)])
    #expect(ActiveAccountUsage.spends([claude, other], accounts: accounts).map(\.source) == ["other"])
    #expect(ActiveAccountUsage.spends([claude, other], accounts: nil).count == 2)
  }
}
