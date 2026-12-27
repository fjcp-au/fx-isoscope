import Foundation
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Siri's first part: the headless read against a pretend harness, the sentence it
/// speaks, the entities and the payload that opens one, and the usage level kept for it.
struct SiriIntentsTests {
  private static func entry(
    _ session: String, kind: String = "agent", state: String?, title: String? = nil,
    conversation: String? = nil
  ) -> String {
    var summary: [String] = []
    if let state { summary.append(#""state":"\#(state)""#) }
    if let title { summary.append(#""package":"\#(title).agent""#) }  // named by its folder
    if let conversation { summary.append(#""conversation":"\#(conversation)""#) }
    return
      #"{"session":"\#(session)","kind":"\#(kind)","location":"ms","watchers":0,"summary":{\#(summary.joined(separator: ","))}}"#
  }

  private static func fake(_ entries: [String]) -> FakeHarness {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(9, resumed: false), FakeHarness.hello], stayOpen: true)
    ]
    fake.reply = { _ in
      .init(
        status: 200,
        lines: [#"{"type":"sessions","req":"list","sessions":[\#(entries.joined(separator: ","))]}"#])
    }
    return fake
  }

  private static func target(_ fake: FakeHarness, root: String? = "/Users/me/fx-agents")
    -> SuiteReader.Target
  {
    var pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: Date())
    pairing.root = root
    return .init(pairing: pairing, token: "tok")
  }

  // MARK: The headless read

  @Test func readsEachWindowsAgentSessionsAndStates() async {
    let fake = Self.fake([
      Self.entry("s1", state: "working", title: "cheery-owl", conversation: "c1"),
      Self.entry("s2", state: "approval", title: "calm-fox"),
      Self.entry("s3", state: "idle"),
      Self.entry("s4", kind: "terminal", state: nil),
    ])
    let snapshot = await SuiteReader.read([Self.target(fake)], session: fake.session)
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.windows[0].name == "fx-agents")
    #expect(snapshot.sessions.map(\.title) == ["cheery-owl", "calm-fox", ""])
    #expect(snapshot.sessions.map(\.status.words) == ["working", "needs approval", "idle"])
    #expect(fake.seen.contains { $0.authorization == "Bearer tok" })
  }

  @Test func aWindowThatDoesNotAnswerIsUnreachable() async {
    let fake = FakeHarness()
    fake.streams = [.init(status: 503)]
    let snapshot = await SuiteReader.read(
      [Self.target(fake)], session: fake.session, timeout: 2)
    #expect(snapshot.windows.map(\.reachable) == [false])
    #expect(snapshot.sentence() == "Its window couldn't be reached.")
  }

  // MARK: The sentence

  private static func snapshot(_ states: [String], unreachable: Int = 0, paired: Int? = nil)
    -> SuiteSnapshot
  {
    let id = UUID()
    let sessions = states.enumerated().map { index, state in
      SuiteSnapshot.Session(
        pairingID: id, session: "s\(index)", title: "t\(index)",
        status: SessionStatusKind(harnessState: state, activity: nil), window: "ms",
        root: "/r", anonymous: false, host: nil, conversation: nil)
    }
    var windows = [SuiteSnapshot.Window(pairingID: id, name: "ms", sessions: sessions, reachable: true)]
    for _ in 0..<unreachable {
      windows.append(.init(pairingID: UUID(), name: "x", sessions: [], reachable: false))
    }
    return SuiteSnapshot(windows: windows, pairedCount: paired ?? windows.count)
  }

  @Test func theSentenceCountsStatesAndNothingElse() {
    let snapshot = Self.snapshot(["working", "working", "approval", "waiting", "idle"])
    #expect(snapshot.sentence() == "2 working, 2 waiting on you, 1 idle.")
  }

  @Test func theSentenceOmitsEmptyStates() {
    #expect(Self.snapshot(["idle", "idle", "idle"]).sentence() == "3 idle.")
    #expect(Self.snapshot([]).sentence() == "No agents are active.")
  }

  @Test func theSentenceSaysUsageAndUnreachableWindows() {
    let usage = UsageMemory.Level(level: 1, detail: "5-hour 82%", at: Date())
    #expect(
      Self.snapshot(["working"], unreachable: 1).sentence(usage: usage)
        == "1 working. Usage is nearing its limit, 5-hour 82%. One window couldn't be reached.")
    #expect(
      Self.snapshot(["idle"], unreachable: 2).sentence()
        == "1 idle. 2 windows couldn't be reached.")
  }

  @Test func nothingPairedSaysSo() {
    let none = SuiteSnapshot(windows: [], pairedCount: 0)
    #expect(none.sentence() == "No windows are paired yet. Open FXIsoscope to pair one.")
  }

  // MARK: Entities

  @Test func entitiesListThoseWaitingOnTheUserFirstAndOpenThroughATap() async {
    let fake = Self.fake([
      Self.entry("s1", state: "working", title: "cheery-owl", conversation: "c1"),
      Self.entry("s2", state: "approval", title: "calm-fox", conversation: "c2"),
    ])
    let snapshot = await SuiteReader.read([Self.target(fake)], session: fake.session)
    let entities = SessionQuery.entities(in: snapshot)
    #expect(entities.map(\.title) == ["calm-fox", "cheery-owl"])
    let tap = entities[0].tap
    #expect(tap?.session == "s2")
    #expect(tap?.conversation == "c2")
    #expect(tap?.root == "/Users/me/fx-agents")
    #expect(entities[0].id.hasSuffix("/s2/c2"))
  }

  @Test func aSessionOfAWindowWithNoKnownRootCannotBeTapped() async {
    let fake = Self.fake([Self.entry("s1", state: "idle", title: "a")])
    let snapshot = await SuiteReader.read([Self.target(fake, root: nil)], session: fake.session)
    #expect(SessionQuery.entities(in: snapshot).first?.tap == nil)
  }

  // MARK: Usage

  @Test func usageIsRememberedAndFreshForADay() throws {
    let defaults = try #require(UserDefaults(suiteName: "SiriIntentsTests.\(UUID())"))
    let now = Date()
    UsageMemory.remember(
      [try #require(UsageLimits(payload: Self.usage(used: 0.9, status: "allowed_warning")))],
      defaults: defaults)
    let recalled = try #require(UsageMemory.recall(defaults: defaults))
    #expect(recalled.level == 1)
    #expect(recalled.sentence.hasPrefix("Usage is nearing its limit"))
    #expect(UsageMemory.recall(defaults: defaults, now: now.addingTimeInterval(25 * 3600)) == nil)
    #expect(UsageMemory.recall(defaults: UserDefaults(suiteName: "empty.\(UUID())")!) == nil)
  }

  private static func usage(used: Double, status: String) -> String {
    #"{"type":"usage-limits","source":"claude-subscription","observed_at":\#(Int(Date().timeIntervalSince1970)),"status":"\#(status)","limiting_window":"five_hour","windows":[{"name":"five_hour","utilization":\#(used),"status":"\#(status)"}]}"#
  }
}
