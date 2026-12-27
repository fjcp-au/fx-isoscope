import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// "Starting…" for ever, and a tap that shows nothing (arch → isos 20261121083341): the
/// work line's rules, the Mac found unreachable, the watch's clock and its log lines, and
/// the connection log itself.
@MainActor
struct ConnectionTroubleTests {
  private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private func line(
    working: Bool = true, says: Bool = false, ended: Bool = false, offline: String? = nil,
    after seconds: TimeInterval
  ) -> WorkLine {
    WorkLine.state(
      isWorking: working, saysWorking: says, hasEnded: ended, offlineWords: offline,
      lastHeard: t0, now: t0.addingTimeInterval(seconds))
  }

  // MARK: The work line

  @Test func startingGivesWayToNoResponseAfterThePatience() {
    #expect(line(after: 0) == .starting)
    #expect(line(after: WorkLine.patience - 1) == .starting)
    #expect(line(after: WorkLine.patience) == .noResponse)
    #expect(WorkLine.patience == HTTPHarnessTransport.streamIdleTimeout)
  }

  @Test func workingNeverTimesOut() {
    #expect(line(says: true, after: 10 * 60) == .working)
  }

  @Test func idleOrEndedShowsNothing() {
    #expect(line(working: false, after: 10 * 60) == .nothing)
    #expect(line(ended: true, offline: "Down.", after: 0) == .nothing)
  }

  @Test func theLinkDownReplacesStartingAndWorking() {
    let words = "Can't reach the Mac: is Tailscale on?"
    #expect(line(offline: words, after: 0) == .offline(words))
    #expect(line(says: true, offline: words, after: 0) == .offline(words))
    #expect(line(working: false, offline: words, after: 0) == .offline(words))
  }

  // MARK: Reaching the Mac

  @Test func tailscaleLinksAskAboutTailscale() {
    #expect(HarnessConnection.isTailscale("home-mac.example.ts.net"))
    #expect(HarnessConnection.isTailscale("100.101.12.7"))
    #expect(!HarnessConnection.isTailscale("100.200.12.7"))
    #expect(!HarnessConnection.isTailscale("192.168.1.20"))
    #expect(!HarnessConnection.isTailscale("home-mac.local"))
  }

