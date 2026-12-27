import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Sessions kept in memory: a closed session's screen stays attached for going back to
/// (the last `keptSessions`, each for `keptFor`), and a replay is swapped in whole: over a
/// drawn transcript it never blanks it, and on a first open it draws once (045059).
@MainActor
struct HarnessKeepTests {
  private static let stamp = "2026-11-07-101010+1100"

  /// A connection to `fake`, online as client 4, answering `attach` and `detach`, and
  /// listing `s1` and `s2` (what a new client finds kept and listed, it keeps).
  private func online(_ fake: FakeHarness) async -> HarnessConnection {
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false)], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "attach":
        return .init(
          status: 200,
          lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#])
      case "detach":
        return .init(status: 200, lines: [#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#])
      case "list":
        return .init(
          status: 200,
          lines: [
            #"{"type":"sessions","req":"\#(req)","sessions":[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"idle","conversation":"2026-11-10-200000+1100"}},{"session":"s2","kind":"agent","location":"ms","watchers":1,"summary":{"state":"idle","conversation":"2026-11-10-215841+1100"}}]}"#
          ])
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  private func count(_ fake: FakeHarness, _ type: String) -> Int {
    fake.seen.filter { FakeHarness.request($0.body).type == type }.count
  }

  private func detached(_ fake: FakeHarness) -> [String] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == "detach" }
      .compactMap { $0.object["session"] as? String }
  }

  // MARK: Keeping

  @Test func goingBackToAClosedSessionShowsItAtOnce() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    watch.receive(.event(session: "s1", payload: #"{"type":"answer","text":"kept"}"#))
    harness.unwatch("s1")
    #expect(harness.kept["s1"] != nil)
    #expect(harness.watches["s1"] === watch, "kept, attached and live")
    watch.receive(.event(session: "s1", payload: #"{"type":"answer","text":"meanwhile"}"#))

    let again = harness.watch("s1")
    #expect(again === watch, "the same transcript, with what came meanwhile")
    #expect(again.transcript.entries.map(\.content) == [.answer("kept"), .answer("meanwhile")])
    try? await Task.sleep(for: .milliseconds(100))
    #expect(count(fake, "attach") == 1, "no attach, so no replay")
    #expect(count(fake, "detach") == 0)
    harness.suspend()
  }

  @Test func onlyTheLatestFewAreKept() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    var clock = Date(timeIntervalSince1970: 1_000_000)
    harness.now = { clock }
    let sessions = (1...HarnessConnection.keptSessions + 2).map { "s\($0)" }
    for session in sessions {
      let watch = harness.watch(session)
      #expect(await eventually { watch.isAttached })
      harness.unwatch(session)
      clock += 1
    }
    #expect(harness.kept.count == HarnessConnection.keptSessions)
    #expect(harness.watches["s1"] == nil && harness.watches["s2"] == nil, "the oldest go")
    #expect(await eventually { Set(detached(fake)) == ["s1", "s2"] })
    harness.suspend()
  }

  @Test func aKeptSessionGoesAfterAWhile() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    var clock = Date(timeIntervalSince1970: 1_000_000)
    harness.now = { clock }
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    harness.unwatch("s1")
    clock += HarnessConnection.keptFor - 1
    _ = harness.watch("s2")
    #expect(harness.watches["s1"] != nil, "not yet")
    clock += 2
    harness.unwatch("s2")
    #expect(harness.watches["s1"] == nil)
    #expect(await eventually { detached(fake) == ["s1"] })
    harness.suspend()
  }

  @Test func aScreenCoveredAndBackIsStillOnScreen() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    _ = harness.watch("s1")  // the cover's dismissal shows it again before...
    harness.unwatch("s1")  // ...its disappearance is counted
    #expect(harness.kept["s1"] == nil, "one screen still shows it")
    harness.unwatch("s1")
    #expect(harness.kept["s1"] != nil)
    harness.suspend()
  }

  @Test func aKeptSessionThatEndsIsLetGoWithoutADetach() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    harness.unwatch("s1")
    harness.handle(
      .message(HarnessMessage(line: #"{"type":"session-ended","session":"s1","reason":"exited","code":0}"#)!))
    #expect(harness.watches["s1"] == nil)
    #expect(harness.kept.isEmpty)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(count(fake, "detach") == 0)
    harness.suspend()
  }

  @Test func afterALongDropOnlyTheScreenOnShowAttachesAgain() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let shown = harness.watch("s1")
    let kept = harness.watch("s2")
    #expect(await eventually { shown.isAttached && kept.isAttached })
    kept.receive(.event(session: "s2", payload: #"{"type":"answer","text":"cached"}"#))
    harness.unwatch("s2")
    #expect(count(fake, "attach") == 2)

    harness.handle(.stream(.opened(client: 9, resumed: false)))  // a new client
    #expect(await eventually { count(fake, "attach") == 3 }, "the screen on show")
    #expect(!kept.isAttached)
    #expect(kept.transcript.entries.map(\.content) == [.answer("cached")], "kept to show")
    #expect(kept.isCatchingUp, "but from before the gap: a tap opening it says so")

    #expect(harness.watch("s2") === kept)
    #expect(await eventually { count(fake, "attach") == 4 }, "attached again once opened")
    harness.suspend()
  }

  // MARK: A replay never blanks the transcript

  private func watch() -> HarnessAgentWatch {
    let watch = HarnessAgentWatch(session: "s1", sendInput: { _, _ in })
    watch.attached()
    return watch
  }

  private func feed(_ watch: HarnessAgentWatch, _ line: String) {
    watch.receive(.event(session: "s1", payload: line))
  }

  private static func begin(_ reason: String) -> String {
    #"{"type":"history-begin","conversation":"\#(stamp)","reason":"\#(reason)"}"#
  }

  private static func history(_ seq: Int, _ text: String) -> String {
    #"{"type":"history","entry":{"kind":"assistant","seq":\#(seq),"at":"t","text":"\#(text)","calls":0}}"#
  }

  @Test func aReplayOverADrawnTranscriptSwapsInWhole() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("request"))
    #expect(watch.isCatchingUp)
    feed(watch, Self.history(1, "one"))
    #expect(watch.transcript.entries.map(\.content) == [.answer("before")], "still shown")
    feed(watch, Self.history(2, "two"))
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(!watch.isCatchingUp)
    #expect(
      watch.transcript.entries.map(\.content) == [.answer("one"), .answer("two"), .historyEnd])
  }

  @Test func aFirstOpensReplayIsHeldUntilItsEnd() {
    let watch = watch()
    feed(watch, Self.begin("request"))
    #expect(watch.isCatchingUp, "held, not drawn line by line")
    feed(watch, Self.history(1, "one"))
    feed(watch, Self.history(2, "two"))
    #expect(watch.transcript.entries.isEmpty, "nothing drawn before the end")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(!watch.isCatchingUp)
    #expect(
      watch.transcript.entries.map(\.content) == [.answer("one"), .answer("two"), .historyEnd])
  }

  @Test func anyOtherLineEndsAHeldReplay() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("switch"))
    feed(watch, Self.history(1, "one"))
    feed(watch, #"{"type":"answer","text":"live"}"#)  // a replay that never says done
    #expect(!watch.isCatchingUp)
    #expect(
      watch.transcript.entries.map(\.content) == [.answer("one"), .historyEnd, .answer("live")])
  }

  @Test func showEarlierAndAStartAreNotHeld() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("more"))
    #expect(!watch.isCatchingUp, "prepended, nothing cleared")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    feed(watch, Self.begin("start"))
    #expect(!watch.isCatchingUp, "a fresh process's replay doesn't clear")
  }

  // MARK: A transcript from before a gap says so until its catch-up is in

  private static let approval =
    #"{"type":"approve","command":"run-shell","detail":"ls"}"#

  /// The user, 13 Nov: a notification's tap opened its session "a few messages back in
  /// time", with no approval showing: the transcript kept from before the phone was let
  /// go, shown while the catch-up was on its way.
  @Test func aLostAttachmentIsStaleUntilItsReplayIsIn() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    watch.lostAttachment()
    #expect(watch.isCatchingUp)
    watch.attached()
    #expect(watch.isCatchingUp, "attached, the catch-up still to come")
    feed(watch, #"{"type":"conversation-changed","id":"\#(Self.stamp)","stamp":"\#(Self.stamp)"}"#)
    #expect(watch.isCatchingUp, "the last values come before the replay")
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    feed(watch, Self.approval)
    #expect(!watch.isCatchingUp)
    #expect(watch.transcript.entries.first?.content == .answer("one"))
    guard case .approve? = watch.transcript.gate else {
      Issue.record("the approval shows: \(String(describing: watch.transcript.gate))")
      return
    }
  }

  @Test func aLostAttachmentWithNothingShownIsNotStale() {
    let watch = watch()
    watch.lostAttachment()
    #expect(!watch.isCatchingUp)
  }

  /// 104248, cause 1 (arch's option A): a catch-up that doesn't begin within the patience lets
  /// go of the controls, but the screen still says the transcript is behind.
  @Test func aCatchUpThatNeverBeginsLetsGoButSaysItsBehind() async {
    let watch = watch()
    watch.catchUpPatience = .milliseconds(50)
    feed(watch, #"{"type":"answer","text":"before"}"#)
    watch.lostAttachment()
    watch.attached()
    #expect(!watch.isBehind, "still catching up")
    #expect(await eventually { !watch.isCatchingUp })
    #expect(watch.isBehind, "no history-done yet: what shows is from before the gap")
  }

  @Test func aSlowReplayHoldsPastThePatience() async throws {
    let watch = watch()
    watch.catchUpPatience = .milliseconds(50)
    feed(watch, #"{"type":"answer","text":"before"}"#)
    watch.lostAttachment()
    watch.attached()
    feed(watch, Self.begin("request"))
    try await Task.sleep(for: .milliseconds(200))
    #expect(watch.isCatchingUp, "the replay has begun: it's on its way")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(!watch.isCatchingUp)
  }

  /// 104248, cause 1: a catch-up slower than `catchUpPatience` to begin let go of
  /// "Catching up" while the old transcript still showed, so it looked current; now it says
  /// it's behind until the replay begins, or a Retry (a lost attachment) starts over.
  @Test func aSlowCatchUpStillSaysTheTranscriptIsBehind() async throws {
    let watch = watch()
    watch.catchUpPatience = .milliseconds(50)
    feed(watch, #"{"type":"answer","text":"before"}"#)
    watch.lostAttachment()
    #expect(watch.isCatchingUp)
    watch.attached()
    try await Task.sleep(for: .milliseconds(200))
    #expect(
      watch.isCatchingUp || watch.isBehind, "no history-done yet: what shows is from before the gap")
    feed(watch, Self.begin("request"))
    #expect(watch.isCatchingUp && !watch.isBehind, "the replay has begun: it's on its way")
    feed(watch, Self.history(1, "one"))
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(!watch.isCatchingUp && !watch.isBehind)
    try await Task.sleep(for: .milliseconds(200))
    #expect(!watch.isBehind, "the attach's patience doesn't come back")
  }

  /// 104248's review: the attach's patience running out after a fast catch-up is in isn't
  /// "behind".
  @Test func aFastCatchUpIsNeverBehind() async throws {
    let watch = watch()
    watch.catchUpPatience = .milliseconds(50)
    feed(watch, #"{"type":"answer","text":"before"}"#)
    watch.lostAttachment()
    watch.attached()
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    try await Task.sleep(for: .milliseconds(200))
    #expect(!watch.isCatchingUp && !watch.isBehind)
  }

  @Test func aRetryOrAnEndIsNoLongerBehind() async {
    let retried = watch()
    retried.catchUpPatience = .milliseconds(50)
    feed(retried, #"{"type":"answer","text":"before"}"#)
    retried.lostAttachment()
    retried.attached()
    #expect(await eventually { retried.isBehind })
    retried.lostAttachment()  // Retry: `HarnessConnection.reattach`
    #expect(retried.isCatchingUp && !retried.isBehind)
    let ended = watch()
    ended.catchUpPatience = .milliseconds(50)
    feed(ended, #"{"type":"answer","text":"before"}"#)
    ended.lostAttachment()
    ended.attached()
    #expect(await eventually { ended.isBehind })
    ended.ended(HarnessExit(code: 0))
    #expect(!ended.isBehind)
  }

  /// 104248, cause 2: a second whole replay begun inside a held one ended the hold, drawing
  /// the first replay half done; it now replaces it, and draws whole at its own end.
  @Test func aSecondReplayInsideAHeldOneReplacesIt() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    feed(watch, Self.history(2, "two"))
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "again"))
    #expect(watch.isCatchingUp, "still held")
    #expect(watch.transcript.entries.map(\.content) == [.answer("before")], "nothing drawn yet")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(!watch.isCatchingUp)
    #expect(watch.transcript.entries.map(\.content) == [.answer("again"), .historyEnd])
  }

  /// 104248's review: a shell's frames held with a replay that a second one replaces aren't
  /// lost: the harness counted them, so it won't send them again.
  @Test func aReplacedReplayKeepsItsShellFrames() {
    let watch = watch()
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1")]))
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    let bytes = Data("hi".utf8).base64EncodedString()
    feed(watch, #"{"type":"shell-output","shell":"1","data":"\#(bytes)"}"#)
    feed(watch, Self.history(2, "two"))
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "again"))
    var got = Data()
    watch.terminal("1")?.output = { got.append($0) }
    #expect(got.isEmpty, "held with the replay")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(String(decoding: got, as: UTF8.self) == "hi", "once, at the replay's end")
  }

  @Test func aReplayGoneQuietLetsGoButStillDrawsWhole() async {
    let watch = watch()
    watch.replayPatience = 0.05
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    #expect(watch.isCatchingUp)
    #expect(await eventually { !watch.isCatchingUp })
    #expect(watch.transcript.entries.isEmpty, "still held")
    feed(watch, #"{"type":"history-done","omitted":0}"#)
    #expect(watch.transcript.entries.map(\.content) == [.answer("one"), .historyEnd])
  }

  @Test func anEndOrARefusalIsNotCatchingUp() {
    let ended = watch()
    feed(ended, #"{"type":"answer","text":"before"}"#)
    ended.lostAttachment()
    ended.ended(HarnessExit(code: 0))
    #expect(!ended.isCatchingUp)
    let refused = watch()
    feed(refused, #"{"type":"answer","text":"before"}"#)
    refused.lostAttachment()
    refused.attachFailed("no session s1")
    #expect(!refused.isCatchingUp)
  }

  @Test func aHeldReplayIsAppliedWhenTheSessionEnds() {
    let watch = watch()
    feed(watch, #"{"type":"answer","text":"before"}"#)
    feed(watch, Self.begin("request"))
    feed(watch, Self.history(1, "one"))
    watch.ended(HarnessExit(code: 0))
    #expect(!watch.isCatchingUp)
    #expect(watch.transcript.entries.first?.content == .answer("one"))
  }
}
