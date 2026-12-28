import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The audit trail (arch's `docs/plans/2026-11-22-audit-log-design.md`, step F, and UX wave
/// 3's `docs/audit-trail-design.md`): a row's words (notifications, resume queues, the bell),
/// the badge, the seen mark and a visit's bold, a "couldn't answer" note's report, an entry's
/// fields, the filter's choices, the banner, the session against fx-microprotocol's
/// `audit-session.jsonl` fixture, the anchor's file, and the connection's one `audit` session.
@MainActor
struct AuditTests {
  static let conversation = "2026-11-22-125428+0800"

  static func entry(
    _ seq: Int, _ kind: String, conversation: String? = AuditTests.conversation,
    at: String? = nil, fields: [String: AuditValue] = [:]
  ) -> AuditEntry {
    AuditEntry(
      seq: seq, at: at ?? "2026-11-22 21:0\(seq % 10):00+08:00", kind: kind, agent: "arch/designer-3",
      conversation: conversation, microspace: "/fx-agents/_common/fx-agents-arch", host: "air",
      prev: "p\(seq)", hash: "h\(seq)", fields: fields)
  }

  static func call(
    _ seq: Int, tool: String, id: String, args: [String: AuditValue] = [:],
    conversation: String? = AuditTests.conversation, at: String? = nil, durationMs: Int? = nil
  ) -> AuditEntry {
    var fields: [String: AuditValue] = [
      "tool": .string(tool), "call_id": .string(id), "args": .object(args),
      "outcome": .string("ok"), "sandboxed": .bool(false),
    ]
    if let durationMs { fields["duration_ms"] = .int(durationMs) }
    return entry(seq, "tool-call", conversation: conversation, at: at, fields: fields)
  }

  static func scriptRun(_ seq: Int, script: String, id: String, conversation: String? = AuditTests.conversation)
    -> AuditEntry
  {
    entry(
      seq, "script-run", conversation: conversation,
      fields: ["script": .string(script), "call_id": .string(id), "exit_code": .int(0)])
  }

  static func approval(
    _ seq: Int, subject: String, conversation: String? = AuditTests.conversation, at: String? = nil
  ) -> AuditEntry {
    entry(
      seq, "approval", conversation: conversation, at: at,
      fields: ["subject": .string(subject), "answer": .string("approved")])
  }

  static func notification(
    _ seq: Int, _ event: String, ask: String? = "1", fields: [String: AuditValue] = [:]
  ) -> AuditEntry {
    var all = fields
    all["event"] = .string(event)
    if let ask { all["ask"] = .string(ask) }
    return entry(seq, "notification", fields: all)
  }

  // MARK: A row's words (the folding itself is scki's `AuditTrailRows`, tested there)

  @Test func aNotificationRowSaysWhatWasAskedWhereItWentAndHowItEnded() throws {
    let call = Self.call(4, tool: "run-shell-unsandboxed", id: "toolu_9", args: ["command": .string("git push")])
    let asked = Self.notification(
      2, "asked",
      fields: [
        "ask_kind": .string("approval"), "subject": .string("run-shell-unsandboxed"),
        "text": .string("git push"), "call_id": .string("toolu_9"), "pushed": .int(1),
      ])
    let shown = Self.notification(3, "shown", fields: ["client": .string("phone")])
    let rows = AuditTrailRows.rows([asked, shown, call])
    let row = try #require(rows.first { $0.notification != nil })
    #expect(AuditPresentation.title(row) == "Approval: run-shell-unsandboxed")
    #expect(AuditPresentation.detail(row) == "git push")
    #expect(AuditPresentation.symbol(row).name == "bell.fill")
    #expect(!AuditPresentation.symbol(row).isFailure)
    #expect(row.notification?.deliveries == ["Pushed to 1 phone", "Shown on the iPhone"])
    #expect(row.notification?.outcome.text == "Waiting")
    // The call it was for carries the small bell.
    let callRow = try #require(rows.first { $0.id == 4 })
    #expect(callRow.notifiedBy == row.id)
    #expect(AuditPresentation.title(callRow) == "run-shell-unsandboxed")
  }

  /// A call that ran unsandboxed wears the mark the unsandboxed shell row shows after its name
  /// (091434; item 101631): the yellow filled triangle, not the orange of an open ask.
  @Test func theUnsandboxedMarkIsTheUnsandboxedShellsTriangle() throws {
    let shell = HarnessShellRow(shell: HarnessShell(name: "!", sandboxed: false))
    let mark = try #require(shell.dangerMark, "the unsandboxed shell has its triangle")
    #expect(AuditPresentation.unsandboxedMark.symbol == mark.symbol)
    #expect(AuditPresentation.unsandboxedMark.symbol == "exclamationmark.triangle.fill")
    #expect(AuditPresentation.unsandboxedMark.tone == .caution)
    #expect(AuditPresentation.unsandboxedMark.tone != .attention, "orange means an open ask")
  }

  @Test func aFailedPushNobodyAnsweredIsRed() throws {
    let asked = Self.notification(2, "asked", fields: ["ask_kind": .string("question")])
    let failed = Self.notification(3, "push-failed", fields: ["why": .string("BadDeviceToken"), "gone": .bool(true)])
    let row = try #require(AuditTrailRows.rows([asked, failed]).first)
    #expect(AuditPresentation.symbol(row).isFailure)
    #expect(row.notification?.deliveries == ["Push failed: BadDeviceToken (device gone)"])
  }

  @Test func aNoteOfItsOwnIsARowWithItsTitle() throws {
    let note = Self.notification(
      5, "shown", ask: nil,
      fields: ["title": .string("Couldn't approve"), "body": .string("The Mac didn't answer"), "client": .string("phone")])
    let row = try #require(AuditTrailRows.rows([note]).first)
    #expect(AuditPresentation.title(row) == "Couldn't approve")
    #expect(AuditPresentation.detail(row) == "The Mac didn't answer")
    #expect(row.notification?.outcome.text == "")
  }

  @Test func aResumeQueueSaysWhatItResumedAndListsWhatItDidnt() throws {
    let queue = Self.entry(
      6, "harness",
      fields: [
        "event": .string("resume-queue"), "resumed": .array([.string("isos/engineer")]),
        "held": .array([.object(["agent": .string("macs/engineer"), "reason": .string("busy"), "detail": .string("a build")])]),
        "skipped": .int(2), "failed": .array([]),
      ])
    let row = try #require(AuditTrailRows.rows([queue]).first)
    #expect(AuditPresentation.title(row) == "Resumed 1 agent after a relaunch")
    #expect(AuditPresentation.detail(row) == nil)
    #expect(AuditPresentation.symbol(row).name == "arrow.clockwise.circle")
    #expect(AuditPresentation.symbol(row).isFailure)
    let resume = try #require(row.resumeQueue)
    #expect(AuditPresentation.resumeProblems(resume) == ["Held macs/engineer: busy, a build", "Skipped 2 agents"])
  }

  // MARK: The row in the window's list

  /// Navigation states: the row says its state's words; the unseen count is words, no badge.
  @Test func theRowSaysItsStateAndTheUnseenCount() {
    func label(_ alarms: [AuditAlarm], unseen: Int) -> String {
      AuditRow.label(AuditRow.state(kept: true, alarms: alarms, chain: AuditChain(), unseen: unseen))
    }
    #expect(label([], unseen: 0) == "Auditor, Intact")
    #expect(label([], unseen: 3) == "Auditor, Intact, 3 unseen")
    #expect(label([.hashChanged(seq: 8)], unseen: 1) == "Auditor, Altered at 8")
  }

  /// Navigation states: `lock.shield`, blue and filled when kept, red and filled when altered
  /// (the anchor's alarm, or the Mac's own check with no alarm yet), a blue outline when not kept.
  @Test func theShieldIsFilledBlueRedWhenAlteredAndAnOutlineWhenNotKept() {
    let intact = AuditRow.state(kept: true, alarms: [], chain: AuditChain(), unseen: 0)
    #expect(intact.look == NavLook(tone: .idle, filled: true))
    #expect(NavIconView.symbolName(AuditRow.symbol, look: intact.look) == "lock.shield.fill")
    let alarmed = AuditRow.state(
      kept: true, alarms: [.entryMissing(seq: 3)], chain: AuditChain(), unseen: 0)
    #expect(alarmed.look == NavLook(tone: .needsYou, filled: true))
    let broken = AuditChain(ok: false, breaks: [.init(seq: 5, kind: "mismatch")])
    let checked = AuditRow.state(kept: true, alarms: [], chain: broken, unseen: 0)
    #expect(checked.name == "Altered")
    #expect(checked.words == "Altered at 5")
    #expect(checked.look == NavLook(tone: .needsYou, filled: true))
    let notKept = AuditRow.state(kept: false, alarms: [], chain: broken, unseen: 0)
    #expect(notKept.name == "Not kept")
    #expect(notKept.look == NavLook(tone: .ended, filled: false))
  }

  // MARK: Seen

  static func chain(head: Int, seen: Int, unseen: Int) -> String {
    #"{"ok":true,"head":{"seq":\#(head),"hash":"h\#(head)","at":"2026-11-22 21:00:00+08:00"},"breaks":[],"seen":\#(seen),"unseen":\#(unseen)}"#
  }

  static func pageEntry(_ seq: Int) -> String {
    #"{"v":1,"seq":\#(seq),"at":"2026-11-22 21:0\#(seq):00+08:00","kind":"script-run","agent":"arch/designer-3","prev":"p","hash":"h\#(seq)","script":"tidy"}"#
  }

  @Test func openingTheTrailMarksTheNewestSeenAndKeepsThatVisitsBold() throws {
    let session = AuditSession()
    let sent = Locked<[String]>([])
    session.connect { payload in sent.withLock { $0.append(payload) } }
    session.receive(payload: #"{"type":"audit","chain":\#(Self.chain(head: 5, seen: 3, unseen: 2))}"#)
    #expect(session.seen == 3)
    #expect(session.unseen == 2)
    var visit = AuditVisit()
    visit.open(session)
    session.show(AuditFilter())
    // Nothing is marked before the first page arrives.
    #expect(!visit.shown(session))
    sent.withLock { $0.removeAll() }
    let entries = [5, 4, 3, 2].map(Self.pageEntry).joined(separator: ",")
    session.receive(payload: #"{"type":"audit-page","entries":[\#(entries)],"chain":\#(Self.chain(head: 5, seen: 3, unseen: 2))}"#)
    #expect(visit.shown(session))
    let marks = sent.current.compactMap { Self.object($0) }.filter { $0["type"] as? String == "audit-seen" }
    #expect(marks.count == 1)
    #expect(marks.first?["seq"] as? Int == 5)
    #expect(visit.isNew(5))
    #expect(visit.isNew(4))
    #expect(!visit.isNew(3))
    // The harness moves the mark: this visit keeps its bold.
    session.receive(payload: #"{"type":"audit-seen","chain":\#(Self.chain(head: 5, seen: 5, unseen: 0))}"#)
    #expect(session.unseen == 0)
    #expect(visit.isNew(4))
  }

  @Test func aNarrowFilterMarksNothingSeen() {
    let session = AuditSession()
    let sent = Locked<[String]>([])
    session.connect { payload in sent.withLock { $0.append(payload) } }
    session.receive(payload: #"{"type":"audit","chain":\#(Self.chain(head: 5, seen: 3, unseen: 2))}"#)
    var visit = AuditVisit()
    visit.open(session)
    session.show(AuditPreset.mail)
    let entries = [5, 4].map(Self.pageEntry).joined(separator: ",")
    session.receive(payload: #"{"type":"audit-page","entries":[\#(entries)],"chain":\#(Self.chain(head: 5, seen: 3, unseen: 2))}"#)
    #expect(!visit.shown(session), "Mail hides what the badge counts")
    #expect(!sent.current.contains { $0.contains("audit-seen") })
    #expect(visit.isNew(5), "still bold: the visit's mark is kept")
    #expect(AuditVisit.coversUnseen(AuditFilter()))
    #expect(AuditVisit.coversUnseen(AuditFilter(notable: true)))
    #expect(AuditVisit.coversUnseen(AuditPreset.defaultPreset.filter), "Actions hides only routine entries")
    #expect(!AuditVisit.coversUnseen(AuditPreset.notifications.filter))
    #expect(!AuditVisit.coversUnseen(AuditFilter(text: "push", notable: true)))
  }

  /// Nothing is marked or bold before the chain is known (scopekit 24.0.0: every harness has
  /// the mark, so only the chain's arrival opens the visit).
  @Test func nothingIsMarkedBeforeTheChainIsKnown() {
    let session = AuditSession()
    let sent = Locked<[String]>([])
    session.connect { payload in sent.withLock { $0.append(payload) } }
    var visit = AuditVisit()
    visit.open(session)
    #expect(!visit.shown(session))
    #expect(!visit.isNew(2))
    #expect(!sent.current.contains { $0.contains("audit-seen") })
    session.receive(payload: #"{"type":"audit","chain":\#(Self.chain(head: 2, seen: 1, unseen: 1))}"#)
    visit.open(session)
    #expect(visit.isNew(2), "the visit opens once the chain is known")
  }

  // MARK: Reporting a note

  @Test func aCouldntAnswerNoteIsReportedAsNotAnswered() throws {
    let payload = PushPayload(
      userInfo: [
        "fx": [
          "harness": ["root": "/Users/me/fx-agents", "host": "mac-1"], "session": "s4",
          "ask": "12", "kind": "agent",
        ]
      ])
    let zone = TimeZone(identifier: "Australia/Sydney")!
    let report = AppState.notAnsweredReport(
      try #require(payload), title: "Couldn't approve", body: "The Mac didn't answer",
      shownAt: Date(timeIntervalSince1970: 1_795_000_000), timeZone: zone)
    #expect(report.target == .session("s4"))
    #expect(report.what == .notAnswered)
    #expect(report.ask == "12")
    #expect(report.title == "Couldn't approve")
    #expect(report.body == "The Mac didn't answer")
    #expect(report.shownAt == "2026-11-18 22:06:40+11:00")
  }

  // MARK: Fields

  @Test func theFieldsShowArgumentsOneEachAndARedactedValueByItsLength() {
    let entry = Self.entry(
      7, "tool-call",
      fields: [
        "tool": .string("write-file"),
        "args": .object([
          "path": .string("notes.md"), "content": .object(["redacted": .bool(true), "len": .int(2048)]),
        ]),
        "outcome": .string("ok"),
      ])
    let fields = AuditPresentation.fields(entry)
    #expect(Array(fields.map(\.key).prefix(7)) == ["kind", "seq", "at", "agent", "conversation", "microspace", "host"])
    #expect(Array(fields.map(\.key).suffix(2)) == ["prev", "hash"])
    let content = fields.first { $0.key == "args.content" }
    #expect(content?.value == "redacted, 2048 bytes")
    #expect(content?.isRedacted == true)
    #expect(content?.label == "args › content")
    #expect(fields.first { $0.key == "args.path" }?.value == "notes.md")
    #expect(fields.first { $0.key == "outcome" }?.value == "ok")
    #expect(AuditPresentation.detail(Self.call(1, tool: "run-shell", id: "a", args: ["command": .string("git status")])) == "git status")
  }

  // MARK: The filter

  @Test func theChoicesAreTheKnownOnesWhatIsHeldAndWhatIsChosen() {
    let held = [Self.call(1, tool: "run-shell", id: "a")]
    let filter = AuditFilter(agents: ["isos/engineer"], categories: ["deploy"])
    let options = AuditPresentation.options(entries: held, filter: filter)
    #expect(options.agents == ["arch/designer-3", "isos/engineer"])
    #expect(options.kinds == AuditKind.known)
    #expect(options.categories == AuditPresentation.knownCategories + ["deploy"])
    #expect(options.outcomes == AuditPresentation.knownOutcomes)
    #expect(AuditPresentation.activeCount(filter) == 2)
    #expect(AuditPresentation.activeCount(AuditFilter(sandboxed: false, text: "  ")) == 1)
  }

  @Test func aMomentIsWrittenAsTheWireTakesIt() {
    let date = Date(timeIntervalSince1970: 1_795_000_000)
    let zone = TimeZone(identifier: "Asia/Singapore")!
    #expect(AuditPresentation.wireTime(date, timeZone: zone) == "2026-11-18 19:06:40+08:00")
  }

  // MARK: The banner

  @Test func theBannerNamesTheAlteredEntries() {
    #expect(AuditPresentation.banner(alarms: [], chain: AuditChain()) == nil)
    let banner = AuditPresentation.banner(
      alarms: [.hashChanged(seq: 8), .entryMissing(seq: 3)], chain: AuditChain())
    #expect(banner?.seqs == [3, 8])
    #expect(banner?.title == "Audit log altered: entries 3, 8")
    #expect(banner?.lines.count == 2)
    // The Mac's own check, with no alarm held yet.
    let broken = AuditChain(ok: false, breaks: [.init(seq: 5, kind: "mismatch"), .init(seq: 9, kind: "torn")])
    #expect(AuditPresentation.banner(alarms: [], chain: broken)?.title == "Audit log altered: entry 5")
    let unexplained = AuditPresentation.banner(alarms: [], chain: AuditChain(ok: false))
    #expect(unexplained?.lines == ["The Mac's own check says the chain is broken."])
    // A torn last line alone is no alteration.
    #expect(AuditPresentation.banner(alarms: [], chain: AuditChain(breaks: [.init(seq: 9, kind: "torn")])) == nil)
  }

  @Test func theFirstKeptDayIsAHint() {
    #expect(AuditPresentation.firstKeptHint(AuditChain(firstKept: .init(seq: 40, prev: "x", day: "2026-08-01"))) == "History starts after 2026-08-01.")
    #expect(AuditPresentation.firstKeptHint(AuditChain(firstKept: .init(seq: 1, prev: ""))) == nil)
  }

  // MARK: The session, against the fixture

  struct Frame {
    let up: Bool
    let wire: [String: Any]
    var payload: String {
      String(decoding: try! JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys]), as: UTF8.self)
    }
  }

  /// fx-microprotocol's `audit-session.jsonl`, as the pinned fx-scopekit release carries it
  /// (its copy in `Tests/MacroHarnessTests/Fixtures/`, in the checkout `xcode-test` builds
  /// into `build/`); failing that (a build elsewhere, as Xcode's own), fx-microprotocol's
  /// working tree beside this repo's checkout.
  static func fixture() throws -> [Frame] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let pinned = root.appendingPathComponent(
      "build/DerivedData/SourcePackages/checkouts/fx-scopekit/Tests/MacroHarnessTests/Fixtures/audit-session.jsonl")
    let tree = root.appendingPathComponent(
      "../../_common/fx-microprotocol/docs/fixtures/audit-session.jsonl"
    ).standardizedFileURL
    // GitHub's test job has neither: the build job stages the fixture beside the build's products (125700)
    let staged = root.appendingPathComponent("build/Fixtures/audit-session.jsonl")
    let url = [pinned, staged, tree].first { FileManager.default.fileExists(atPath: $0.path) } ?? tree
    let text = try String(contentsOf: url, encoding: .utf8)
    return try text.split(separator: "\n").map { line in
      let object = try #require(
        try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      return Frame(
        up: object["dir"] as? String == "up", wire: try #require(object["wire"] as? [String: Any]))
    }
  }

  static func object(_ payload: String?) -> NSDictionary? {
    guard let payload else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? NSDictionary
  }

  /// 2026-11-22 13:10 UTC: the fixture's day.
  static let now = Date(timeIntervalSince1970: 1_795_353_000)

  @Test func theSessionPlaysTheFixture() throws {
    let frames = try Self.fixture()
    // The frames this plays; later releases append more (6.35.0's reports, marks and
    // notable follows, played by scki's own tests).
    try #require(frames.count >= 13)
    let sent = Locked<[String]>([])
    let session = AuditSession(pageSize: 2, now: { Self.now })
    session.connect { payload in sent.withLock { $0.append(payload) } }

    // The snapshot: an empty anchor asks to verify nothing.
    session.receive(payload: frames[0].payload)
    #expect(session.hasSnapshot)
    #expect(session.chain?.head?.seq == 7)
    #expect(sent.current.isEmpty)

    // The newest page of tool calls: a follow, then the fixture's query.
    session.show(AuditFilter(kinds: ["tool-call"]))
    #expect(sent.current.count == 2)
    #expect(Self.object(sent.current.first)?["type"] as? String == "audit-follow")
    #expect(Self.object(sent.current.last) == frames[1].wire as NSDictionary)
    session.receive(payload: frames[2].payload)
    #expect(session.entries.map(\.seq) == [7, 6])
    #expect(session.next == 6)
    #expect(session.canLoadMore)

    // The older page.
    session.loadMore()
    #expect(Self.object(sent.current.last) == frames[3].wire as NSDictionary)
    session.receive(payload: frames[4].payload)
    #expect(session.entries.map(\.seq) == [7, 6, 4, 3])
    #expect(session.next == nil)
    #expect(!session.canLoadMore)
    let rows = AuditTrailRows.rows(session.entries)
    #expect(rows.first?.entry.outcome == "declined")
    #expect(AuditPresentation.detail(rows[2].entry) == "git commit -m wip")

    // Follow script runs and approvals: the follow is the fixture's; its page (empty here)
    // comes before the append is shown.
    let follow = AuditFilter(kinds: ["script-run", "approval"])
    session.show(follow)
    #expect(Self.object(sent.current.dropLast().last) == frames[5].wire as NSDictionary)
    let chain = try #require(frames[0].wire["chain"])
    let empty = try JSONSerialization.data(
      withJSONObject: ["type": "audit-page", "entries": [Any](), "chain": chain])
    session.receive(payload: String(decoding: empty, as: UTF8.self))
    session.receive(payload: frames[6].payload)
    #expect(session.entries.map(\.seq) == [8])
    #expect(session.chain?.head?.seq == 8)
    #expect(AuditPresentation.title(session.entries[0]) == "publish-release")

    // The anchor's hashes: the stored ones agree, and a seq never written is no alarm.
    session.verify(seqs: [3, 8, 99])
    #expect(Self.object(sent.current.last) == frames[7].wire as NSDictionary)
    session.receive(payload: frames[8].payload)
    #expect(session.alarms.isEmpty)
    #expect(!session.isUnverified)

    // A refused query: the detail as it is, and no retry.
    session.show(AuditFilter(until: "2026-13-45"))
    let query = try #require(Self.object(sent.current.last))
    #expect(query["filter"] as? NSDictionary == frames[9].wire["filter"] as? NSDictionary)
    let count = sent.current.count
    session.receive(payload: frames[10].payload)
    #expect(session.refusal?.kind == .query)
    #expect(session.refusal?.detail == "until is not a date-time with an offset: 2026-13-45")
    #expect(session.refusal.map(AuditPresentation.refusalTitle) == "The Mac refused the search")
    #expect(!session.isLoading)
    #expect(sent.current.count == count, "a refusal is not retried")

    // A refused verify: the log couldn't be checked.
    session.verify(seqs: [1, 2, 3])
    #expect(Self.object(sent.current.last) == frames[11].wire as NSDictionary)
    session.receive(payload: frames[12].payload)
    #expect(session.refusal?.kind == .verify)
    #expect(session.refusal?.detail == "the audit log is off on this host")
    #expect(session.isUnverified)
    #expect(session.alarms.isEmpty)
  }

  @Test func aHashThatChangedRaisesTheBannerAndIsSaved() throws {
    let frames = try Self.fixture()
    var anchor = AuditAnchor()
    anchor.observe(AuditChain(head: .init(seq: 8, hash: "not-what-was-written")), day: "2026-11-22")
    let saved = Locked<[AuditAnchor]>([])
    let session = AuditSession(anchor: anchor, now: { Self.now }, anchorChanged: { changed in
      saved.withLock { $0.append(changed) }
    })
    let sent = Locked<[String]>([])
    session.connect { payload in sent.withLock { $0.append(payload) } }
    session.verify(seqs: [3, 8, 99])
    session.receive(payload: frames[8].payload)
    #expect(session.alarms == [.hashChanged(seq: 8)])
    #expect(saved.current.last?.alarms == [.hashChanged(seq: 8)], "an alarm outlives a relaunch")
    let banner = try #require(AuditPresentation.banner(alarms: session.alarms, chain: session.chain))
    #expect(banner.title == "Audit log altered: entry 8")
    // Accepting the log starts the record again from the chain.
    session.acknowledgeAlarms()
    #expect(session.alarms.isEmpty)
    #expect(session.anchor.head(at: 8)?.hash.hasPrefix("738d10a9") == true)
  }

  @Test func aLogThatCouldntBeCheckedIsSaidSoWhateverTheAlarms() throws {
    let frames = try Self.fixture()
    // No alarms: the line shows alone.
    let quiet = AuditSession(now: { Self.now })
    quiet.connect { _ in }
    quiet.verify(seqs: [1, 2, 3])
    quiet.receive(payload: frames[12].payload)
    let alone = AuditPresentation.warnings(
      alarms: quiet.alarms, chain: quiet.chain, isUnverified: quiet.isUnverified,
      anchorProblem: nil)
    #expect(alone.banner == nil)
    #expect(alone.unverified == AuditPresentation.unverifiedText)
    #expect(!alone.isEmpty)

    // An alarm held too: the banner and the line both show.
    var anchor = AuditAnchor()
    anchor.observe(AuditChain(head: .init(seq: 8, hash: "not-what-was-written")), day: "2026-11-22")
    let alarmed = AuditSession(anchor: anchor, now: { Self.now })
    alarmed.connect { _ in }
    alarmed.verify(seqs: [3, 8, 99])
    alarmed.receive(payload: frames[8].payload)
    alarmed.verify(seqs: [1, 2, 3])
    alarmed.receive(payload: frames[12].payload)
    try #require(!alarmed.alarms.isEmpty)
    let both = AuditPresentation.warnings(
      alarms: alarmed.alarms, chain: alarmed.chain, isUnverified: alarmed.isUnverified,
      anchorProblem: nil)
    #expect(both.banner != nil)
    #expect(both.unverified == AuditPresentation.unverifiedText)

    // The connection's warnings read its session the same way.
    let harness = connection(FakeHarness())
    harness.audit.connect { _ in }
    harness.audit.verify(seqs: [1, 2, 3])
    harness.audit.receive(payload: frames[12].payload)
    #expect(AuditWarnings.warnings(harness).unverified == AuditPresentation.unverifiedText)
    #expect(AuditWarnings.warnings(harness).banner == nil)
    #expect(AuditWarnings.hasAny(harness))
  }

  // MARK: The anchor's file

  static func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
  }

  @Test func theAnchorIsSavedPerPairingAndReadBack() {
    let directory = Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairing = UUID()
    let file = AuditAnchorFile(directory: directory, pairing: pairing)
    #expect(file.load().isEmpty)
    #expect(file.problem == nil)
    var anchor = AuditAnchor()
    anchor.observe(AuditChain(head: .init(seq: 7, hash: "d192")), day: "2026-11-22")
    file.save(anchor)
    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(pairing.uuidString).json").path))
    #expect(AuditAnchorFile(directory: directory, pairing: pairing).load() == anchor)
    #expect(AuditAnchorFile(directory: directory, pairing: UUID()).load().isEmpty)
  }

  @Test func aDamagedAnchorIsNeverWrittenOverUntilItIsSetAside() throws {
    let directory = Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairing = UUID()
    let url = directory.appendingPathComponent("\(pairing.uuidString).json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: url)
    let file = AuditAnchorFile(directory: directory, pairing: pairing)
    #expect(file.load().isEmpty)
    #expect(file.problem != nil)
    var anchor = AuditAnchor()
    anchor.observe(AuditChain(head: .init(seq: 7, hash: "d192")), day: "2026-11-22")
    file.save(anchor)
    #expect(try String(contentsOf: url, encoding: .utf8) == "not json", "the evidence stays")
    file.setAside(saving: anchor)
    #expect(file.problem == nil)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(names.contains { $0.hasPrefix("\(pairing.uuidString).damaged-") })
    #expect(AuditAnchorFile(directory: directory, pairing: pairing).load() == anchor)
  }

  @Test func aDamagedAnchorThatCantBeMovedIsKeptAndSaidSo() throws {
    let directory = Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairing = UUID()
    let url = directory.appendingPathComponent("\(pairing.uuidString).json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: url)
    let file = AuditAnchorFile(directory: directory, pairing: pairing)
    _ = file.load()
    var anchor = AuditAnchor()
    anchor.observe(AuditChain(head: .init(seq: 7, hash: "d192")), day: "2026-11-22")
    struct Refused: Error {}
    file.setAside(saving: anchor) { _, _ in throw Refused() }
    #expect(file.problem?.contains("Couldn't set it aside") == true)
    #expect(try String(contentsOf: url, encoding: .utf8) == "not json", "the evidence stays")
    file.save(anchor)
    #expect(try String(contentsOf: url, encoding: .utf8) == "not json")
  }

  @Test func settingTheRecordAsideKeepsTheAlarmsAndAcceptingKeepsTheDamagedFile() throws {
    let directory = Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairing = Pairing(id: UUID(), baseURL: URL(string: "http://127.0.0.1:1")!, addedAt: .now)
    let url = directory.appendingPathComponent("\(pairing.id.uuidString).json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: url)
    let frames = try Self.fixture()
    let harness = HarnessConnection(
      pairing: pairing, token: "tok", session: URLSession(configuration: .ephemeral),
      auditDirectory: directory)
    #expect(harness.auditAnchor.problem != nil)
    // A chain the anchor (empty) can't fault, then an alarm: the Mac's own check.
    harness.audit.receive(payload: frames[0].payload)
    harness.audit.receive(
      payload: #"{"type":"audit-appended","entries":[],"chain":{"ok":false,"head":{"seq":7,"hash":"x"},"breaks":[{"seq":5,"kind":"mismatch"}]}}"#)
    #expect(harness.audit.alarms == [.chainBroken(seq: 5, kind: "mismatch")])
    harness.setAuditAnchorAside()
    #expect(harness.auditAnchor.problem == nil)
    #expect(!harness.audit.alarms.isEmpty, "setting the record aside accepts nothing")
    harness.acceptAuditLog()
    #expect(harness.audit.alarms.isEmpty)
  }

  // MARK: The connection's session

  private static let helloWithAudit =
    #"{"type":"hello","protocol":1,"version":"1.120.0","kinds":["agent","mover","terminal","audit"],"root":"/Users/me/fx-agents","client":1}"#

  private func connection(_ fake: FakeHarness) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      switch type {
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s9","kind":"audit","location":"."}"#])
      case "input":
        return .init(status: 204)
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    return HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now), token: "tok",
      session: fake.session, auditDirectory: nil)
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map { $0.object }
  }

  @Test func theConnectionStartsOneAuditSessionAndFeedsItsFrames() async throws {
    let frames = try Self.fixture()
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), Self.helloWithAudit],
        stayOpen: true)
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually { !requests(fake, "start").isEmpty })
    #expect(harness.servesAudit)
    let start = try #require(requests(fake, "start").first)
    #expect(start["kind"] as? String == "audit")
    #expect(start["location"] as? String == ".")
    #expect(await eventually { harness.auditWatch?.isAttached == true })
    harness.handle(
      .message(HarnessMessage(line: #"{"type":"event","session":"s9","payload":\#(frames[0].payload)}"#)!))
    #expect(harness.audit.hasSnapshot)
    #expect(harness.audit.chain?.head?.seq == 7)
    // Showing the log sends a follow and a query to that session.
    harness.audit.show(AuditFilter(kinds: ["tool-call"]))
    #expect(await eventually { requests(fake, "input").count == 2 })
    let inputs = requests(fake, "input")
    #expect(inputs.allSatisfy { $0["session"] as? String == "s9" })
    // The two inputs are separate requests, so they may arrive in either order.
    let payloads = inputs.compactMap { $0["payload"] as? NSDictionary }
    // The connection's session asks for a full page (200), the fixture's for 2.
    let query = payloads.first { $0["type"] as? String == "audit-query" }
    #expect(query?["filter"] as? NSDictionary == frames[1].wire["filter"] as? NSDictionary)
    #expect(query?["limit"] as? Int == 200)
    #expect(payloads.contains { $0["type"] as? String == "audit-follow" })
    #expect(requests(fake, "start").count == 1, "one start per connection")
    harness.suspend()
  }

  @Test func aNoteShownIsReportedOnceToTheAuditSession() async throws {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), Self.helloWithAudit],
        stayOpen: true)
    ]
    let harness = connection(fake)
    let payload = try #require(
      PushPayload(userInfo: ["fx": ["harness": ["root": "/Users/me/fx-agents"], "session": "s4", "ask": "12"]]))
    let report = AppState.notAnsweredReport(
      payload, title: "Couldn't approve", body: "The Mac didn't answer", shownAt: .now)
    #expect(!harness.audit.report(report), "nothing before the connection")
    harness.connect()
    #expect(await eventually { harness.auditWatch?.isAttached == true })
    harness.handle(
      .message(
        HarnessMessage(
          line: #"{"type":"event","session":"s9","payload":{"type":"audit","chain":\#(Self.chain(head: 5, seen: 3, unseen: 2))}}"#)!))
    #expect(harness.audit.chain != nil)
    #expect(harness.audit.report(report))
    #expect(await eventually { requests(fake, "input").count == 1 })
    let input = try #require(requests(fake, "input").first)
    #expect(input["session"] as? String == "s9")
    let sent = try #require(input["payload"] as? NSDictionary)
    #expect(sent["type"] as? String == "audit-notified")
    #expect(sent["what"] as? String == "not-answered")
    #expect(sent["session"] as? String == "s4")
    #expect(sent["ask"] as? String == "12")
    #expect(sent["title"] as? String == "Couldn't approve")
    try? await Task.sleep(for: .milliseconds(200))
    #expect(requests(fake, "input").count == 1, "one report, never retried")
    harness.suspend()
  }

  @Test func aHarnessWithoutTheKindIsNeverAskedForTheAuditLog() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let harness = connection(fake)
    harness.connect()
    #expect(await eventually { !requests(fake, "list").isEmpty })
    #expect(!harness.servesAudit)
    try? await Task.sleep(for: .milliseconds(200))
    #expect(requests(fake, "start").isEmpty)
    #expect(harness.auditWatch == nil)
    #expect(!AuditWarnings.hasAny(harness))
    harness.suspend()
  }

  @Test func aLongValueOrALargeTypeSizePutsTheLabelAboveTheValue() {
    let limit = AuditPresentation.stackedFieldLength
    let short = String(repeating: "a", count: limit)
    let long = String(repeating: "a", count: limit + 1)
    #expect(!AuditPresentation.stacksField(short, accessibilitySize: false))
    #expect(AuditPresentation.stacksField(long, accessibilitySize: false))
    #expect(AuditPresentation.stacksField("ok", accessibilitySize: true))
    #expect(AuditPresentation.stacksField("", accessibilitySize: true))
  }
}

/// The kinds and alerts of arch's `docs/2026-11-27-audit-vs-logs-design.md` (isos-5): the
/// words and icons of `sandbox`, `config` and `access` entries, a fence denial folded under
/// its call and red, and the row a tapped alert opens at.
@MainActor
struct AuditAlertTests {
  private func denial(_ seq: Int, call: String?, fence: Bool) -> AuditEntry {
    var fields: [String: AuditValue] = [
      "event": .string("denied"), "op": .string("network"), "target_host": .string("example.com"),
      "target_port": .int(443), "count": .int(2),
    ]
    if let call { fields["call_id"] = .string(call) }
    if fence { fields["fence"] = .bool(true) }
    return AuditTests.entry(seq, AuditKind.sandbox, fields: fields)
  }

  @Test func theNewKindsAreWordedByScopekit() {
    let denied = denial(3, call: nil, fence: false)
    #expect(AuditPresentation.title(denied) == "Denied: network to example.com:443 (×2)")
    #expect(AuditPresentation.symbol(denied).name == "xmark.shield")
    #expect(!AuditPresentation.symbol(denied).isFailure, "an ordinary denial isn't red")
    let rules = AuditTests.entry(4, AuditKind.config, fields: ["event": .string("rules")])
    #expect(AuditPresentation.title(rules) == "Sandbox rules changed")
    let refused = AuditTests.entry(
      5, AuditKind.access,
      fields: ["event": .string("refused"), "count": .int(4), "remote": .string("192.168.1.77")])
    #expect(AuditPresentation.title(refused) == "Refused 4 remote requests from 192.168.1.77")
    #expect(AuditPresentation.symbol(refused).isFailure, "a refused request is an alert")
    let paired = AuditTests.entry(
      6, AuditKind.access, fields: ["event": .string("paired"), "client_name": .string("iPhone")])
    #expect(AuditPresentation.title(paired) == "Phone paired")
    #expect(AuditPresentation.detail(paired) == "iPhone")
    #expect(!AuditPresentation.symbol(paired).isFailure)
  }

  @Test func aFenceDenialFoldsUnderItsCallInRed() throws {
    let call = AuditTests.call(5, tool: "write-file", id: "c1")
    let fence = denial(6, call: "c1", fence: true)
    let row = try #require(AuditTrailRows.rows([fence, call]).first { $0.id == 5 })
    #expect(row.sandboxDenials.map(\.seq) == [6])
    #expect(AuditPresentation.denial(fence).isAlert)
    #expect(!AuditPresentation.denial(denial(7, call: nil, fence: false)).isAlert)
    #expect(AuditPresentation.symbol(row).isFailure, "the call's icon goes red")
    #expect(AuditScreen.row(row, holds: 6), "a tapped alert about the denial opens at its call")
    #expect(AuditScreen.row(row, holds: 5))
    #expect(!AuditScreen.row(row, holds: 7))
  }

  @Test func anApprovalWithAChoiceNamesTheChoice() {
    func approval(_ choice: String?, answer: String) -> AuditEntry {
      var fields: [String: AuditValue] = [
        "subject": .string("ask-yes-no"), "answer": .string(answer),
      ]
      if let choice { fields["choice"] = .string(choice) }
      return AuditTests.entry(1, "approval", fields: fields)
    }
    let no = approval("no", answer: "approved")
    #expect(AuditPresentation.title(no) == "Answered No: ask-yes-no")
    #expect(AuditPresentation.symbol(no) == ("text.bubble.fill", false))
    let cancel = approval("cancel", answer: "declined")
    #expect(AuditPresentation.title(cancel) == "Answered Cancel: ask-yes-no")
    #expect(AuditPresentation.symbol(cancel) == ("hand.raised.fill", true))
    let plain = approval(nil, answer: "approved")
    #expect(AuditPresentation.title(plain) == "Approved ask-yes-no")
    #expect(AuditPresentation.symbol(plain) == ("hand.thumbsup.fill", false))
  }
}
