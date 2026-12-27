import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// An open agent screen follows its agent across an FXMacroscope relaunch: the new harness
/// numbers its sessions from `s1`, so the agent may come back under another id, later (the
/// Mac's resume queue starts them one by one), or not at all, and its old id may name
/// another agent. A screen is matched by its agent's location and conversation, never by id
/// alone, and never shows another conversation's session.
@MainActor
struct RelaunchFollowTests {
  private typealias Listed = (id: String, location: String, conversation: String?)

  private static let arch = "2026-11-10-215841+1100"
  private static let other = "2026-11-10-200000+1100"

  private static let helloWithResume =
    #"{"type":"hello","protocol":1,"version":"1.120.0","kinds":["agent","mover","terminal","resume"],"root":"/Users/me/fx-agents","client":1}"#

  private static func info(_ listed: Listed) -> String {
    let summary = listed.conversation.map { #","summary":{"state":"idle","conversation":"\#($0)"}"# } ?? ""
    return #"{"session":"\#(listed.id)","kind":"agent","location":"\#(listed.location)","watchers":1\#(summary)}"#
  }

  /// `fake` answers as a harness with these sessions: `list` gives them, `attach` works
  /// for them and is refused for any other, and `start` (the resume session) gives `s8`.
  private func runs(_ fake: FakeHarness, _ sessions: [Listed]) {
    let list = sessions.map(Self.info).joined(separator: ",")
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
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s8","kind":"resume","location":"."}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
  }

  /// A connection to `fake`, online as client 4 (serving the resume queue when `resume`),
  /// once its first list is in.
  private func online(_ fake: FakeHarness, listing count: Int, resume: Bool = false) async -> HarnessConnection {
    let lines = [FakeHarness.clientLine(4, resumed: false)] + (resume ? [Self.helloWithResume] : [])
    fake.streams = [.init(status: 200, lines: lines, stayOpen: true)]
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && Self.agents(harness) == count })
    if resume { #expect(await eventually { harness.resumeWatch?.isAttached == true }) }
    return harness
  }

