import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing
import UserNotifications

@testable import FXIsoscope

/// The emergency provider on the phone (em-isos-1) and a file row's agent (fa-isos-3): the
/// window's status and its words, how one agent is named, the gauge's account lines, the
/// Resuming view's and the pushes' all-agents buttons, a file row's agent state and the
/// agent screen's dimmed Starts on line.
@MainActor
struct EmergencyTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private static let stamp = "2026-11-27-110500+0800"

  /// A listed conversation, its flags by their wire names (`init(object:)` is scopekit's own).
  private static func item(_ extra: [String: Any] = [:]) -> HarnessConversation? {
    HarnessConversation(
      location: extra["location"] as? String ?? "/work/arch", id: stamp, short: "11:05",
      copy: extra["copy"] as? Bool ?? false, emergency: extra["emergency"] as? Bool ?? false,
      emergencyProvider: extra["emergency_provider"] as? String)
  }

  private static func agent(_ session: String, location: String = "/work/arch") -> HarnessSessionInfo {
    HarnessSessionInfo(session: session, kind: HarnessKinds.agent, location: location, watchers: 1)
  }

  // MARK: The window's status

  @Test func theLineIsTheCountOrTheProvider() {
    #expect(EmergencyStatus().line == nil)
    #expect(!EmergencyStatus().shows)
    let named = EmergencyStatus(providers: ["fireworks"], switched: 0)
    #expect(named.line == "Emergency: fireworks")
    #expect(named.count == nil)
    #expect(named.offersOn && !named.offersOff)
    let switched = EmergencyStatus(providers: ["fireworks"], switched: 3)
    #expect(switched.line == "3 on fireworks")
    #expect(switched.offersOn && switched.offersOff)
    #expect(EmergencyStatus(providers: [], switched: 1).count == "1 on emergency")
  }

  @Test func anAgentIsCountedOnceWhetherLiveOrListed() throws {
    var summary = HarnessSessionSummary(object: ["emergency": true, "emergency_provider": "fireworks"])
    summary.conversation = Self.stamp
    let listed = try #require(Self.item(["emergency": true, "emergency_provider": "fireworks"]))
    let status = EmergencyStatus.make(
      accounts: nil, sessions: [Self.agent("s1")], summaries: ["s1": summary],
      conversations: [listed])
    #expect(status == EmergencyStatus(providers: ["fireworks"], switched: 1))
  }

  @Test func theAccountsLineNamesTheProviders() {
    let summary = HarnessSessionSummary(object: ["emergency_provider": "other"])
    let status = EmergencyStatus.make(
      accounts: ClaudeAccounts(emergencyProviders: ["fireworks"]), sessions: [Self.agent("s1")],
      summaries: ["s1": summary], conversations: nil)
    #expect(status.providers == ["fireworks"])
    #expect(status.switched == 0)
  }

  @Test func aFilesViewCountsNothing() {
    // A view has no agent (item 084222): an attached agent counts as its own session.
    let file = HarnessSessionSummary(object: ["emergency": true, "emergency_provider": "fireworks"])
    let info = HarnessSessionInfo(session: "v1", kind: "viewer", location: "/work/arch/docs", watchers: 1)
    let status = EmergencyStatus.make(
      accounts: nil, sessions: [info], summaries: ["v1": file], conversations: nil)
    #expect(status.switched == 0)
  }

  // MARK: One agent

  @Test func anAgentIsNamedByCodeAndStamp() {
    #expect(EmergencyStatus.address(code: "ARCH", stamp: Self.stamp) == "ARCH/\(Self.stamp)")
    #expect(EmergencyStatus.address(code: nil, stamp: Self.stamp) == nil)
    #expect(EmergencyStatus.address(code: "", stamp: Self.stamp) == nil)
    #expect(EmergencyStatus.address(code: "ARCH", stamp: "") == nil)
  }

  @Test func theSwitchFindsTheAgentFromTheSummary() {
    #expect(EmergencyStatus.target(nil, nil) == nil)
    let info = HarnessSessionInfo(session: "a1", kind: "agent", location: "/work/arch/docs", watchers: 1)
    var attached = HarnessSessionSummary(object: [:])
    attached.microspace = "/work/arch"
    attached.conversation = Self.stamp
    let found = EmergencyStatus.target(attached, info)
    #expect(found?.location == "/work/arch", "its microspace, not its home folder")
    #expect(found?.stamp == Self.stamp)
    let bare = EmergencyStatus.target(nil, Self.agent("s1"))
    #expect(bare?.location == "/work/arch")
    #expect(bare?.stamp == nil)
  }

  @Test func noMailCodeRefusesTheSwitch() {
    #expect(EmergencyStatus.agentSwitch(code: nil, stamp: Self.stamp) == .refused(EmergencyStatus.noAddress))
    #expect(EmergencyStatus.agentSwitch(code: "ARCH", stamp: nil) == .refused(EmergencyStatus.noAddress))
    #expect(EmergencyStatus.agentSwitch(code: "ARCH", stamp: Self.stamp) == .send("ARCH/\(Self.stamp)"))
  }

  @Test func theRowSaysItIsSwitched() {
    #expect(
      HarnessSidebarRow.label("arch", recipientMark: nil, emergency: true)
        == "arch, on the emergency provider")
    #expect(HarnessSidebarRow.label("arch", recipientMark: nil) == "arch")
  }

  // MARK: The gauge's account lines

  @Test func theOtherAccountsHaveALineEach() throws {
    let usage = MicaUsageLimits(
      source: MicaUsageLimits.claudeSubscription, observedAt: Self.now,
      windows: [.init(name: "five_hour", utilization: 0.24, resetsAt: Self.now.addingTimeInterval(3600))])
    let accounts = ClaudeAccounts(accounts: [
      .init(name: "home", active: true, usage: usage), .init(name: "work", usage: usage),
      .init(name: "spare"),
    ])
    let zone = try #require(TimeZone(identifier: "Asia/Singapore"))
    let lines = UsageGaugeView.accountLines(accounts, now: Self.now, timeZone: zone)
    #expect(lines.map(\.name) == ["work", "spare"], "the active account is the gauge itself")
    let rows = accounts.accounts[1].rows(now: Self.now, timeZone: zone)
    #expect(lines[0].text == "work: " + rows.map(\.full).joined(separator: " · "))
    #expect(lines[0].limited == rows.contains(where: \.isLimited))
    #expect(lines[1].text == "spare: no figures yet")
    #expect(UsageGaugeView.accountLines(nil, now: Self.now).isEmpty)
  }

  @Test func theGaugeNamesTheActiveAccountOnlyBesideOthers() {
    let accounts = ClaudeAccounts(accounts: [.init(name: "work"), .init(name: "home", active: true)])
    #expect(UsageGaugeView.activeName(accounts) == "home")
    let alone = ClaudeAccounts(accounts: [.init(name: "home", active: true)])
    #expect(UsageGaugeView.activeName(alone) == nil, "one account has nothing to tell apart")
    #expect(UsageGaugeView.activeName(ClaudeAccounts(accounts: [])) == nil)
    #expect(UsageGaugeView.activeName(nil) == nil)
  }

  /// The account named `default` reads `anthropic1` on screen, as on the Mac (scopekit
  /// 20.3.0); its line keeps the stored name as its id.
  @Test func theDefaultAccountReadsAnthropic1() {
    let accounts = ClaudeAccounts(accounts: [.init(name: "default", active: true), .init(name: "work")])
    #expect(UsageGaugeView.activeName(accounts) == "anthropic1")
    let others = ClaudeAccounts(accounts: [.init(name: "work", active: true), .init(name: "default")])
    let lines = UsageGaugeView.accountLines(others, now: Self.now)
    #expect(lines.map(\.name) == ["default"])
    #expect(lines[0].text == "anthropic1: no figures yet")
  }

  // MARK: The all-agents buttons

  @Test func theResumingViewOffersWhatTheWindowDoes() {
    #expect(ResumeStripContent.emergencyButtons(EmergencyStatus()).isEmpty)
    #expect(
      ResumeStripContent.emergencyButtons(EmergencyStatus(providers: ["fireworks"], switched: 0))
        == [.emergencyOn])
    #expect(
      ResumeStripContent.emergencyButtons(EmergencyStatus(providers: ["fireworks"], switched: 2))
        == [.emergencyOn, .emergencyOff])
    #expect(ResumeStripContent.Action.emergencyOn.title == "Emergency Provider for All")
    #expect(ResumeStripContent.Action.emergencyOff.title == "Emergency Off for All")
  }

  @Test func eachPushHasItsButtonWithNoUnlock() throws {
    #expect(EmergencyPushAction.actions(forCategory: "limited-emergency") == [.onForAll])
    #expect(EmergencyPushAction.actions(forCategory: "emergency-over") == [.offForAll])
    #expect(EmergencyPushAction.actions(forCategory: "limited").isEmpty)
    let categories = PushCenter.categories
    for (category, action) in [("limited-emergency", "emergency-on-all"), ("emergency-over", "emergency-off-all")] {
      let found = try #require(categories.first { $0.identifier == category })
      #expect(found.actions.map(\.identifier) == [action])
      #expect(found.actions.allSatisfy { !$0.options.contains(.authenticationRequired) })
    }
    #expect(HarnessPushAction(rawValue: EmergencyPushAction.onForAll.rawValue) == nil, "ids never clash")
  }

  @Test func aPushWithNoPairingSaysSo() async {
    let outcome = await EmergencyPushAnswer.answer(.onForAll, candidates: [], settle: .zero)
    #expect(outcome == .notAnswered("This phone isn't paired with that window any more."))
  }

  // MARK: Starts on

  @Test func theDimmedLineNamesWhereItStarts() {
    #expect(HarnessAgentScreen.startsWithLine(nil) == nil)
    #expect(HarnessAgentScreen.startsWithLine(HarnessStartsWith()) == nil)
    #expect(
      HarnessAgentScreen.startsWithLine(
        HarnessStartsWith(provider: "claude", model: "opus", tier: "max", account: "work"))
        == "Starts on claude  ›  max (opus)", "not Claude Code: no account (item 051920)")
    #expect(
      HarnessAgentScreen.startsWithLine(HarnessStartsWith(provider: "fireworks", model: "kimi"))
        == "Starts on fireworks  ›  kimi", "the model alone with no tier")
    // isos-5 (item 184507), isos-10 (163713), 051920, 142724, then 085024: the Mac's chain,
    // the label in lower case with the account in brackets.
    #expect(
      HarnessAgentScreen.startsWithLine(
        HarnessStartsWith(provider: "claude-code-opus", model: "opus", tier: "large", account: "default"))
        == "Starts on claude-code-opus (anthropic1)  ›  large (opus)",
      "`default` reads `anthropic1`")
    #expect(
      HarnessAgentScreen.startsWithLine(HarnessStartsWith(model: "opus", account: "work"))
        == "Starts on opus", "never an account without its provider")
  }

  @Test func aStoppedAgentShowsWhereItStartsAgain() {
    let transcript = MicaTranscript()
    #expect(HarnessAgentScreen.showsStartsWith(transcript), "no provider yet")
    transcript.started()
    transcript.apply(.message(.providerChanged(name: "Claude Code")))
    #expect(!HarnessAgentScreen.showsStartsWith(transcript), "running: the live line")
    transcript.asleep()
    #expect(transcript.provider != nil, "a Stop keeps the provider")
    #expect(HarnessAgentScreen.showsStartsWith(transcript), "stopped: the dimmed line again")
  }
}
