import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The rows' cogs spin from output ticks (item 131522, isos-2 of fx-agents-arch's
/// `docs/2026-11-30-working-cog-rows-and-size-design.md`): the tick store, the window icon's
/// time, and asking for the ticks after a hello that offers them.
@MainActor
struct OutputTicksTests {
  @Test func aTickSetsTheTimeOfEachKnownSession() {
    var ticks = OutputTicks()
    ticks.receive(["s1", "s2"], at: 100, known: ["s1", "s2"])
    #expect(ticks.lastKick("s1") == 100)
    #expect(ticks.lastKick("s2") == 100)
    ticks.receive(["s1"], at: 101, known: ["s1", "s2"])
    #expect(ticks.lastKick("s1") == 101, "a later tick moves the time on")
    #expect(ticks.lastKick("s2") == 100, "a session not named keeps its time")
  }

  @Test func anUnknownIdIsIgnored() {
    var ticks = OutputTicks()
    ticks.receive(["s9"], at: 100, known: ["s1"])
    #expect(ticks.lastKick("s9") == nil)
    #expect(ticks.last.isEmpty)
  }

  @Test func aSessionThatHasLeftIsDropped() {
    var ticks = OutputTicks()
    ticks.receive(["s1", "s2"], at: 100, known: ["s1", "s2"])
    ticks.receive([], at: 101, known: ["s1"])
    #expect(ticks.lastKick("s1") == 100)
    #expect(ticks.lastKick("s2") == nil, "s2 is no longer in the list")
  }

  /// A shell's worker ticks by its worker id (`workers`, isos-1): known ones get the time,
  /// an unknown one is ignored, one that has left is dropped, and a tick naming no workers
  /// keeps the workers' times.
  @Test func aWorkerTickSetsTheTimeOfEachKnownWorker() {
    var ticks = OutputTicks()
    ticks.receive([], at: 100, known: ["s1"], workers: ["w1", "w9"], knownWorkers: ["w1", "w2"])
    #expect(ticks.lastWorkerKick("w1") == 100)
    #expect(ticks.lastWorkerKick("w9") == nil, "not a shell here")
    #expect(ticks.lastKick("s1") == nil, "a worker's tick isn't its session's")
    ticks.receive(["s1"], at: 101, known: ["s1"], knownWorkers: ["w1", "w2"])
    #expect(ticks.lastWorkerKick("w1") == 100, "a session's tick keeps the worker's time")
    ticks.receive([], at: 102, known: ["s1"], workers: ["w2"], knownWorkers: ["w2"])
    #expect(ticks.lastWorkerKick("w1") == nil, "w1's shell has gone")
    #expect(ticks.lastWorkerKick("w2") == 102)
  }

  /// A hello naming `output-ticks` asks for them once; a tick then stamps a listed session.
  @Test func aHelloOfferingTicksAsksForThemAndATickStampsTheSession() async {
    let fake = FakeHarness()
    let hello =
      #"{"type":"hello","protocol":1,"version":"1.170.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1,"features":["output-ticks"]}"#
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), hello], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      switch type {
      case "watch-output-ticks":
        return .init(status: 200, lines: [#"{"type":"watching-output-ticks","req":"\#(req)"}"#])
      default:
        return .init(
          status: 200,
          lines: [
            #"{"type":"sessions","req":"\#(req)","sessions":[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"working","conversation":"C1"}}]}"#
          ])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    #expect(
      await eventually {
        fake.seen.contains { FakeHarness.request($0.body).type == "watch-output-ticks" }
      })
    #expect(await eventually { harness.sessions.contains { $0.session == "s1" } })

    let before = Date.now.timeIntervalSinceReferenceDate
    harness.handle(.message(.outputTicks(sessions: ["s1", "s9"])))
    #expect((harness.outputTicks.lastKick("s1") ?? 0) >= before, "stamped with the phone's clock")
    #expect(harness.outputTicks.lastKick("s9") == nil, "not in the list")
  }

  /// An older harness offers no ticks, so none are asked for.
  @Test func aHelloWithoutTheFeatureAsksForNoTicks() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let req = FakeHarness.request(body).req
      return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    #expect(await eventually { fake.seen.contains { FakeHarness.request($0.body).type == "list" } })
    // a moment more, so an ask sent just after the hello would be seen
    try? await Task.sleep(for: .milliseconds(300))
    #expect(!fake.seen.contains { FakeHarness.request($0.body).type == "watch-output-ticks" })
  }
}
