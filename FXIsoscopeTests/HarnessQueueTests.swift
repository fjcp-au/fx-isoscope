import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Mail and the on-idle queue on the harness path (fx-macroharness 0.8.0 to 0.9.0), against
/// a fake harness over HTTP: the mail marks and their clearing, an agent row's mail count,
/// submitting at the prompt or queuing while busy, a line that lost the race, taking an
/// entry back (and its refusal), the queue's order and whose each entry is, and a
/// session's end dropping its queue.
@MainActor
struct HarnessQueueTests {
  /// Answers for the fake's requests about the queue.
  struct Answers: Sendable {
    /// The `input` refusal's message, if refused.
    var refuseInput: String?
    /// The `queue` refusal's message, if refused.
    var refuseQueue: String?
    /// The `unqueue` refusal's message, if refused.
    var refuseUnqueue: String?
  }

  /// A connection to `fake`, online as client 5, that answers `attach`, `detach`, `list`,
  /// `input`, `queue` (as entry `q9`) and `unqueue` as `answers` says.
  private func online(
    _ fake: FakeHarness, stream lines: [String] = [], answers: Answers = Answers(),
    resumed: Bool = false
  ) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(5, resumed: resumed), FakeHarness.hello] + lines,
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      func error(_ message: String) -> FakeHarness.Response {
        .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","session":"\#(session)","message":"\#(message)"}"#])
      }
      switch type {
      case "input":
        return answers.refuseInput.map(error) ?? .init(status: 204)
      case "queue":
        return answers.refuseQueue.map(error)
          ?? .init(status: 200, lines: [#"{"type":"queued","req":"\#(req)","session":"\#(session)","id":"q9"}"#])
      case "unqueue":
        let id = object["id"] as? String ?? ""
        return answers.refuseUnqueue.map(error)
          ?? .init(status: 200, lines: [#"{"type":"unqueued","req":"\#(req)","session":"\#(session)","id":"\#(id)"}"#])
      case "attach":
        return .init(status: 200, lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#])
      case "detach":
        return .init(status: 200, lines: [#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#])
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      default:
        return error("no")
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    _ = await eventually { harness.status == .online }
    return harness
  }

  /// The requests of `type` the phone has sent, in order.
  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.compactMap { seen in
      let (_, kind, object) = FakeHarness.request(seen.body)
      return kind == type ? object : nil
    }
  }

  private func queuedTexts(_ fake: FakeHarness) -> [String] {
    requests(fake, "queue").compactMap { $0["text"] as? String }
  }

  /// An attached watch of `s1`.
  private func watching(_ harness: HarnessConnection) async -> HarnessAgentWatch {
    let watch = harness.watch("s1")
    _ = await eventually { watch.isAttached }
    return watch
  }

  private static let prompt =
    #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#

  private func atPrompt(_ watch: HarnessAgentWatch) {
    watch.receive(.event(session: "s1", payload: Self.prompt))
  }

  private func updated(_ harness: HarnessConnection, _ summary: HarnessSessionSummary) {
    harness.handle(.message(.sessionUpdated(session: "s1", summary: summary)))
  }

  private static let stamp = "2026-11-07-152536+1100-tabs"

  // MARK: Mail

  @Test func mailWaitsMarkedUntilItsCleared() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      stream: [
        #"{"type":"mail-waiting","microspace":"ms","conversation":"\#(Self.stamp)","count":2,"reason":"held-elsewhere"}"#,
        #"{"type":"mail-waiting","microspace":"ms","count":1,"reason":"no-agent"}"#,
        #"{"type":"mail-waiting","microspace":"other","conversation":"\#(Self.stamp)","count":1,"reason":"stopped"}"#,
      ])
    let tabs = HarnessMailKey(microspace: "ms", conversation: Self.stamp)
    let new = HarnessMailKey(microspace: "ms", conversation: nil)
    let other = HarnessMailKey(microspace: "other", conversation: Self.stamp)
    #expect(await eventually { harness.mail.waiting.count == 3 })
    #expect(harness.mail.waiting[tabs] == HarnessMailWaiting(count: 2, reason: .heldElsewhere))
    #expect(harness.mail.waiting[new]?.reason == .noAgent)
    #expect(harness.mail.waiting[other]?.reason == .stopped, "keyed on the microspace too")

    harness.handle(.message(.mailWaiting(microspace: "ms", conversation: Self.stamp, count: 3, reason: .heldElsewhere)))
    #expect(harness.mail.waiting[tabs]?.count == 3, "sent again when the count changes")
    harness.handle(.message(.mailCleared(microspace: "ms", conversation: Self.stamp)))
    #expect(harness.mail.waiting[tabs] == nil)
    #expect(harness.mail.waiting[other] != nil, "another microspace's conversation of that stamp stays")
    harness.handle(.message(.mailCleared(microspace: "ms", conversation: nil)))
    #expect(harness.mail.waiting.keys.map(\.microspace) == ["other"])
    harness.suspend()
  }

  @Test func mailMarksDoNotCountTowardsAttention() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      stream: [
        #"{"type":"session-started","session":"s1","kind":"agent","location":"ms","summary":{"state":"approval"}}"#,
        #"{"type":"mail-waiting","microspace":"ms","conversation":"\#(Self.stamp)","count":3,"reason":"held-elsewhere"}"#,
        #"{"type":"mail-waiting","microspace":"ms","count":1,"reason":"no-agent"}"#,
      ])
    #expect(await eventually { harness.mail.waiting.count == 2 && harness.summary("s1") != nil })
    #expect(harness.attentionCount == 1, "only the agent in approval, not the marks")
    harness.handle(.message(.mailCleared(microspace: "ms", conversation: nil)))
    #expect(harness.attentionCount == 1)
    harness.suspend()
    #expect(harness.attentionCount == 0, "stale while not connected")
  }

  @Test func mailMarksAloneGiveNoAttentionDot() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      stream: [
        #"{"type":"mail-waiting","microspace":"ms","count":1,"reason":"no-agent"}"#,
        #"{"type":"mail-waiting","microspace":"ms","conversation":"\#(Self.stamp)","count":2,"reason":"held-elsewhere"}"#,
      ])
    #expect(await eventually { harness.mail.waiting.count == 2 })
    #expect(harness.attentionCount == 0, "marks with no asking session light no dot")
    #expect(harness.asking.isEmpty, "so a tap has nothing to open")
    harness.suspend()
  }

  @Test func aScratchCardWithMailMarksAndNoAskingAgentCountsNothing() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      stream: [
        #"{"type":"microspaces-changed","items":[{"location":"/Users/me/Scratch/s-1","name":"s-1","scratch":true}]}"#,
        #"{"type":"mail-waiting","microspace":"/Users/me/Scratch/s-1","count":1,"reason":"no-agent"}"#,
      ])
    #expect(await eventually { harness.mail.waiting.count == 1 && harness.folders.items != nil })
    let card = ScratchEntry(
      id: ScratchEntry.windowID(mac: harness.macID), macID: harness.macID, macName: "Mac",
      backing: harness, reader: harness, stored: nil)
    #expect(card.locations == ["/Users/me/Scratch/s-1"])
    #expect(card.attentionCount == 0, "a mark for a scratch microspace lights no card")
    harness.suspend()
  }

  @Test func aNewClientIsToldTheStandingMailAfresh() {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now),
      token: "tok", session: fake.session)
    harness.handle(.message(.mailWaiting(microspace: "ms", conversation: nil, count: 1, reason: .stopped)))
    harness.handle(.stream(.opened(client: 6, resumed: true)))
    #expect(harness.mail.waiting.count == 1, "a resumed client is told nothing again")
    harness.handle(.stream(.opened(client: 7, resumed: false)))
    #expect(harness.mail.waiting.isEmpty, "a new one is sent each standing mark after its hello")
  }

  /// A client back with `caught_up` `replay` may have missed a `mail-cleared`, so it drops
  /// the marks it had when it reads that `caught_up`; the harness sends every standing one
  /// again (isos-9, item 100944: "3 waiting" stayed up an hour after the mail went). A
  /// `queued` resume is complete. The word comes on the `client` line (scopekit 25.2.0,
  /// item 102717), so nothing is guessed from a missing `hello`.
  @Test func aReplayCatchUpDropsTheMarksItHadAndAQueuedOneKeepsThem() throws {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now),
      token: "tok", session: fake.session)
    let stale = HarnessMailKey(microspace: "ms", conversation: Self.stamp)
    let standing = HarnessMailKey(microspace: "other", conversation: nil)
    harness.handle(.message(.mailWaiting(microspace: "ms", conversation: Self.stamp, count: 3, reason: .stopped)))

    // `queued`: `hello` again first, then the lines from the count on.
    let hello = try #require(HarnessMessage(line: FakeHarness.hello))
    harness.handle(.stream(.opened(client: 6, resumed: true, caughtUp: .queued)))
    harness.handle(.message(hello))
    harness.takeResend()
    #expect(harness.mail.waiting.keys.map { $0 } == [stale], "a queued resume missed nothing")

    // `replay`: the marks go as its held resend is taken, in the same turn as every
    // standing `mail-waiting`, which puts back the ones still true; no blink while held.
    harness.handle(.stream(.opened(client: 6, resumed: true, caughtUp: .replay)))
    #expect(harness.mail.waiting.keys.map { $0 } == [stale], "kept while the resend is held")
    harness.handle(.message(.mailWaiting(microspace: "other", conversation: nil, count: 1, reason: .noAgent)))
    harness.takeResend()
    #expect(harness.mail.waiting.keys.map { $0 } == [standing], "the stale mark goes; the resent one stands")

    // A replay with no mark standing sends none: the quiet gap still ends the hold.
    harness.handle(.stream(.opened(client: 6, resumed: true, caughtUp: .replay)))
    harness.takeResend()
    #expect(harness.mail.waiting.isEmpty)
    harness.suspend()
  }

  /// A resumed stream that names no `caught_up` (a harness before it) keeps the marks: no
  /// replay is guessed from a resend with no `hello` any more (item 102717).
  @Test func aResumeThatSaysNothingOfItsCatchUpKeepsTheMarks() {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now),
      token: "tok", session: fake.session)
    harness.handle(.message(.mailWaiting(microspace: "ms", conversation: Self.stamp, count: 3, reason: .stopped)))
    harness.handle(.stream(.opened(client: 6, resumed: true, caughtUp: nil)))
    harness.takeResend()
    #expect(harness.mail.waiting.count == 1)
    harness.suspend()
  }

  /// A replay's hold cut short by a drop still drops the marks it had: the drop takes the
  /// held lines first (item 102717).
  @Test func aReplayCutShortByADropStillDropsTheMarks() {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now),
      token: "tok", session: fake.session)
    harness.handle(.message(.mailWaiting(microspace: "ms", conversation: Self.stamp, count: 3, reason: .stopped)))
    harness.handle(.stream(.opened(client: 6, resumed: true, caughtUp: .replay)))
    harness.handle(.stream(.dropped("gone")))
    #expect(harness.mail.waiting.isEmpty)
    harness.suspend()
  }

  @Test func aMarkSaysWhyTheMailWaitsInTheMacsWords() {
    #expect(HarnessRowText.mailTitle(HarnessMailKey(microspace: "ms", conversation: Self.stamp)) == "tabs")
    #expect(HarnessRowText.mailTitle(HarnessMailKey(microspace: "ms", conversation: nil)) == "New agent")
    // Never a stamp: a bare stamp is "Agent"; a package's path stays; the list's display name wins.
    #expect(HarnessRowText.conversationName("2026-11-07-152536+1100") == "Agent")
    #expect(HarnessRowText.conversationName("docs/notes.md.agent") == "docs/notes.md.agent")
    let bare = HarnessMailKey(microspace: "ms", conversation: "2026-11-07-152536+1100")
    #expect(HarnessRowText.mailTitle(bare) == "Agent")
    let list = [
      HarnessConversation(
        location: "ms", id: "docs/notes.md.agent", stamp: "2026-11-07-152536+1100",
        short: "docs/notes.md")
    ]
    #expect(HarnessRowText.mailTitle(bare, among: list) == "docs/notes.md")
    #expect(
      HarnessRowText.mailTitle(
        HarnessMailKey(microspace: "ms", conversation: "docs/notes.md.agent"), among: list)
        == "docs/notes.md")
    #expect(
      HarnessRowText.mailTitle(
        HarnessMailKey(microspace: "other", conversation: "2026-11-07-152536+1100"), among: list)
        == "Agent", "another microspace's agent isn't this one")
    // An older harness's `short`: the bare stamp, or the full directory name.
    let old = [
      HarnessConversation(
        location: "ms", id: "2026-11-07-152536+1100", stamp: "2026-11-07-152536+1100",
        short: "2026-11-07-152536+1100")
    ]
    #expect(HarnessRowText.mailTitle(bare, among: old) == "Agent")
    #expect(
      HarnessRowText.displayName(
        HarnessConversation(location: "ms", id: Self.stamp, stamp: "2026-11-07-152536+1100"))
        == "tabs", "with no short the harness's id stands in, and its slug is the name")
    #expect(
      HarnessRowText.mailDetail(HarnessMailWaiting(count: 2, reason: .heldElsewhere))
        == "2 messages waiting · active in another app")
    #expect(HarnessRowText.mailDetail(HarnessMailWaiting(count: 1, reason: .stopped)) == "1 message waiting · no active agent")
    #expect(HarnessRowText.mailDetail(HarnessMailWaiting(count: 1, reason: .noAgent)) == "1 message waiting · no active agent")
    #expect(HarnessRowText.mailDetail(HarnessMailWaiting(count: 1, reason: .other("busy"))) == "1 message waiting · busy")
  }

  @Test func aSessionStartedForMailShowsAsStartingThenFromItsSummary() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      stream: [
        #"{"type":"session-started","session":"s4","kind":"agent","location":"ms","summary":{"conversation":"\#(Self.stamp)","mail":1}}"#
      ])
    #expect(await eventually { harness.sessions.contains { $0.session == "s4" } })
    let summary = harness.summary("s4")
    #expect(summary?.mail == 1)
    #expect(SessionStatusKind(harnessState: summary?.state, activity: summary?.activity) == .starting)
    #expect(harness.watches.isEmpty, "no watcher until it's opened")
    harness.suspend()
  }

  // MARK: Submitting or queuing

  @Test func atThePromptAMessageGoesAsInput() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    atPrompt(watch)
    #expect(watch.submit("hello"))
    #expect(await eventually { !requests(fake, "input").isEmpty })
    #expect(queuedTexts(fake).isEmpty)
    harness.suspend()
  }

  @Test func whileBusyAMessageIsQueued() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    #expect(watch.transcript.gate == nil)
    #expect(watch.submit("and tabs"))
    #expect(await eventually { queuedTexts(fake) == ["and tabs"] })
    #expect(requests(fake, "input").isEmpty)
    #expect(requests(fake, "queue").first?["session"] as? String == "s1")
    #expect(!watch.submit("   "), "nothing to queue")
    #expect(!watch.submit("$ ls"), "a $ line can't run on the phone")
    harness.suspend()
  }

  @Test func sendingClearsTheFieldAtOnceAndMessagesStackBehindTheTurn() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    atPrompt(watch)
    var draft = ComposerDraft(text: "first")
    let field = draft.field
    #expect(watch.submit(draft.text))
    _ = draft.take()
    #expect(draft.text.isEmpty && draft.field != field, "empty, in a new field, before any reply")
    // MICA's turn is under way: the next two queue behind it.
    draft.text = "second"
    #expect(watch.submit(draft.take()))
    draft.text = "third"
    #expect(watch.submit(draft.take()))
    #expect(await eventually { Set(queuedTexts(fake)) == ["second", "third"] })
    #expect(requests(fake, "input").count == 1)
    #expect(draft.text.isEmpty)
    harness.suspend()
  }

  @Test func textComingBackFollowsWhatWasTypedSince() {
    var draft = ComposerDraft()
    draft.restore("refused")
    #expect(draft.text == "refused")
    draft.text = "typed since"
    draft.restore("recalled")
    #expect(draft.text == "typed since\nrecalled", "nothing typed meanwhile is lost")
    #expect(!draft.isBlank)
    #expect(ComposerDraft(text: " \n").isBlank)
  }

  @Test(arguments: [
    ("", "dictated"),
    ("typed ", "typed dictated"),
    ("typed\n", "typed\ndictated"),
    ("typed", "typed dictated"),
  ])
  func dictatedTextFollowsTheDraftSpaced(draft before: String, after: String) {
    var draft = ComposerDraft(text: before)
    let field = draft.field
    draft.insertDictated("dictated")
    #expect(draft.text == after)
    #expect(draft.field == field, "the same field: nothing focuses it")
    draft.insertDictated("")
    #expect(draft.text == after, "nothing dictated adds nothing")
  }

  @Test func theDictateButtonNamesEachState() {
    #expect(DictateButton.label(.recording, canStart: true) == "Stop Dictation and Insert")
    #expect(DictateButton.label(.waiting, canStart: true) == "Insert Dictation")
    #expect(DictateButton.label(.transcribing, canStart: true) == "Transcribing Dictation")
    #expect(DictateButton.label(.idle, canStart: true) == "Start Dictation")
    #expect(DictateButton.label(.idle, canStart: false) == "Dictation, Start With the Action Button")
  }

  /// Without FXDictate the container is still there (the entitlement), so the button is
  /// drawn greyed and says why (arch backlog 20261112102207).
  @Test func withoutFXDictateTheButtonSaysItIsntInstalled() {
    #expect(DictateButton.availability(.idle, installed: false, isDemo: false) == .notInstalled)
    #expect(DictateButton.availability(.waiting, installed: false, isDemo: false) == .notInstalled)
    #expect(DictateButton.availability(.idle, installed: true, isDemo: false) == .ready)
    #expect(DictateButton.availability(.unavailable, installed: false, isDemo: false) == .notInstalled)
    #expect(DictateButton.availability(.idle, installed: false, isDemo: true) == .hidden)
    #expect(DictateButton.notInstalledLine == "FXDictate isn't installed on this iPhone.")
    #expect(DictateButton.notInstalledLabel == "Dictation, FXDictate Isn't Installed")
  }

  /// No app group container at run time: the mic is still drawn, greyed, and a tap says why,
  /// never hidden (arch backlog 20261122051627: The user lost the mic with no clue).
  @Test func anUnreachableFXDictateIsDrawnGreyedNotHidden() {
    #expect(DictateButton.availability(.unavailable, installed: true, isDemo: false) == .unreachable)
    #expect(DictateButton.availability(.unavailable, installed: true, isDemo: true) == .hidden)
    #expect(DictateButton.unreachableLine.contains("app group"))
    #expect(DictateButton.unreachableLabel == "Dictation, FXDictate Can't Be Reached")
  }

  /// iOS 27 deprecates asking first (`canOpenURL`, item 110955): a start that takes the app
  /// out of the front finds FXDictate there; one that doesn't, missing. Its own states show it
  /// there too. Nothing asks iOS, so the scheme needs no `LSApplicationQueriesSchemes` entry.
  @Test func whetherFXDictateIsInstalledIsFoundByStartingIt() {
    #expect(DictateButton.installed(afterStartLeftFront: true))
    #expect(!DictateButton.installed(afterStartLeftFront: false))
    #expect(DictateButton.startWait == .seconds(3))
    for state in [FXDictateClient.State.recording, .transcribing, .waiting] {
      #expect(DictateButton.showsFXDictateRan(state), "\(state)")
    }
    for state in [FXDictateClient.State.idle, .unavailable] {
      #expect(!DictateButton.showsFXDictateRan(state), "\(state)")
    }
    let schemes = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String]
    #expect(schemes?.contains("fxdictate") != true)
  }

  @Test(arguments: [FXDictateClient.State.recording, .transcribing])
  func aRecordingStoppedInFrontWithAComposerGoesInAtOnce(from old: FXDictateClient.State) {
    #expect(
      DictateButton.takesAtOnce(from: old, to: .waiting, active: true, composerOnScreen: true, stopTapped: false))
  }

  @Test func theOthersStayWaiting() {
    // Already waiting when the app came forward: the foreground refresh made it the baseline.
    #expect(
      !DictateButton.takesAtOnce(from: .waiting, to: .waiting, active: true, composerOnScreen: true, stopTapped: false))
    // No composer on screen (the list, say).
    #expect(
      !DictateButton.takesAtOnce(
        from: .recording, to: .waiting, active: true, composerOnScreen: false, stopTapped: false))
    // The app not active (in the background, or inactive).
    #expect(
      !DictateButton.takesAtOnce(
        from: .recording, to: .waiting, active: false, composerOnScreen: true, stopTapped: false))
    // The user tapped to stop: the client takes it itself.
    #expect(
      !DictateButton.takesAtOnce(
        from: .transcribing, to: .waiting, active: true, composerOnScreen: true, stopTapped: true))
    // Nothing was recording.
    #expect(
      !DictateButton.takesAtOnce(from: .idle, to: .waiting, active: true, composerOnScreen: true, stopTapped: false))
    #expect(
      !DictateButton.takesAtOnce(from: .recording, to: .idle, active: true, composerOnScreen: true, stopTapped: false))
  }

  @Test func aStartUnderWayIsDrawnAsRecording() {
    #expect(DictateButton.shown(.idle, starting: true) == .recording, "no flash of idle on the way back")
    #expect(DictateButton.shown(.idle, starting: false) == .idle)
    #expect(DictateButton.shown(.waiting, starting: true) == .waiting, "only idle is covered")
    #expect(DictateButton.shown(.transcribing, starting: true) == .transcribing)
  }

  @Test func dictationInFrontSendsOnlyIntoAnEmptyUnfocusedComposer() {
    #expect(DictateButton.sendsAtOnce(inFront: true, draftBlank: true, focused: false), "empty and unfocused sends")
    #expect(!DictateButton.sendsAtOnce(inFront: true, draftBlank: true, focused: true), "empty and focused appends")
    #expect(!DictateButton.sendsAtOnce(inFront: true, draftBlank: false, focused: false), "text and unfocused appends")
    #expect(!DictateButton.sendsAtOnce(inFront: true, draftBlank: false, focused: true), "text and focused appends")
    #expect(!DictateButton.sendsAtOnce(inFront: false, draftBlank: true, focused: false), "a carried transcript appends")
  }

  @Test func aMessageThatLostTheRaceIsQueuedNotDropped() async {
    let fake = FakeHarness()
    let harness = await online(fake, answers: Answers(refuseInput: "no prompt is open"))
    let watch = await watching(harness)
    atPrompt(watch)
    #expect(watch.submit("raced"))
    #expect(await eventually { queuedTexts(fake) == ["raced"] })
    #expect(watch.transcript.returnedText == nil, "nothing comes back to the field")
    harness.suspend()
  }

  @Test func aRefusedQueueComesBackToTheField() async {
    let fake = FakeHarness()
    let harness = await online(fake, answers: Answers(refuseQueue: "no session s1"))
    let watch = await watching(harness)
    #expect(watch.submit("lost"))
    #expect(await eventually { watch.transcript.returnedText?.text == "lost" })
    harness.suspend()
  }

  // MARK: The sending chip (175627)

  @Test func aQueuedSendShowsAsAChipAtOnceAndGoesAtTheFirstSummaryAfterTheReply() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    #expect(watch.submit("and tabs"))
    #expect(watch.transcript.queuedSends.map(\.text) == ["and tabs"], "before any reply")
    #expect(await eventually { watch.transcript.queuedSends.first?.replied == true })
    #expect(watch.transcript.queuedSends.count == 1, "stays until a summary")
    updated(
      harness,
      HarnessSessionSummary(
        state: "working",
        queued: [HarnessQueuedLine(id: "q9", source: "watcher", client: 5, text: "and tabs")]))
    #expect(watch.transcript.queuedSends.isEmpty, "the summary's own entry takes its place")
    #expect(watch.queued.map(\.id) == ["q9"])
    harness.suspend()
  }

  @Test func aRefusedQueuedSendLeavesNoChipAndItsTextComesBack() async {
    let fake = FakeHarness()
    let harness = await online(fake, answers: Answers(refuseQueue: "no session s1"))
    let watch = await watching(harness)
    #expect(watch.submit("lost"))
    #expect(await eventually { watch.transcript.returnedText?.text == "lost" })
    #expect(watch.transcript.queuedSends.isEmpty)
    harness.suspend()
  }

  @Test func aLostAttachmentMakesAWaitingSendNotSent() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    let id = watch.transcript.addQueuedSend(text: "unanswered")
    watch.lostAttachment()
    #expect(watch.transcript.queuedSends.first { $0.id == id }?.state == .notSent)
    #expect(HarnessQueueList.label(.notSent).hasPrefix("not sent"))
    #expect(HarnessQueueList.label(.slow) == "sending (slow)")
    harness.suspend()
  }

  @Test func aSummaryBeforeTheReplyStillDropsTheChipAtTheReply() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    #expect(watch.submit("and tabs"))
    // The stream's summary beats the POST's reply (two connections).
    updated(
      harness,
      HarnessSessionSummary(
        state: "working",
        queued: [HarnessQueuedLine(id: "q9", source: "watcher", client: 5, text: "and tabs")]))
    #expect(watch.transcript.queuedSends.count == 1, "no reply yet")
    #expect(await eventually { watch.transcript.queuedSends.isEmpty })
    harness.suspend()
  }

  /// A send left `notSent` by a dropped stream, then a summary with `queue`.
  private func reconnected(
    _ queue: [HarnessQueuedLine], fieldIsEmpty: Bool = true
  ) async -> (HarnessAgentWatch, HarnessConnection) {
    let harness = await online(FakeHarness())
    let watch = await watching(harness)
    watch.composerIsEmpty = fieldIsEmpty
    watch.transcript.addQueuedSend(text: "unanswered")
    watch.lostAttachment()
    updated(harness, HarnessSessionSummary(state: "working", queued: queue))
    return (watch, harness)
  }

  @Test func aReconnectDropsASendTheHarnessHolds() async {
    let (watch, harness) = await reconnected([
      HarnessQueuedLine(id: "q1", source: "watcher", client: 5, text: "unanswered")
    ])
    #expect(watch.transcript.queuedSends.isEmpty)
    #expect(watch.transcript.returnedText == nil)
    harness.suspend()
  }

  @Test func aMailEntryWithTheSameTextIsNotTheSend() async {
    let (watch, harness) = await reconnected([
      HarnessQueuedLine(id: "q1", source: "mail", text: "unanswered")
    ])
    #expect(watch.transcript.returnedText?.text == "unanswered", "put back in the field")
    #expect(watch.transcript.queuedSends.isEmpty)
    harness.suspend()
  }

  @Test func aReconnectWithTypedTextKeepsTheSendNotSent() async {
    let (watch, harness) = await reconnected([], fieldIsEmpty: false)
    #expect(watch.transcript.queuedSends.map(\.state) == [.notSent])
    #expect(watch.transcript.returnedText == nil)
    harness.suspend()
  }

  @Test func aRetryDoesNotMakeASendingChipNotSent() async {
    let harness = await online(FakeHarness())
    let watch = await watching(harness)
    watch.transcript.addQueuedSend(text: "in flight")
    watch.lostAttachment(connectionDropped: false)
    #expect(watch.transcript.queuedSends.map(\.state) == [.sending])
    harness.suspend()
  }

  // MARK: The queue

  private static let queue = [
    HarnessQueuedLine(id: "q3", source: "watcher", client: 5, text: "mine"),
    HarnessQueuedLine(id: "q2", source: "watcher", client: 1, text: "the Mac's"),
    HarnessQueuedLine(id: "q1", source: "mail", text: "check your macromail"),
  ]

  @Test func theQueueShowsInTheOrderItWillGo() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", mail: 1, queued: Self.queue))
    #expect(watch.queued.map(\.id) == ["q3", "q2", "q1"], "the summary's order, not the ids'")
    let me = harness.clientID
    #expect(me == 5)
    #expect(watch.queued.map { HarnessAgentWatch.isAnotherClients($0, me: me) } == [false, true, false])
    #expect(watch.queued.map(\.isWithdrawable) == [true, true, false])
    updated(harness, HarnessSessionSummary(state: "idle"))
    #expect(watch.queued.isEmpty, "each summary replaces the last whole")
    harness.suspend()
  }

  @Test func aWatchOpenedLaterShowsTheQueueAlready() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    // The registry keeps a summary only for a session it holds.
    harness.handle(
      .message(.sessionStarted(session: "s1", kind: "agent", location: "ms", summary: nil)))
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    let watch = await watching(harness)
    #expect(watch.queued.count == 3)
    harness.suspend()
  }

  @Test func takingAnEntryBackRecallsItOnlyOnceTheHarnessConfirms() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    watch.unqueue(Self.queue[1])
    #expect(watch.withdrawing == ["q2"])
    #expect(watch.recalled == nil, "not before `unqueued`")
    #expect(await eventually { watch.recalled?.text == "the Mac's" })
    #expect(watch.withdrawing.isEmpty)
    #expect(watch.queued.map(\.id) == ["q3", "q1"])
    #expect(requests(fake, "unqueue").first?["id"] as? String == "q2")
    harness.suspend()
  }

  // The user, 14 Nov: back on a session's screen, text he'd sent long ago was in the field.
  // The kept watch's old `recalled` read as new to the screen coming back (nil, then it).
  @Test func aRecalledLineGoesIntoAFieldOnceEvenAfterTheScreenComesBack() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    watch.unqueue(Self.queue[0])
    #expect(await eventually { watch.recalled?.text == "mine" })
    #expect(watch.takeRecalled() == "mine")
    #expect(watch.takeRecalled() == nil, "once only")
    harness.unwatch("s1")  // the screen closes; its watch is kept
    #expect(harness.watch("s1") === watch, "the screen comes back to the same watch")
    #expect(watch.recalled?.text == "mine", "which still holds the old value")
    #expect(watch.takeRecalled() == nil, "but it doesn't go into the field again")
    watch.unqueue(Self.queue[1])
    #expect(await eventually { watch.recalled?.text == "the Mac's" })
    #expect(watch.takeRecalled() == "the Mac's", "the next one still comes")
    #expect(watch.takeRecalled() == nil)
    harness.suspend()
  }

  @Test func aReturnedTextGoesIntoAFieldOnceEvenAfterTheScreenComesBack() async {
    let fake = FakeHarness()
    let harness = await online(fake, answers: Answers(refuseQueue: "no session s1"))
    let watch = await watching(harness)
    #expect(watch.submit("lost"))
    #expect(await eventually { watch.transcript.returnedText?.text == "lost" })
    #expect(watch.takeReturned() == "lost")
    #expect(watch.takeReturned() == nil, "once only")
    harness.unwatch("s1")
    #expect(harness.watch("s1") === watch)
    #expect(watch.takeReturned() == nil, "a screen coming back puts nothing back")
    #expect(watch.submit("lost again"))
    #expect(await eventually { watch.transcript.returnedText?.text == "lost again" })
    #expect(watch.takeReturned() == "lost again", "the next one still comes")
    harness.suspend()
  }

  @Test func mailsEntryCantBeTakenBack() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    watch.unqueue(Self.queue[2])
    #expect(watch.withdrawing.isEmpty)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(requests(fake, "unqueue").isEmpty)
    harness.suspend()
  }

  @Test func aRefusedTakeBackSaysWhyAndRecallsNothing() async {
    let fake = FakeHarness()
    let harness = await online(fake, answers: Answers(refuseUnqueue: "no queued line q3"))
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    watch.unqueue(Self.queue[0])
    #expect(await eventually { watch.withdrawing.isEmpty })
    #expect(watch.recalled == nil)
    #expect(watch.transcript.plainText.contains("Couldn't take that back: no queued line q3."))
    harness.suspend()
  }

  @Test func aSessionsEndDropsItsQueueUnsent() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await watching(harness)
    updated(harness, HarnessSessionSummary(state: "working", queued: Self.queue))
    harness.handle(.message(.sessionEnding(session: "s1", reason: .stopped)))
    #expect(watch.queued.isEmpty)
    #expect(!watch.submit("too late"), "nothing queues for an ended session")
    try? await Task.sleep(for: .milliseconds(100))
    #expect(queuedTexts(fake).isEmpty)
    harness.suspend()
  }
}
