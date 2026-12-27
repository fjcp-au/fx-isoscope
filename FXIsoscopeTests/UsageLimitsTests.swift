import Foundation
import MacroHarness
import MacsRemoteAPI
import MicroProtocol
import Testing

@testable import FXIsoscope

extension MicaUsageLimits {
  /// The figures in a `usage-limits` line or session-event payload, as the board reads
  /// them (`UsageLimitsBoard.receive(payload:)`); nil for any other text.
  init?(payload: String) {
    guard payload.contains("usage-limits"), case .usageLimits(let figures)? = MicaMessage(line: payload)
    else { return nil }
    self = figures
  }
}

/// The account's usage limits (fx-microprotocol 1.79.0's `usage-limits`): read from any
/// session's events, the newest kept per source on each connection and across them, and
/// the gauge's lines. The decoding and wording are the shared code's (MicroProtocol,
/// tested there); these cover what this app adds. The aliases (`UsageLimits`,
/// `UsageLimitsGauge`) keep the names unambiguous beside MicroProtocol's.
@MainActor
struct UsageLimitsTests {
  private static let observed = 1_794_390_000

  /// The spec's example, observed `at`, the five-hour window `used`.
  private static func event(
    at observed: Int = observed, used: Double = 0.24, source: String = "claude-subscription",
    status: String = "allowed", overageInUse: Bool = false
  ) -> String {
    #"{"type":"usage-limits","source":"\#(source)","observed_at":\#(observed),"status":"\#(status)","resets_at":1794402600,"limiting_window":"five_hour","windows":[{"name":"five_hour","utilization":\#(used),"resets_at":1794402600,"status":"\#(status)"},{"name":"seven_day","utilization":0.17,"resets_at":1794535200,"status":"allowed"}],"overage":{"status":"allowed","in_use":\#(overageInUse),"resets_at":1796083200}}"#
  }

  private static func limits(_ payload: String) throws -> UsageLimits {
    try #require(UsageLimits(payload: payload))
  }

  // MARK: Reading the event

  @Test func theSpecsExampleReads() throws {
    let limits = try Self.limits(Self.event())
    #expect(limits.source == "claude-subscription")
    #expect(limits.observedAt == Date(timeIntervalSince1970: 1_794_390_000))
    #expect(limits.limitingWindow == "five_hour")
    #expect(limits.windows.map(\.name) == ["five_hour", "seven_day"])
    #expect(limits.windows.first?.utilization == 0.24)
    #expect(limits.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_794_402_600))
    #expect(limits.overage?.inUse == false)
  }

  @Test(arguments: [
    #"{"type":"answer","text":"usage-limits"}"#,
    #"{"type":"usage-limits","observed_at":1794390000}"#,
    #"{"type":"usage-limits","source":"claude-subscription"}"#,
    #"{"type":"usage","input":1,"output":2}"#,
    "not json, but says usage-limits",
  ])
  func anythingElseIsNotFigures(payload: String) {
    #expect(UsageLimits(payload: payload) == nil)
  }

  @Test func onlySourceAndObservedAtAreNeededAndUnknownsAreKept() throws {
    let limits = try Self.limits(
      #"{"type":"usage-limits","source":"other","observed_at":1,"windows":[{"name":"monthly_thing","status":"brand_new"},{"utilization":0.5}],"extra":true}"#
    )
    #expect(limits.status == nil && limits.resetsAt == nil && limits.overage == nil)
    #expect(limits.windows.map(\.name) == ["monthly_thing"], "the nameless window skipped")
    let gauge = UsageLimitsGauge(limits, now: Date(timeIntervalSince1970: 0))
    #expect(gauge.lines.map(\.label) == ["Monthly thing"])
    #expect(gauge.lines.first?.level == .normal, "an unknown status is no alarm")
  }

  // MARK: Newest wins

