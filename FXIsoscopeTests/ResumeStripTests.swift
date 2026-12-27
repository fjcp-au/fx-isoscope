import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import SwiftUI
import Testing

@testable import FXIsoscope

/// The Resuming entry and its view on the phone (fx-agents-arch's `docs/resume-after-relaunch-design.md`,
/// "The Mac and the phone"): its states from scopekit's `ResumeQueue`, as the Mac's strip
/// takes them; the connection's one `resume` session; the window list never showing that
/// session as a row; and a kind the phone doesn't know named in words.
@MainActor
struct ResumeStripTests {
  private func entry(
    _ name: String, _ state: String, why: String = "mid-turn", extra: String = ""
  ) -> String {
    #"{"microspace":"ms/\#(name)","stamp":"2026-11-19-143000+1100","name":"\#(name)","address":"ms/\#(name)","why":"\#(why)","state":"\#(state)"\#(extra)}"#
  }

  private func snapshot(_ entries: [String]) -> String {
    snapshot("running", entries)
  }

  private func snapshot(_ state: String, extra: String = "", _ entries: [String]) -> String {
    #"{"type":"resume-queue","state":"\#(state)"\#(extra),"entries":[\#(entries.joined(separator: ","))]}"#
  }

  final class Sent { var payloads: [String] = [] }

  /// A queue connected to a recorder of what it sends.
  private func connected(_ payload: String? = nil, goAll: Bool = false) -> (ResumeQueue, Sent) {
    let queue = ResumeQueue()
    let sent = Sent()
    queue.connect(goAll: goAll) { sent.payloads.append($0) }
    if let payload { queue.receive(payload: payload) }
    return (queue, sent)
  }

  // MARK: The strip's states

  @Test func noStripBeforeASnapshotNorWhenTheQueueIsEmptyOrDone() {
    let (queue, _) = connected()
    #expect(ResumeStripContent(queue) == nil, "nothing heard yet: no strip")
    queue.receive(payload: snapshot([]))
    #expect(ResumeStripContent(queue) == nil, "an empty queue: no strip")
    queue.receive(payload: snapshot([entry("a", "queued")]))
    #expect(ResumeStripContent(queue) != nil)
    queue.receive(payload: snapshot([]))
    #expect(ResumeStripContent(queue) == nil, "the queue is done: the strip goes")
  }

