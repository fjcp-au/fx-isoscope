import Foundation
import MacroHarness
import MacsRemoteAPI
import MicroProtocol
import Testing

@testable import FXIsoscope

/// One paired harness: its status, the session list kept by broadcasts, traffic routed to
/// the session it's for, starting a session without losing its first lines, re-attaching
/// after a long drop, a resumed stream's resend taken in one turn, and pairing through
/// the probe.
@MainActor
struct HarnessConnectionTests {
  private func pairing(_ fake: FakeHarness) -> Pairing {
    Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
  }

  /// A connection to `fake`, which answers `list`, `attach`, `detach`, `stop` and
  /// `start` (after `startDelay`) as a harness would.
  private func connection(
    _ fake: FakeHarness, sessions: String = "[]", startDelay: TimeInterval = 0
  ) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":\#(sessions)}"#])
      case "attach":
        return .init(
          status: 200,
          lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#])
      case "detach":
        return .init(status: 200, lines: [#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#])
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s4","kind":"agent","location":"ms","pid":42}"#],
          delay: startDelay)
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    return HarnessConnection(pairing: pairing(fake), token: "tok", session: fake.session)
  }

  private func message(_ line: String) -> HarnessConnection.Inbound {
    .message(HarnessMessage(line: line)!)
  }

  private static func event(_ session: String, _ payload: String) -> String {
    #"{"type":"event","session":"\#(session)","payload":\#(payload)}"#
  }

  // MARK: Status and the list

  @Test func connectingReadsTheHelloAndTheList() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let harness = connection(
      fake, sessions: #"[{"session":"s1","kind":"agent","location":"ms","watchers":1,"pid":9},{"session":"s2","kind":"terminal","location":"ms","watchers":1}]"#)
    harness.connect()
    #expect(await eventually { harness.sessions.count == 2 })
    #expect(harness.status == .online)
    #expect(harness.root == "/Users/me/fx-agents")
    #expect(harness.name == "fx-agents")
    #expect(harness.version == "0.6.0")
    #expect(harness.agentSessions.map(\.session) == ["s1"])
    harness.suspend()
    #expect(harness.status == .suspended)
  }

  @Test func aHelloInAnotherProtocolStopsTheConnection() {
    let harness = HarnessConnection(
      pairing: pairing(FakeHarness()), token: "t", session: FakeHarness().session)
    harness.handle(message(#"{"type":"hello","protocol":2,"version":"9.0.0","kinds":[],"root":"/","client":1}"#))
    #expect(harness.status == .incompatible(2))
    #expect(harness.status.explanation.contains("Update FXIsoscope"))
    harness.connect()
    #expect(harness.status == .incompatible(2), "it stays stopped")
  }

  @Test func refusalsStopForGood() {
    let harness = HarnessConnection(
      pairing: pairing(FakeHarness()), token: "t", session: FakeHarness().session)
    harness.handle(.stream(.refused(.unauthorized)))
    #expect(harness.status == .unauthorized)
    #expect(harness.status.isRefused)
    harness.handle(.stream(.dropped("gone")))
    #expect(harness.status == .reconnecting("gone"))
  }

  @Test func broadcastsKeepTheListAndEndTheWatch() {
    let fake = FakeHarness()
    let harness = connection(fake)
    harness.handle(message(#"{"type":"session-started","session":"s3","kind":"agent","location":"ms"}"#))
    #expect(harness.sessions.map(\.session) == ["s3"])
    let watch = harness.watch("s3")
    harness.handle(message(#"{"type":"session-ending","session":"s3","reason":"stopped"}"#))
    #expect(harness.sessions.isEmpty)
    #expect(watch.hasEnded)
    #expect(watch.transcript.entries.last?.content == .status("MICA was stopped."))
  }

  @Test func aSessionThatExitsByItselfSaysItsCode() {
    let harness = connection(FakeHarness())
    let watch = harness.watch("s5")
    harness.handle(message(#"{"type":"session-ended","session":"s5","reason":"exited","code":1}"#))
    #expect(watch.transcript.entries.last?.content == .status("MICA ended (exit code 1)."))
  }

  // MARK: Routing

  @Test func trafficGoesToItsOwnSessionOnly() {
    let harness = connection(FakeHarness())
    let one = harness.watch("s1")
    let two = harness.watch("s2")
    harness.handle(message(Self.event("s2", #"{"type":"answer","text":"for two"}"#)))
    harness.handle(message(Self.event("s9", #"{"type":"answer","text":"for nobody"}"#)))
    harness.handle(message(#"{"type":"diagnostic","session":"s1","text":"stderr of one"}"#))
    #expect(one.transcript.entries.map(\.content) == [.diagnostic("stderr of one")])
    #expect(two.transcript.entries.map(\.content) == [.answer("for two")])
  }

  @Test func aSessionLetGoDetachesButDoesntStop() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let harness = connection(fake)
    var clock = Date(timeIntervalSince1970: 1_000_000)
    harness.now = { clock }
    harness.connect()
    #expect(await eventually { harness.status == .online })
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    harness.unwatch("s1")
    clock += HarnessConnection.keptFor + 1
    _ = harness.watch("s2")  // the next screen lets the old one go
    #expect(harness.watches["s1"] == nil)
    #expect(await eventually { fake.seen.contains { FakeHarness.request($0.body).type == "detach" } })
    #expect(!fake.seen.contains { FakeHarness.request($0.body).type == "stop" })
    harness.suspend()
  }

  @Test func aWatchOpenedBeforeTheStreamAttachesOnceItOpens() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let harness = connection(fake)
    let watch = harness.watch("s1")
    #expect(!fake.seen.contains { FakeHarness.request($0.body).type == "attach" })
    harness.connect()
    #expect(await eventually { watch.isAttached })
    harness.suspend()
  }

  @Test func aNewClientAfterALongDropAttachesAgain() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    _ = harness.watch("s1")
    let attaches = { fake.seen.filter { FakeHarness.request($0.body).type == "attach" }.count }
    #expect(await eventually { attaches() == 1 })
    harness.handle(.stream(.opened(client: 4, resumed: true)))
    try? await Task.sleep(for: .milliseconds(200))
    #expect(attaches() == 1, "a resumed client keeps its sessions")
    harness.handle(.stream(.opened(client: 8, resumed: false)))
    #expect(await eventually { attaches() == 2 })
    harness.suspend()
  }

  // MARK: A resumed stream's resend (item 121609)

  /// A connection whose `s1` is idle, its lines counted; the count before the resume.
  private func idleAgent(_ harness: HarnessConnection) -> Int {
    harness.handle(.stream(.opened(client: 4, resumed: false)))
    harness.handle(message(
      #"{"type":"session-started","session":"s1","kind":"agent","location":"ms","summary":{"state":"idle"}}"#))
    harness.handle(.counted)
    return harness.received
  }

  /// The stream resumes and resends four updates of `s1`, the last one "working".
  private func resumeWithFourUpdates(_ harness: HarnessConnection) {
    harness.handle(.stream(.opened(client: 4, resumed: true)))
    for state in ["working", "idle", "idle", "working"] {
      harness.handle(message(
        #"{"type":"session-updated","session":"s1","summary":{"state":"\#(state)"}}"#))
      harness.handle(.counted)
    }
  }

  @Test func aResumedStreamsResendIsHeldUntilWhole() {
    let harness = connection(FakeHarness())
    harness.resendQuiet = .seconds(60)  // the test takes it itself
    harness.resendCap = .seconds(60)
    let before = idleAgent(harness)
    resumeWithFourUpdates(harness)
    #expect(harness.summary("s1")?.state == "idle", "none of the resend shows yet")
    #expect(harness.received == before)
    harness.takeResend()
    #expect(harness.summary("s1")?.state == "working", "all of it, in one turn")
    #expect(harness.received == before + 4)
    harness.suspend()
  }

  @Test func aSuspendMidResendCountsNothingHeld() {
    let harness = connection(FakeHarness())
    harness.resendQuiet = .seconds(60)
    harness.resendCap = .seconds(60)
    let before = idleAgent(harness)
    resumeWithFourUpdates(harness)
    harness.suspend()
    #expect(harness.received == before, "the harness sends them again")
    harness.takeResend()  // nothing is held any more
    #expect(harness.summary("s1")?.state == "idle")
    #expect(harness.received == before)
  }

  @Test func aDropTakesTheHeldResendFirst() {
    let harness = connection(FakeHarness())
    harness.resendQuiet = .seconds(60)
    harness.resendCap = .seconds(60)
    let before = idleAgent(harness)
    resumeWithFourUpdates(harness)
    harness.handle(.stream(.dropped("gone")))
    #expect(harness.summary("s1")?.state == "working")
    #expect(harness.received == before + 4)
    #expect(harness.status == .reconnecting("gone"))
    harness.suspend()
  }

  @Test func aReopensCountIncludesTheHeldResend() async {
    let harness = connection(FakeHarness())
    harness.resendQuiet = .seconds(60)
    harness.resendCap = .seconds(60)
    let before = idleAgent(harness)
    resumeWithFourUpdates(harness)
    let barrier = CountBarrier()
    harness.handle(.barrier(barrier))
    #expect(harness.summary("s1")?.state == "working")  // before a `list` reply can land
    let count = await withCheckedContinuation { barrier.wait($0) }
    #expect(count == before + 4, "the held lines are taken first, then counted")
    harness.suspend()
  }

  @Test func theResendIsTakenAfterAQuietGap() async {
    let harness = connection(FakeHarness())
    harness.resendQuiet = .milliseconds(50)
    let before = idleAgent(harness)
    resumeWithFourUpdates(harness)
    // The count, not the state: the `list` replies may land in the wait and set the state.
    #expect(harness.received == before)
    #expect(await eventually { harness.received == before + 4 })
    harness.suspend()
  }

  // MARK: Starting

  @Test func aStartedSessionKeepsItsFirstLines() async throws {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let harness = connection(fake, startDelay: 0.3)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    let start = Task { await harness.startAgent(at: "ms") }
    #expect(await eventually { fake.seen.contains { FakeHarness.request($0.body).type == "start" } })
    // The starter watches from the first line, which can beat the `started` reply.
    harness.handle(message(Self.event(
      "s4", #"{"type":"hello","protocol":2,"version":"1.70.0","features":["live-entries"]}"#)))
    harness.handle(message(Self.event(
      "s4", #"{"type":"prompt","percent":0,"marker":"","time":"t","provider":"p","conversation":"c"}"#)))
    let result = await start.value
    #expect(result == .success("s4"))
    let watch = try #require(harness.watches["s4"])
    #expect(watch.isAttached)
    #expect(watch.transcript.micaVersion == "1.70.0")
    #expect(watch.transcript.gate == .prompt)
    #expect(harness.sessions.map(\.session) == ["s4"])
    let body = try #require(fake.seen.first { FakeHarness.request($0.body).type == "start" }?.body)
    let object = FakeHarness.request(body).object
    #expect(object["kind"] as? String == "agent")
    #expect(object["location"] as? String == "ms")
    harness.suspend()
  }

  @Test func aRefusedStartSaysWhy() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let harness = HarnessConnection(pairing: pairing(fake), token: "t", session: fake.session)
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      return .init(
        status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"ms is not a microspace"}"#])
    }
    harness.connect()
    #expect(await eventually { harness.status == .online })
    let result = await harness.startAgent(at: "ms")
    #expect(result == .failure(.init(message: "ms is not a microspace")))
    #expect(harness.watches.isEmpty)
    harness.suspend()
  }

  // MARK: Locations

  @Test func locationsShowAsTheMacShowsThem() {
    #expect(HarnessLocation.display(".") == "$/")
    #expect(HarnessLocation.display("ms/fx-a") == "$/ms/fx-a/")
  }
}