  @Test func theNewerFiguresOfASourceWinWhicheverCameLast() throws {
    let older = try Self.limits(Self.event(at: Self.observed, used: 0.2))
    let newer = try Self.limits(Self.event(at: Self.observed + 60, used: 0.3))
    let other = try Self.limits(Self.event(at: Self.observed - 600, source: "another"))
    let held = UsageLimitsBoard()
    #expect(held.keep(newer))
    #expect(!held.keep(older), "a late, older report changes nothing")
    #expect(held.limits["claude-subscription"] == newer, "a late, older report doesn't win")
    #expect(held.keep(other))
    #expect(held.limits.count == 2, "each source its own")
    let behind = UsageLimitsBoard()
    behind.keep(older)
    #expect(
      UsageLimitsBoard.newest(across: [behind, held]).map(\.source)
        == ["another", "claude-subscription"])
    #expect(UsageLimitsBoard.newest(across: [behind, held]).last == newer)
  }

  @Test func aConnectionKeepsTheNewestFromAnySessionsEvents() throws {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    #expect(harness.usageLimits.limits.isEmpty)
    harness.handle(.message(.event(session: "s1", payload: Self.event(at: Self.observed + 60, used: 0.5))))
    harness.handle(.message(.event(session: "s2", payload: Self.event(at: Self.observed, used: 0.1))))
    harness.handle(.message(.event(session: "s2", payload: #"{"type":"answer","text":"hi"}"#)))
    #expect(harness.usageLimits.limits.count == 1)
    #expect(harness.usageLimits.limits["claude-subscription"]?.windows.first?.utilization == 0.5)
  }

  /// Only a line that can carry usage is parsed (045059's isos-2): a replayed history line
  /// that only names it in its text is skipped, whatever its key order.
  @Test func onlyALineThatCanCarryUsageIsParsed() {
    #expect(HarnessConnection.mayCarryUsage(Self.event()))
    #expect(HarnessConnection.mayCarryUsage(#"{"type":"usage-spend","source":"x"}"#))
    #expect(!HarnessConnection.mayCarryUsage(#"{"type":"answer","text":"hi"}"#))
    #expect(
      !HarnessConnection.mayCarryUsage(
        #"{"seq":1,"type":"history","line":"{\"type\":\"usage-limits\"}"}"#))
    #expect(
      !HarnessConnection.mayCarryUsage(#"{"line":"usage-limits","type":"history","seq":1}"#))
  }

  @Test func theAppShowsTheNewestAcrossItsWindows() throws {
    let state = AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      harnessSession: FakeHarness().session, probe: { _ in .harness }, demo: nil)
    #expect(state.usageLimits.isEmpty, "nothing until a session reports figures")
    let one = state.pairHarness(try #require(PairingLink(string: "http://mac.local:8123/?t=a")))
    let two = state.pairHarness(try #require(PairingLink(string: "http://mac.local:8124/?t=b")))
    one.suspend()
    two.suspend()
    one.handle(.message(.event(session: "s1", payload: Self.event(at: Self.observed, used: 0.4))))
    two.handle(.message(.event(session: "s9", payload: Self.event(at: Self.observed + 5, used: 0.45))))
    #expect(state.usageLimits.count == 1)
    #expect(state.usageLimits.first?.windows.first?.utilization == 0.45)
  }

  // MARK: The gauge

  @Test func theGaugeSaysEachWindowAndWarnsNearTheCap() throws {
    let now = Date(timeIntervalSince1970: TimeInterval(Self.observed))
    let calm = UsageLimitsGauge(try Self.limits(Self.event()), now: now)
    #expect(calm.lines.map(\.label) == ["5-hour", "Weekly"])
    #expect(calm.lines.map(\.percent) == [24, 17])
    #expect(calm.lines.map(\.level) == [.normal, .normal])
    #expect(calm.overage == nil, "overage only while in use")
    #expect(calm.accessibilityText.hasPrefix("5-hour 24% · Resets "))
    #expect(calm.lines.first?.timeGone != nil, "the window's time gone, from the shared gauge")
    #expect(calm.accessibilityText.contains("% of the time gone"))
    var unknown = calm.lines[0]
    unknown.timeGone = nil
    #expect(!unknown.spoken.contains("time gone"), "no line, nothing said")
    #expect(UsageBar.markOffset(timeGone: 0, width: 80) == 0, "kept inside the bar")
    #expect(UsageBar.markOffset(timeGone: 1, width: 80) == 80 - UsageBar.markWidth)
    #expect(UsageBar.markOffset(timeGone: 0.5, width: 80) == 40 - UsageBar.markWidth / 2)

    let near = UsageLimitsGauge(try Self.limits(Self.event(used: 0.8)), now: now)
    #expect(near.lines.first?.level == .warning, "80% or more")
    let warned = UsageLimitsGauge(try Self.limits(Self.event(status: "allowed_warning")), now: now)
    #expect(warned.lines.first?.level == .warning)
    let capped = UsageLimitsGauge(
      try Self.limits(Self.event(used: 1, status: "rejected", overageInUse: true)), now: now)
    #expect(capped.lines.first?.level == .error)
    #expect(capped.overage == "Overage in use")
  }

  @Test func theDemoSendsFiguresThatShowBothTones() throws {
    let now = Date()
    let gauge = UsageLimitsGauge(try Self.limits(DemoSession.usageLimits(now: now)), now: now)
    #expect(gauge.lines.map(\.level) == [.normal, .warning])
  }
}