  @Test func aRowNeverShowsAStamp() {
    let stamp = "2026-11-19-143000+1100"
    #expect(ResumeStripContent.name(of: ResumeEntry(microspace: "ms", stamp: stamp)) == "Agent")
    #expect(
      ResumeStripContent.name(of: ResumeEntry(microspace: "ms", stamp: stamp, address: "ms/x"))
        == "ms/x")
    #expect(
      ResumeStripContent.name(
        of: ResumeEntry(microspace: "ms", stamp: stamp, name: "docs/notes.md", address: "ms/x"))
        == "docs/notes.md")
  }

  @Test func theRowsKeepTheHarnessOrderAndScopekitsWords() throws {
    let (queue, _) = connected(
      snapshot([
        entry("alpha", "starting"), entry("beta", "starting"),
        entry("gamma", "held", extra: #","reason":"cap""#),
      ]))
    let content = try #require(ResumeStripContent(queue))
    #expect(content.headline == queue.stripText)
    #expect(content.headline.hasPrefix("Resuming"), "the headline: \(content.headline)")
    #expect(content.note == nil, "running: no note")
    #expect(content.rows.map(\.name) == ["alpha", "beta", "gamma"])
    for (row, source) in zip(content.rows, queue.entries) {
      #expect(row.words == queue.words(for: source))
    }
    #expect(content.buttons.contains(.skipAll))
    #expect(!content.buttons.contains(.resumeNow), "running: Resume now is off")
    // A held row says why, and can be started by hand or skipped; a starting one can't.
    let held = try #require(content.rows.last)
    #expect(held.words.lowercased().contains("held"), "the words: \(held.words)")
    #expect(held.canStartNow && held.canSkip)
    #expect(content.rows.first.map { !$0.canSkip && !$0.canStartNow } == true)
  }

  /// The navigation states design: the row is scopekit's Resuming table, its words spoken;
  /// no badge and no motion.
  @Test func theRowSaysItsStateFromTheTable() throws {
    let (queue, _) = connected(
      snapshot([
        entry("a", "queued"), entry("b", "starting"),
        entry("c", "held", extra: #","reason":"cap""#),
        entry("d", "skipped"), entry("e", "failed"),
      ]))
    var content = try #require(ResumeStripContent(queue))
    #expect(content.state.name == "Failed", "a failed entry wins")
    #expect(ResumingRow.label(content.state) == "Resumer, 1 failed")
    #expect(content.state.look == NavLook(tone: .needsYou, filled: true))

    queue.receive(payload: snapshot([entry("a", "starting"), entry("b", "queued")]))
    content = try #require(ResumeStripContent(queue))
    #expect(content.state.name == "Resuming")
    #expect(content.state.look == NavLook(tone: .working, filled: true), "green while it wakes them")

    queue.receive(payload: snapshot([entry("a", "queued"), entry("b", "queued")]))
    content = try #require(ResumeStripContent(queue))
    #expect(ResumingRow.label(content.state) == "Resumer, 2 queued")
    #expect(content.state.look == NavLook(tone: .idle, filled: true))
  }

  // MARK: Shells that come back (item 085833)

  /// An entry with shells marked to come back names them, whatever its state: scopekit's
  /// words do for a queued or starting one; the phone adds them for the rest, once.
  @Test func anEntryNamesItsShellsWhateverItsState() throws {
    let shells = #","shells":["build","tests"]"#
    let (queue, _) = connected(
      snapshot([
        entry("queued", "queued", why: "shells", extra: shells),
        entry("held", "held", why: "shells", extra: #","reason":"cap""# + shells),
        entry("skipped", "skipped", why: "shells", extra: shells),
        entry("failed", "failed", why: "shells", extra: shells),
        entry("plain", "held", extra: #","reason":"cap""#),
      ]))
    let rows = try #require(ResumeStripContent(queue)).rows
    let words = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.words) })
    let queued = try #require(words["queued"])
    #expect(queued.hasSuffix(", with its shells: build, tests"), "queued: \(queued)")
    #expect(queued.components(separatedBy: "build").count == 2, "named once: \(queued)")
    let held = try #require(words["held"])
    #expect(held.hasPrefix("Held: ") && held.hasSuffix(". Its shells: build, tests."), "held: \(held)")
    #expect(words["skipped"] == "Skipped: not resumed, with its shells: build, tests")
    #expect(words["failed"] == "Couldn't start, with its shells: build, tests")
    let plain = try #require(words["plain"])
    #expect(!plain.contains("shells"), "no shells, no words for them: \(plain)")
    let plainEntry = try #require(queue.entries.last)
    #expect(plain == queue.words(for: plainEntry))
  }

  /// The resumer's rule, at the top of the Resuming view: what it queues (the shells too),
  /// what it never resumes, what it holds, and that a quit is not a stop. A word-for-word
  /// copy of the Mac's.
  @Test func theRuleSaysWhenAgentsResume() {
    let lines = ResumeStripContent.ruleLines
    #expect(lines.first == "At each start, the harness queues:")
    #expect(lines.contains("• each agent with shells marked to come back, which run again"))
    #expect(lines.contains("It never resumes:"))
    #expect(lines.contains("• an idle agent: mail starts it when mail comes"))
    #expect(lines.contains { $0.hasPrefix("It holds for you: a cut older than 24 hours") })
    #expect(lines.last?.hasPrefix("A quit is not a stop") == true)
    #expect(ResumeStripContent.rule == lines.joined(separator: "\n"))
    #expect(ResumingRule.title == "When agents resume")
  }

  @Test func theIconIsTheArrowFilledWhenOn() {
    #expect(NavIconView.symbolName(ResumingRow.symbol, look: .standard(for: .working))
      == "arrow.clockwise.circle.fill")
  }

  @Test func theEntryOpensTheWindowsResumingView() {
    let id = UUID()
    let route = DetailRoute.resuming(HarnessResumeRef(pairingID: id))
    var path = NavigationPath()
    route.append(to: &path)
    #expect(path.count == 1)
    #expect(route != .audit(HarnessAuditRef(pairingID: id)))
  }

  @Test func aPausedQueueSaysSoAndOffersResumeNow() throws {
    let (queue, _) = connected(snapshot("paused", [entry("alpha", "starting"), entry("beta", "queued")]))
    let content = try #require(ResumeStripContent(queue))
    #expect(content.note == queue.note)
    #expect(content.note != nil, "a pause is said")
    #expect(content.buttons == [.resumeNow, .skipAll])
    #expect(content.buttons.map(\.title) == ["Resume now", "Skip all"])
  }

  /// Item 040060: the harness offers go-all, so a paused queue offers Start all beside Resume now
  /// and Skip all; it sends `resume-go` with `all`. Without the feature, no button.
  @Test func aPausedQueueOffersStartAllWhenTheHarnessCan() throws {
    let paused = snapshot("paused", [entry("alpha", "starting"), entry("beta", "queued")])
    let (queue, sent) = connected(paused, goAll: true)
    let content = try #require(ResumeStripContent(queue))
    #expect(content.buttons == [.resumeNow, .startAll, .skipAll])
    #expect(content.buttons.map(\.title) == ["Resume now", "Start all", "Skip all"])
    #expect(ResumeStripContent.Action.startAll.identifier == "resume-start-all")
    queue.startAll()
    #expect(sent.payloads == [#"{"all":true,"type":"resume-go"}"#])
    let (older, _) = connected(paused)
    let olderContent = try #require(ResumeStripContent(older))
    #expect(!olderContent.buttons.contains(.startAll), "an older harness: no Start all")
  }

  /// Item 033655: at 0 slots the harness holds the whole queue with the reason `pacer`
  /// (mitp's `HoldReason::Pacer`, scopekit 15.0.0's `ResumeHoldReason.pacer`); the strip says
  /// why, and the entries stay queued.
  @Test func aQueueThePacerHoldsSaysWhy() throws {
    let (queue, _) = connected(
      snapshot("held", extra: #","reason":"pacer""#, [entry("alpha", "queued"), entry("beta", "queued")]))
    let content = try #require(ResumeStripContent(queue))
    #expect(content.note == "Held until the pacer frees a slot. Start this one starts an agent now.")
    #expect(content.rows.map(\.state) == [.queued, .queued], "the pacer holds the queue, not each entry")
  }

  @Test func nothingIsOnWhenTheSessionIsNotConnected() throws {
    let queue = ResumeQueue()
    queue.receive(payload: snapshot([entry("alpha", "queued")]))
    let content = try #require(ResumeStripContent(queue))
    #expect(content.buttons.isEmpty)
    #expect(content.rows.allSatisfy { !$0.canSkip && !$0.canStartNow })
  }

  @Test func theButtonsSendTheirRequests() throws {
    let (queue, sent) = connected(
      snapshot([entry("alpha", "queued"), entry("beta", "held", extra: #","reason":"cap""#)]))
    let alpha = try #require(queue.entries.first)
    let beta = try #require(queue.entries.last)
    queue.pause()
    queue.skip(alpha)
    queue.start(beta)
    queue.skipAll()
    #expect(
      sent.payloads == [
        #"{"type":"resume-pause"}"#,
        #"{"microspace":"ms/alpha","stamp":"2026-11-19-143000+1100","type":"resume-skip"}"#,
        #"{"microspace":"ms/beta","stamp":"2026-11-19-143000+1100","type":"resume-go"}"#,
        #"{"all":true,"type":"resume-skip"}"#,
      ])
  }

  /// A limited entry (isos-5): held for a window (`rejected`, with its reset) or for credit,
  /// it says why and when, offers Try now (not Start this one), and turns the strip's
  /// Resume now on while it is held; Try now sends a `resume-go` naming it.
  @Test func aLimitedEntrySaysWhyAndOffersTryNow() throws {
    let (queue, sent) = connected(
      snapshot([
        entry("win", "held", why: "limited", extra: #","reason":"rejected","resets_at":1795000000"#),
        entry("credit", "held", why: "limited", extra: #","reason":"credit""#),
        entry("capped", "held", extra: #","reason":"cap""#),
      ]))
    let content = try #require(ResumeStripContent(queue))
    let (win, credit, capped) = (content.rows[0], content.rows[1], content.rows[2])
    #expect(win.startTitle == "Try now" && win.canStartNow && win.canSkip)
    #expect(credit.startTitle == "Try now" && credit.canStartNow)
    #expect(capped.startTitle == "Start this one", "not limited: the usual title")
    #expect(win.words.contains("usage limit resets, at "), "the words: \(win.words)")
    #expect(win.words.contains("Try now"), "the words: \(win.words)")
    #expect(credit.words.contains("out of credit"), "the words: \(credit.words)")
    #expect(content.buttons.contains(.resumeNow), "a limited entry held: Resume now is on")
    queue.start(try #require(queue.entries.first))
    #expect(sent.payloads == [#"{"microspace":"ms/win","stamp":"2026-11-19-143000+1100","type":"resume-go"}"#])
  }

  /// A limited entry names the account its limit was hit on (item 121617, isos-1).
  @Test func aLimitedEntryNamesItsAccount() throws {
    let (queue, _) = connected(
      snapshot([
        entry(
          "win", "held", why: "limited",
          extra: #","reason":"rejected","resets_at":1795000000,"account":"anthropic2""#)
      ]))
    let row = try #require(ResumeStripContent(queue)?.rows.first)
    #expect(row.words.contains("usage limit (anthropic2) resets, at "), "the words: \(row.words)")
  }

  // MARK: The window list

  @Test func theResumeSessionIsNeverASessionRow() {
    let sessions = [
      HarnessSessionInfo(session: "s2", kind: "resume", location: ".", watchers: 1),
      HarnessSessionInfo(session: "s3", kind: "agent", location: "scopes/a", watchers: 1),
    ]
    let listing = HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: [],
      folders: [HarnessMicrospace(location: "scopes/a", name: "a")], anonymous: false,
      view: .allFiles)
    let listed = listing.groups.flatMap(\.sessions).map(\.session)
    #expect(listed == ["s3"])
    #expect(!listing.groups.contains { $0.location == "." }, "no group for the queue's location")
  }

  @Test func aKindThePhoneDoesntOpenIsNamedInWords() {
    #expect(HarnessScreen.otherTitle(kind: "resume") == "Resume queue")
    #expect(HarnessScreen.otherTitle(kind: "some-new_kind") == "Some new kind")
    #expect(HarnessScreen.otherTitle(kind: "") == "Unknown")
    #expect(!HarnessScreen.otherTitle(kind: "robot").contains("s9"))
  }

  // MARK: The connection's session

  private static let helloWithResume =
    #"{"type":"hello","protocol":1,"version":"1.120.0","kinds":["agent","mover","terminal","resume"],"root":"/Users/me/fx-agents","client":1}"#

  private func connection(_ fake: FakeHarness) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      switch type {
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s8","kind":"resume","location":"."}"#])
      case "input":
        return .init(status: 204)
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    return HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now), token: "tok",
      session: fake.session)
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map { $0.object }
  }

  @Test func theConnectionJoinsTheResumeSessionAndFeedsTheStripFromIt() async throws {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(1, resumed: false), Self.helloWithResume], stayOpen: true)
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually { harness.resumeWatch?.isAttached == true })
    #expect(harness.servesResume)
    let start = try #require(requests(fake, "start").first)
    #expect(start["kind"] as? String == "resume")
    #expect(start["location"] as? String == ".")
    let line = #"{"type":"event","session":"s8","payload":\#(snapshot([entry("alpha", "queued")]))}"#
    harness.handle(.message(try #require(HarnessMessage(line: line))))
    let content = try #require(ResumeStripContent(harness.resumeQueue))
    #expect(content.rows.map(\.name) == ["alpha"])
    // Pause goes to the session as an `input`.
    harness.resumeQueue.pause()
    #expect(await eventually { !requests(fake, "input").isEmpty })
    let input = try #require(requests(fake, "input").first)
    #expect(input["session"] as? String == "s8")
    let payload = try #require(input["payload"] as? [String: Any])
    #expect(payload["type"] as? String == "resume-pause")
    #expect(requests(fake, "start").count == 1, "one start per connection")
    harness.suspend()
  }

  @Test func aHarnessWithoutTheKindIsNeverAskedForTheQueue() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually { !requests(fake, "list").isEmpty })
    #expect(!harness.servesResume)
    try? await Task.sleep(for: .milliseconds(200))
    #expect(requests(fake, "start").isEmpty)
    #expect(harness.resumeWatch == nil)
    harness.suspend()
  }
}