  /// Only a link with no route asks about Tailscale; a Mac that refuses the connection is
  /// on the link with nothing listening (isos/reviewer, 20261121084930).
  @Test func theWordsFollowWhyTheMacWasUnreachable() {
    func words(_ code: URLError.Code, _ host: String) -> String {
      HarnessConnection.unreachableWords(
        HTTPHarnessTransport.unreached(URLError(code)), host: host)
    }
    let tailscale = "Can't reach the Mac: is Tailscale on?"
    for code in [URLError.timedOut, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet] {
      #expect(words(code, "mac.tail1.ts.net") == tailscale)
      #expect(words(code, "100.101.12.7") == tailscale)
      #expect(words(code, "mac.local").hasPrefix("Can't reach the Mac: is it awake"))
    }
    #expect(
      words(.cannotConnectToHost, "mac.tail1.ts.net")
        == "The Mac isn't listening — is the window still shared?")
    #expect(words(.networkConnectionLost, "mac.tail1.ts.net") == "The connection to the Mac dropped.")
    #expect(HTTPHarnessTransport.unreached(URLError(.cannotConnectToHost)).kind == .notListening)
    #expect(HTTPHarnessTransport.unreached(URLError(.badServerResponse)).kind == .other)
  }

  @Test func aMacNotOnTheLinkIsUnreachable() async {
    let fake = FakeHarness()  // only for its URLSession: no fake answers this host
    let pairing = Pairing(
      id: UUID(), baseURL: URL(string: "http://nowhere.tail1.ts.net:8123/")!, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.reachPause = .zero
    harness.connect()
    #expect(await eventually { harness.reach != .unknown })
    #expect(harness.reach != .reachable)
    #expect(harness.offlineWords == "Can't reach the Mac: is Tailscale on?")
    harness.suspend()
    #expect(harness.reach == .unknown)
  }

  @Test func aMacThatAnswersIsReachableWhileTheStreamWaits() async {
    let fake = FakeHarness()
    fake.streams = [.init(status: 500)]  // the stream drops; the next one never says hello
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.reachPause = .zero
    harness.connect()
    #expect(await eventually { harness.reach == .reachable })
    #expect(harness.offlineWords == harness.status.explanation)
    #expect(fake.seen.contains { $0.method == "GET" && $0.path == "/" && $0.authorization == nil })
    harness.suspend()
  }

  // MARK: The watch's clock and log

  private final class Lines: @unchecked Sendable {
    var all: [String] = []
  }

  private func watch(_ now: @escaping () -> Date) -> (HarnessAgentWatch, Lines) {
    let lines = Lines()
    let watch = HarnessAgentWatch(session: "s1") { _, _ in }
    watch.clock = now
    watch.heardNothingYet()  // the clock starts on the test's time
    watch.log = { lines.all.append($0) }
    return (watch, lines)
  }

  @Test func anyLineFromTheSessionRestartsTheClock() {
    var now = t0
    let (watch, _) = watch { now }
    #expect(watch.lastHeard == t0)
    now = t0.addingTimeInterval(30)
    watch.receive(.event(session: "s1", payload: #"{"type":"title","activity":"thinking"}"#))
    #expect(watch.lastHeard == now)
    now = t0.addingTimeInterval(100)
    watch.heardNothingYet()
    #expect(watch.lastHeard == now)
  }

  @Test func theLogTimesTheAttachTheCatchUpAndTheGate() {
    var now = t0
    let (watch, lines) = watch { now }
    watch.attachAsked()
    now = t0.addingTimeInterval(0.5)
    watch.attached()
    now = t0.addingTimeInterval(1)
    watch.receive(
      .event(
        session: "s1",
        payload: #"{"type":"history-begin","conversation":"2026-11-21-101010+1100","reason":"request"}"#))
    watch.receive(.event(session: "s1", payload: #"{"type":"history-done","omitted":0}"#))
    now = t0.addingTimeInterval(2)
    watch.receive(
      .event(session: "s1", payload: #"{"type":"approve","command":"run-shell: ls","detail":"{}"}"#))
    #expect(lines.all.first == "attach asked")
    #expect(lines.all.contains("attached in 0.50 s"))
    #expect(lines.all.contains("catch-up begun, 1.00 s after the attach"))
    #expect(lines.all.contains("approval shown, 2.00 s after the attach"))
    // Once per gate.
    watch.receive(.event(session: "s1", payload: #"{"type":"title","activity":"thinking"}"#))
    #expect(lines.all.filter { $0.hasPrefix("approval shown") }.count == 1)
  }

  @Test func aRefusedAttachIsLogged() {
    let (watch, lines) = watch { self.t0 }
    watch.attachAsked()
    watch.attachFailed("no such session")
    #expect(lines.all.last == "attach refused in 0.00 s: no such session")
  }

  // MARK: The connection log

  private func defaults() -> UserDefaults {
    let name = "ConnectionLogTests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name)!
  }

  @Test func theLogKeepsTheNewestFirstUpToItsLimit() {
    let defaults = defaults()
    for i in 0..<(ConnectionLog.limit + 5) {
      ConnectionLog.record("line \(i)", defaults: defaults, now: t0)
    }
    let lines = ConnectionLog.lines(defaults: defaults)
    #expect(lines.count == ConnectionLog.limit)
    #expect(lines.first?.hasSuffix("  line \(ConnectionLog.limit + 4)") == true)
    ConnectionLog.clear(defaults: defaults)
    #expect(ConnectionLog.lines(defaults: defaults).isEmpty)
  }

  @Test func theSharedTextIsOldestFirstUnderAHeading() {
    let defaults = defaults()
    ConnectionLog.record("first", defaults: defaults, now: t0)
    ConnectionLog.record("second", defaults: defaults, now: t0.addingTimeInterval(1.25))
    let text = ConnectionLog.text(defaults: defaults, now: t0).split(separator: "\n")
    #expect(text.first?.hasPrefix("FXIsoscope connection log, 2 lines") == true)
    #expect(text[1].hasSuffix("  first"))
    #expect(text[2].hasSuffix("  second"))
    #expect(ConnectionLog.seconds(1.256) == "1.26 s")
  }
}