  /// FXMacroscope relaunched: a new client, whose first list gives `sessions`.
  private func relaunched(_ fake: FakeHarness, _ harness: HarnessConnection, _ sessions: [Listed]) async {
    runs(fake, sessions)
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { Self.agents(harness) == sessions.count && harness.status == .online })
    try? await Task.sleep(for: .milliseconds(100))  // the list's reply is checked
  }

  /// The sessions listed, less the resume queue's own (joined when the harness serves it).
  private static func agents(_ harness: HarnessConnection) -> Int {
    harness.sessions.filter { $0.kind != HarnessKinds.resume }.count
  }

  private func attaches(_ fake: FakeHarness, _ session: String) -> Int {
    fake.seen.map { FakeHarness.request($0.body) }
      .filter { $0.type == "attach" && $0.object["session"] as? String == session }.count
  }

  private func say(_ watch: HarnessAgentWatch, _ text: String) {
    watch.receive(.event(session: watch.session, payload: #"{"type":"answer","text":"\#(text)"}"#))
  }

  private func started(_ harness: HarnessConnection, _ session: String, at location: String, _ conversation: String?) {
    let summary = conversation.map { HarnessSessionSummary(state: "idle", conversation: $0) }
    harness.handle(
      .message(.sessionStarted(session: session, kind: HarnessKinds.agent, location: location, summary: summary)))
  }

  private func updated(_ harness: HarnessConnection, _ session: String, _ conversation: String) {
    harness.handle(.message(.sessionUpdated(
      session: session, summary: HarnessSessionSummary(state: "idle", conversation: conversation))))
  }

  /// The resume queue's snapshot, each entry `(stamp, state)`, on the resume session `s8`.
  private func queue(_ harness: HarnessConnection, _ entries: [(String, String)]) throws {
    let items = entries.map {
      #"{"microspace":"ms/arch","stamp":"\#($0.0)","name":"arch","address":"ms/arch","why":"mid-turn","state":"\#($0.1)"}"#
    }
    let payload = #"{"type":"resume-queue","state":"running","entries":[\#(items.joined(separator: ","))]}"#
    let line = #"{"type":"event","session":"s8","payload":\#(payload)}"#
    harness.handle(.message(try #require(HarnessMessage(line: line))))
  }

  /// An agent screen on `s3`, showing arch's conversation, attached and with a line.
  private func archOnScreen(_ harness: HarnessConnection) async -> HarnessAgentWatch {
    let watch = harness.watch("s3")
    #expect(await eventually { watch.isAttached })
    say(watch, "arch's")
    return watch
  }

  // MARK: (a) Listed under another id

  @Test func aScreenMovesToItsAgentsNewIdAndNeverShowsTheOldIdsAgent() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [("s3", "ms/arch", Self.other), ("s5", "ms/arch", Self.arch)])
    #expect(await eventually { harness.relocations["s3"] == "s5" })
    #expect(harness.watches["s3"] === old, "the screen keeps what it shows until it moves")
    #expect(old.away == .waiting)
    #expect(old.transcript.entries.map(\.content) == [.answer("arch's")])
    #expect(attaches(fake, "s3") == 1, "never attached to the other agent")
    updated(harness, "s3", Self.other)
    #expect(old.transcript.entries.map(\.content) == [.answer("arch's")])

    // The screen moves: a watch of `s5`, and the old one let go.
    let moved = harness.watch("s5")
    #expect(await eventually { moved.isAttached })
    harness.unwatch("s3")
    #expect(harness.watches["s3"] == nil)
    #expect(harness.kept["s3"] == nil)
    harness.suspend()
  }

  @Test func aMovedScreensOldIdIsNeverRelocatedAgain() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    _ = await archOnScreen(harness)
    await relaunched(fake, harness, [("s3", "ms/arch", Self.other), ("s5", "ms/arch", Self.arch)])
    #expect(await eventually { harness.relocations["s3"] == "s5" })
    #expect(harness.relocation(of: "s3") == "s5")
    _ = harness.watch("s5")
    harness.unwatch("s3")
    #expect(harness.relocations["s3"] == nil)

    // The user taps the s3 row, now the other conversation: s3 itself, not arch's s5.
    let other = harness.watch("s3")
    #expect(await eventually { other.isAttached })
    #expect(other.away == nil)
    #expect(harness.relocation(of: "s3") == nil)
    #expect(attaches(fake, "s3") == 2)
    harness.suspend()
  }

  @Test func aSessionStartedBeforeTheFirstListIsFollowedOnceTheListIsIn() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)
    runs(fake, [("s3", "ms/arch", Self.other), ("s5", "ms/arch", Self.arch)])
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    started(harness, "s5", at: "ms/arch", Self.arch)
    #expect(harness.relocations.isEmpty, "held until the first list")
    #expect(await eventually { harness.relocations["s3"] == "s5" })
    #expect(old.away == .waiting)
    #expect(attaches(fake, "s3") == 1)
    harness.suspend()
  }

  @Test func aSecondNewClientWhileWaitingFollowsTheAgentAgain() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)
    await relaunched(fake, harness, [])
    #expect(await eventually { old.away == .notBack })

    await relaunched(fake, harness, [("s6", "ms/arch", Self.arch)])
    #expect(await eventually { harness.relocations["s3"] == "s6" })
    #expect(harness.watches["s3"] === old)
    #expect(attaches(fake, "s3") == 1)
    harness.suspend()
  }

  @Test func closingAWaitingScreenLetsGoOfEverythingByItsId() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)
    await relaunched(fake, harness, [])
    #expect(await eventually { old.away != nil })
    harness.unwatch("s3")
    #expect(harness.watches["s3"] == nil)
    #expect(harness.kept["s3"] == nil)
    #expect(harness.relocations.isEmpty)
    // Nothing follows the agent for it any more.
    started(harness, "s9", at: "ms/arch", Self.arch)
    #expect(harness.relocations.isEmpty)
    harness.suspend()
  }

  // MARK: (b) Not listed yet

  @Test func aScreenWaitsForItsAgentAndFollowsItWhenItStarts() async throws {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1, resume: true)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [("s3", "ms/mitp", Self.other)])
    #expect(await eventually { harness.resumeWatch?.isAttached == true && old.away == .waiting })
    #expect(harness.relocations.isEmpty)
    try queue(harness, [(Self.other, "starting"), (Self.arch, "queued")])
    #expect(old.away == .waiting, "still in the queue")

    // Started without its conversation (MICA names it just after): not matched yet.
    started(harness, "s7", at: "ms/arch", nil)
    #expect(harness.relocations.isEmpty)
    updated(harness, "s7", Self.arch)
    #expect(harness.relocations["s3"] == "s7")
    #expect(attaches(fake, "s3") == 1)
    harness.suspend()
  }

  @Test func aScreenWaitingUnderItsOwnIdStartsOverWhenItsAgentComesBackThere() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [])
    #expect(await eventually { old.away != nil })
    runs(fake, [("s3", "ms/arch", Self.arch)])
    started(harness, "s3", at: "ms/arch", Self.arch)
    #expect(await eventually { harness.watches["s3"].map { $0 !== old && $0.isAttached } == true })
    #expect(harness.watches["s3"]?.away == nil)
    #expect(harness.watches["s3"]?.transcript.entries.isEmpty == true, "caught up afresh")
    #expect(harness.relocations.isEmpty)
    harness.suspend()
  }

  // MARK: (c) Not coming back

  @Test func aScreenGivesUpWhenTheQueueEndsWithoutItsAgent() async throws {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1, resume: true)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [])
    #expect(await eventually { harness.resumeWatch?.isAttached == true && old.away == .waiting }, "no snapshot yet")
    try queue(harness, [(Self.arch, "starting")])
    #expect(old.away == .waiting)
    try queue(harness, [(Self.arch, "failed")])
    #expect(old.away == .notBack)

    // A later start of the agent still moves it.
    started(harness, "s9", at: "ms/arch", Self.arch)
    #expect(harness.relocations["s3"] == "s9")
    harness.suspend()
  }

  @Test func aScreenGivesUpWhenTheQueueSaysNothingForItsPatience() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1, resume: true)
    harness.awayPatience = .milliseconds(300)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [])
    #expect(await eventually { harness.resumeWatch?.isAttached == true && old.away != nil })
    #expect(await eventually { old.away == .notBack }, "no snapshot within its patience")
    started(harness, "s9", at: "ms/arch", Self.arch)
    #expect(harness.relocations["s3"] == "s9", "a later start still moves it")
    harness.suspend()
  }

  @Test func withoutAQueueAScreenGivesUpAtOnce() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)
    await relaunched(fake, harness, [])
    #expect(await eventually { old.away == .notBack })
    harness.suspend()
  }

  // MARK: (d) The same harness

  @Test func theSameAgentUnderTheSameIdStaysAfterALongDrop() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [("s3", "ms/arch", Self.arch)])
    #expect(await eventually { attaches(fake, "s3") == 2 })
    #expect(harness.watches["s3"] === old)
    #expect(old.away == nil)
    #expect(harness.relocations.isEmpty)
    #expect(old.transcript.entries.map(\.content) == [.answer("arch's")])
    harness.suspend()
  }

  // MARK: (e, f) A conversation never known

  @Test func aKeptWatchWhoseConversationWasNeverKnownIsDropped() async {
    let fake = FakeHarness()
    runs(fake, [("s2", "ms/b", nil)])
    let harness = await online(fake, listing: 1)
    let kept = harness.watch("s2")
    #expect(await eventually { kept.isAttached })
    harness.unwatch("s2")
    #expect(harness.kept["s2"] != nil)

    await relaunched(fake, harness, [("s2", "ms/b", Self.other)])
    #expect(await eventually { harness.watches["s2"] == nil })
    #expect(harness.kept.isEmpty)
    #expect(attaches(fake, "s2") == 1)
    harness.suspend()
  }

  @Test func anOpenScreenWhoseConversationWasNeverKnownWaits() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/arch", nil)])
    let harness = await online(fake, listing: 1)
    let old = await archOnScreen(harness)

    await relaunched(fake, harness, [("s3", "ms/mitp", Self.other)])
    #expect(await eventually { old.away != nil })
    #expect(harness.watches["s3"] === old)
    #expect(harness.relocations.isEmpty)
    #expect(attaches(fake, "s3") == 1, "never shows whatever has the id now")
    updated(harness, "s3", Self.other)
    started(harness, "s4", at: "ms/arch", Self.arch)
    #expect(harness.watches["s3"] === old)
    #expect(harness.relocations.isEmpty, "it can't tell which agent it was")
    harness.suspend()
  }

  // MARK: The parts

  @Test func anAgentIsTheLowestIdRunningItsConversationAtItsLocation() {
    func identity(_ location: String, _ conversation: String?, kind: String = HarnessKinds.agent)
      -> HarnessSessionIdentity
    {
      HarnessSessionIdentity(kind: kind, location: location, conversation: conversation)
    }
    let agent = HarnessConnection.FollowedAgent(location: "ms/arch", conversation: Self.arch)
    let now = [
      "s12": identity("ms/arch", Self.arch),
      "s4": identity("ms/arch", Self.arch),
      "s1": identity("ms/mitp", Self.arch),
      "s2": identity("ms/arch", Self.other),
      "s3": identity("ms/arch", nil),
    ]
    #expect(HarnessConnection.session(running: agent, in: now) == "s4")
    #expect(HarnessConnection.followedAgent(identity("ms/arch", nil)) == nil, "no conversation yet")
    #expect(HarnessConnection.followedAgent(identity("ms/arch", "")) == nil)
    #expect(HarnessConnection.followedAgent(identity("ms/arch", Self.arch, kind: HarnessKinds.terminal)) == nil)
    #expect(HarnessConnection.followedAgent(identity("ms/arch", Self.arch)) == agent)
  }

  @Test func aQueueEntryStillToStartIsPending() {
    #expect([ResumeEntryState.queued, .starting, .held, .unknown].allSatisfy(HarnessConnection.isPending))
    #expect(![ResumeEntryState.skipped, .failed].contains(where: HarnessConnection.isPending))
  }

  @Test func theLastOpenedScreenIsFoundByItsConversation() async {
    let fake = FakeHarness()
    runs(fake, [("s3", "ms/mitp", Self.other), ("s5", "ms/arch", Self.arch)])
    let harness = await online(fake, listing: 2)
    #expect(AppState.lastOpenedSession("s5", conversation: Self.arch, on: harness)?.session == "s5")
    #expect(AppState.lastOpenedSession("s3", conversation: Self.arch, on: harness)?.session == "s5")
    #expect(AppState.lastOpenedSession("s3", conversation: nil, on: harness)?.session == "s3")
    #expect(AppState.lastOpenedSession("s3", conversation: "2026-01-01-000000+1100", on: harness) == nil)
    harness.suspend()
  }
}
