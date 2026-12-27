import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Resuming from the harness's log (fx-macroharness 0.12.0): the phone counts the stream
/// lines it has taken in and reopens with `?client=ID&received=N`; the harness answers
/// `caught_up` `queued` (the lines from N, no replay) or `replay` (the full catch-up).
@MainActor
struct HarnessResumeTests {
  private static func event(_ text: String) -> String {
    #"{"type":"event","session":"s1","payload":{"type":"answer","text":"\#(text)"}}"#
  }

  private static func client(_ id: Int, resumed: Bool, caughtUp: String? = nil) -> String {
    let caught = caughtUp.map { #","caught_up":"\#($0)""# } ?? ""
    return #"{"type":"client","client":\#(id),"resumed":\#(resumed)\#(caught)}"#
  }

  /// A connection to `fake`, answering `attach`, `list` and the rest with an error.
  private func connection(_ fake: FakeHarness) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "attach":
        return .init(
          status: 200,
          lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#])
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  /// The query of each stream opened, in order.
  private func streamQueries(_ fake: FakeHarness) -> [String?] {
    fake.seen.filter { $0.method == "GET" && $0.path == "/v1/stream" }.map(\.query)
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> Int {
    fake.seen.filter { FakeHarness.request($0.body).type == type }.count
  }

  private func attaches(_ fake: FakeHarness) -> Int { requests(fake, "attach") }

  // MARK: The count

  @Test func theCountIsKeptAcrossResumesAndResetForANewClient() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200,
        lines: [Self.client(4, resumed: false), FakeHarness.hello, Self.event("a"), Self.event("b")]),
      .init(
        status: 200,
        lines: [Self.client(4, resumed: true, caughtUp: "queued"), FakeHarness.hello, Self.event("c")]),
      .init(
        status: 200,
        lines: [Self.client(9, resumed: false), FakeHarness.hello, Self.event("d")],
        stayOpen: true),
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually(timeout: .seconds(10)) { streamQueries(fake).count == 3 })
    #expect(
      streamQueries(fake) == [nil, "client=4&received=2", "client=4&received=3"],
      "the first stream names no client; then the lines so far, hello not counted")
    #expect(await eventually { harness.received == 1 }, "a new client counts from 0")
    harness.suspend()
  }

  // MARK: The harness's two answers

  @Test func queuedCarriesOnWithNoAttachAndNoReplay() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [Self.client(4, resumed: false), FakeHarness.hello, Self.event("one")]),
      .init(
        status: 200,
        lines: [Self.client(4, resumed: true, caughtUp: "queued"), FakeHarness.hello, Self.event("two")],
        stayOpen: true),
    ]
    let harness = connection(fake)
    let watch = harness.watch("s1")
    harness.connect()
    #expect(await eventually(timeout: .seconds(10)) {
      watch.transcript.entries.map(\.content) == [.answer("one"), .answer("two")]
    })
    #expect(streamQueries(fake).last == "client=4&received=1")
    // The transcript is complete when the stream's lines are in, which says nothing about
    // the attach (a request of its own, sent once the first `list` reply is in): wait for
    // the phone to be attached and for the resumed stream's own `list`, whose request
    // follows the point where a resumed stream would attach again.
    #expect(await eventually(timeout: .seconds(10)) { watch.isAttached && requests(fake, "list") >= 2 })
    #expect(attaches(fake) == 1, "the same transcript, carried on")
    #expect(harness.watches["s1"] === watch)
    harness.suspend()
  }

  @Test func replaySwapsTheCatchUpIn() async {
    let fake = FakeHarness()
    let stamp = "2026-11-07-101010+1100"
    fake.streams = [
      .init(status: 200, lines: [Self.client(4, resumed: false), FakeHarness.hello, Self.event("one")]),
      .init(
        status: 200,
        lines: [
          Self.client(4, resumed: true, caughtUp: "replay"),
          #"{"type":"attached","session":"s1","kind":"agent","location":"ms"}"#,
          #"{"type":"event","session":"s1","payload":{"type":"history-begin","conversation":"\#(stamp)","reason":"request"}}"#,
          #"{"type":"event","session":"s1","payload":{"type":"history","entry":{"kind":"assistant","seq":1,"at":"t","text":"replayed","calls":0}}}"#,
          #"{"type":"event","session":"s1","payload":{"type":"history-done","omitted":0}}"#,
        ],
        stayOpen: true),
    ]
    let harness = connection(fake)
    let watch = harness.watch("s1")
    harness.connect()
    #expect(await eventually(timeout: .seconds(10)) {
      watch.transcript.entries.map(\.content) == [.answer("replayed"), .historyEnd]
    })
    // a line is counted (`.counted`) just after it's handled, so wait for the last count
    #expect(await eventually(timeout: .seconds(10)) { harness.received == 1 + 4 }, "the catch-up counts too")
    #expect(!watch.isCatchingUp)
    harness.suspend()
  }
}
