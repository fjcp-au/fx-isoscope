import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// A harness numbers its sessions from `s1` each time it starts, so after FXMacroscope
/// relaunches an id the phone knew can name another session. A new client's first `list`
/// reply drops what it doesn't confirm, and a watch that couldn't attach is never handed
/// back for a later session with its id. (An agent screen following its agent to another
/// id: `RelaunchFollowTests`.)
@MainActor
struct HarnessRelaunchTests {
  private static func info(_ session: String, _ location: String, _ conversation: String?) -> String {
    let summary = conversation.map { #","summary":{"state":"idle","conversation":"\#($0)"}"# } ?? ""
    return #"{"session":"\#(session)","kind":"agent","location":"\#(location)","watchers":1\#(summary)}"#
  }

  /// `fake` answers as a harness with these sessions: `list` gives them, `attach` works
  /// for them and is refused ("no session …") for any other.
  private func runs(_ fake: FakeHarness, _ sessions: [(id: String, location: String, conversation: String?)]) {
    let list = sessions.map { Self.info($0.id, $0.location, $0.conversation) }.joined(separator: ",")
    let ids = Set(sessions.map(\.id))
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[\#(list)]}"#])
      case "attach" where ids.contains(session):
        return .init(
          status: 200,
          lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#])
      case "attach":
        return .init(
          status: 200,
          lines: [#"{"type":"error","req":"\#(req)","session":"\#(session)","message":"no session \#(session)"}"#])
      case "detach":
        return .init(status: 200, lines: [#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
  }

  /// A connection to `fake`, online as client 4, once its first list is in.
  private func online(_ fake: FakeHarness, listing count: Int) async -> HarnessConnection {
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.sessions.count == count })
    return harness
  }

  private func attaches(_ fake: FakeHarness, _ session: String) -> Int {
    fake.seen.map { FakeHarness.request($0.body) }
      .filter { $0.type == "attach" && $0.object["session"] as? String == session }.count
  }

  private func say(_ watch: HarnessAgentWatch, _ text: String) {
    watch.receive(.event(session: watch.session, payload: #"{"type":"answer","text":"\#(text)"}"#))
  }

  private static let arch = "2026-11-10-215841+1100"
  private static let other = "2026-11-10-200000+1100"

  // MARK: A new client's first list

  @Test func aNewHarnessesListDropsWhatItDoesntConfirm() async {
    let fake = FakeHarness()
    runs(
      fake,
      [("s1", "ms/a", Self.other), ("s2", "ms/b", Self.other), ("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 3)
    let shown = harness.watch("s1")
    let gone = harness.watch("s2")
    let reused = harness.watch("s3")
    #expect(await eventually { shown.isAttached && gone.isAttached && reused.isAttached })
    say(shown, "one's")
    say(reused, "arch's")
    harness.unwatch("s2")
    harness.unwatch("s3")
    harness.handle(.message(.sessionUpdated(
      session: "s3", summary: HarnessSessionSummary(state: "working", conversation: Self.arch))))
    #expect(harness.lastActive("s3") != nil)
    #expect(harness.kept.count == 2)

    // FXMacroscope relaunched: the same `s1`, no `s2`, and `s3` is another microspace's.
    runs(fake, [("s1", "ms/a", Self.other), ("s3", "ms/mitp", nil)])
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { harness.watches.count == 1 && attaches(fake, "s1") == 2 })
    #expect(harness.watches["s1"] === shown, "confirmed: the same watch, attached again")
    #expect(harness.kept.isEmpty)
    #expect(harness.lastActive("s3") == nil, "the old session's")
    #expect(harness.sessions.first { $0.session == "s3" }?.location == "ms/mitp")
    #expect(attaches(fake, "s2") == 1 && attaches(fake, "s3") == 1, "neither by its old id")

    let fresh = harness.watch("s3")
    #expect(fresh !== reused)
    #expect(fresh.transcript.entries.isEmpty, "not arch's transcript")
    #expect(await eventually { fresh.isAttached })
    harness.suspend()
  }

  @Test func anOpenScreenNeverTakesItsIdWhenItNamesAnotherConversation() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = harness.watch("s3")
    #expect(await eventually { old.isAttached })
    say(old, "arch's")

    runs(fake, [("s3", "ms/arch", Self.other)])  // the same microspace, another conversation
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { old.away != nil }, "it waits for its own agent")
    #expect(harness.watches["s3"] === old)
    #expect(old.transcript.entries.map(\.content) == [.answer("arch's")])
    #expect(attaches(fake, "s3") == 1, "never attached to the other conversation")
    harness.unwatch("s3")  // the screen's one appearance still balances
    #expect(harness.watches["s3"] == nil)
    #expect(harness.kept["s3"] == nil, "nothing of the other agent's to keep")
    harness.suspend()
  }

  @Test func aSessionTheListConfirmsKeepsItsTranscript() async {
    let fake = FakeHarness()
    runs(fake, [("s1", "ms/a", Self.other), ("s2", "ms/b", Self.arch)])
    let harness = await online(fake, listing: 2)
    let shown = harness.watch("s1")
    let kept = harness.watch("s2")
    #expect(await eventually { shown.isAttached && kept.isAttached })
    say(kept, "cached")
    harness.unwatch("s2")

    // A long drop, the same harness.
    runs(fake, [("s1", "ms/a", Self.other), ("s2", "ms/b", Self.arch)])
    harness.handle(.stream(.opened(client: 9, resumed: false)))
    #expect(await eventually { attaches(fake, "s1") == 2 })
    #expect(harness.watches["s1"] === shown)
    #expect(harness.watches["s2"] === kept)
    #expect(kept.transcript.entries.map(\.content) == [.answer("cached")])
    harness.suspend()
  }

  // MARK: A watch that couldn't attach

  @Test func aWatchThatCouldntAttachIsntHandedBack() async {
    let fake = FakeHarness()
    runs(fake, [])
    let harness = await online(fake, listing: 0)
    let failed = harness.watch("s3")
    #expect(await eventually { failed.problem != nil })
    #expect(failed.transcript.entries.count == 1, "the note saying why")
    harness.unwatch("s3")
    #expect(harness.watches["s3"] == nil, "not kept")
    #expect(harness.kept.isEmpty)

    runs(fake, [("s3", "ms/mitp", nil)])
    harness.handle(
      .message(.sessionStarted(session: "s3", kind: HarnessKinds.agent, location: "ms/mitp", summary: nil)))
    let fresh = harness.watch("s3")
    #expect(fresh !== failed)
    #expect(await eventually { fresh.isAttached })
    #expect(fresh.problem == nil)
    #expect(fresh.transcript.entries.isEmpty)
    harness.suspend()
  }

  @Test func aScreenLeftOnAFailedWatchDoesntTakeAnAgentItCantTellIsItsOwn() async {
    let fake = FakeHarness()
    runs(fake, [])
    let harness = await online(fake, listing: 0)
    let failed = harness.watch("s3")
    #expect(await eventually { failed.problem != nil })

    runs(fake, [("s3", "ms/mitp", Self.other)])
    harness.handle(
      .message(.sessionStarted(session: "s3", kind: HarnessKinds.agent, location: "ms/mitp", summary: nil)))
    harness.handle(.message(.sessionUpdated(
      session: "s3", summary: HarnessSessionSummary(state: "idle", conversation: Self.other))))
    try? await Task.sleep(for: .milliseconds(100))
    #expect(harness.watches["s3"] === failed, "its conversation was never known")
    #expect(attaches(fake, "s3") == 1)

    // Opened again from its row: a new watch, of the session the row shows.
    let again = harness.watch("s3")
    #expect(again === harness.watches["s3"])
    #expect(again !== failed)
    harness.suspend()
  }
}
