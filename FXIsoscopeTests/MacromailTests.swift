import Foundation
import MacroHarness
import MacsSharedCore
import MamaProtocol
import Testing

@testable import FXIsoscope

/// Macromail on the phone (arch's `docs/phone-mail-and-reports-design.md`, step 1): the
/// row's count, the screen's state from scki's monitor, the words and paths, and that the
/// phone only ever joins the mover.
@MainActor
struct MacromailTests {
  static let root = "/Users/me/Development/fx-agents"
  static let box = root + "/scopes/fx-isoscope/.microspace/mail/"

  static let hello = #"{"type":"hello","protocol":1,"version":"0.5.0","interval_seconds":5}"#
  static let microboxes =
    #"{"type":"microboxes","microboxes":[{"path":"\#(root)/scopes/fx-isoscope","address":"isos","state":"ok","waiting":1,"held":1,"inbox":0,"inbox_messages":[]}]}"#

  static func held(_ id: String, reason: String = "unknown-address", subject: String? = "Hello") -> String {
    let subject = subject.map { #","subject":"\#($0)""# } ?? ""
    return
      #"{"type":"held","id":"\#(id)","path":"\#(box)outbox/\#(id)","reason":"\#(reason)","detail":"no microbox has the address 'arch'"\#(subject)}"#
  }

  static func delivered(_ id: String) -> String {
    #"{"type":"delivered","id":"\#(id)","from":"arch","to":"isos","from_path":"\#(root)/scopes/fx-agents-arch/.microspace/mail/archive/\#(id)","to_path":"\#(box)inbox/\#(id)","at":"2026-11-19T09:00:00+11:00","subject":"Test and release"}"#
  }

  /// A watch that records what it sends.
  private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func add(_ line: String) { lock.withLock { lines.append(line) } }
  }

  private func watch(sent: Sent = Sent()) -> HarnessMoverWatch {
    HarnessMoverWatch(session: "s9") { payload, _ in sent.add(payload) }
  }

  private func feed(_ watch: HarnessMoverWatch, _ lines: String...) {
    for line in lines { watch.receive(.event(session: "s9", payload: line)) }
  }

  // MARK: The row

  /// The navigation states design: the tray is scopekit's Macromail table, with no count.
  @Test func theTraySaysTheMoversState() {
    let off = MacromailRow.state(running: false, held: nil)
    #expect(off.name == "Off")
    #expect(off.look == NavLook(tone: .ended, filled: false))
    let watching = MacromailRow.state(running: true, held: 0)
    #expect(watching.name == "Watching")
    #expect(watching.look == NavLook(tone: .idle, filled: true))
    let holding = MacromailRow.state(running: true, held: 2)
    #expect(holding.words == "Holding 2")
    #expect(holding.look == NavLook(tone: .needsYou, filled: true))
    #expect(NavIconView.symbolName(MacromailRow.symbol, look: holding.look) == "tray.2.fill")
  }

  /// A starting Mailer pulses in blue (the rule for the looks, item 112312); the rest are
  /// still, and nothing pulses under the UI tests.
  @Test func aStartingMailerPulses() {
    let starting = NavState.macromail(phase: .starting, heldCount: 0, lastDelivery: nil)
    #expect(starting.look == NavLook(tone: .idle, filled: true, pulses: true))
    #expect(NavIconView.pulses(starting.look, still: false))
    #expect(!NavIconView.pulses(starting.look, still: true), "still under the UI tests")
    let watching = MacromailRow.state(running: true, held: 0)
    #expect(!NavIconView.pulses(watching.look, still: false))
  }

  @Test func theWatchedMoversOwnStateWins() {
    let watch = watch()
    #expect(MacromailRow.state(running: true, held: 0, monitor: watch.monitor).name == "Starting")
    feed(watch, Self.hello, Self.microboxes, Self.held("20261119071000-isos-arch.md"))
    let state = MacromailRow.state(running: true, held: 0, monitor: watch.monitor)
    #expect(state.words == "Holding 1", "the watch's count, over the summary's")
  }

  // MARK: The screen's state

  @Test func aFreshWatchIsRunningUntilTheMoverSpeaks() {
    let watch = watch()
    #expect(watch.presentation == MacromailPresentation(phase: .starting, heldCount: 0))
    #expect(watch.presentation.label == "Running")
    #expect(watch.held.isEmpty)
    #expect(watch.recent.isEmpty)
  }

  @Test func theCatchUpGivesTheStateLineAndTheHeldMessages() {
    let watch = watch()
    feed(
      watch, Self.hello, Self.microboxes, Self.held("20261119070000-isos-arch.md"),
      Self.held("20261119071000-isos-macs.md", reason: "recipient-down", subject: nil))
    #expect(watch.presentation.label == "2 messages held")
    #expect(watch.presentation.tone == .held)
    #expect(watch.held.map(\.id) == ["20261119070000-isos-arch.md", "20261119071000-isos-macs.md"])
    #expect(watch.held.first?.explanation == "unknown address: no microbox has the address 'arch'")
    // The log is newest first.
    #expect(watch.recent.count == 2)
    guard case .held(let newest) = watch.recent.first?.kind else {
      Issue.record("the newest entry isn't the second hold")
      return
    }
    #expect(newest.id == "20261119071000-isos-macs.md")
  }

  @Test func oneHeldMessageIsSingular() {
    let watch = watch()
    feed(watch, Self.hello, Self.microboxes, Self.held("20261119070000-isos-arch.md"))
    #expect(watch.presentation.label == "1 message held")
  }

  @Test func aDeliveryClearsTheHoldAndIsTheLastDelivery() {
    let watch = watch()
    let id = "20261119070000-isos-arch.md"
    feed(watch, Self.hello, Self.microboxes, Self.held(id))
    #expect(watch.monitor.lastDelivery == nil)
    feed(watch, Self.delivered(id))
    #expect(watch.held.isEmpty)
    #expect(watch.presentation.label == "Running")
    #expect(watch.monitor.lastDelivery != nil)
    guard case .delivered(let delivery) = watch.recent.first?.kind else {
      Issue.record("the newest entry isn't the delivery")
      return
    }
    #expect(delivery.toPath == Self.box + "inbox/" + id)
  }

  @Test func aWithdrawnMessageClearsTheHold() {
    let watch = watch()
    let id = "20261119070000-isos-arch.md"
    feed(watch, Self.hello, Self.microboxes, Self.held(id))
    feed(watch, #"{"type":"withdrawn","id":"\#(id)","path":"\#(Self.box)outbox/\#(id)"}"#)
    #expect(watch.held.isEmpty)
    #expect(watch.presentation.label == "Running")
  }

  @Test func aMoverOfAnotherProtocolIsSaidSo() {
    let watch = watch()
    feed(watch, #"{"type":"hello","protocol":9,"version":"9.0.0","interval_seconds":5}"#)
    #expect(watch.presentation.label == "Protocol 9 unsupported")
    #expect(watch.presentation.tone == .failed)
  }

  @Test func theMoverEndingStopsItsState() {
    let watch = watch()
    let id = "20261119070000-isos-arch.md"
    feed(watch, Self.hello, Self.microboxes, Self.held(id))
    watch.ended(nil)
    #expect(watch.hasEnded)
    #expect(watch.presentation.label == "Stopped")
    #expect(watch.held.isEmpty)
  }

  @Test func aCrashedMoverIsFailedWithItsCode() {
    let watch = watch()
    feed(watch, Self.hello, Self.microboxes)
    watch.ended(HarnessExit(code: 3))
    #expect(watch.presentation.label == "Exited (3)")
    #expect(watch.presentation.tone == .failed)
  }

  @Test func strayLinesAndDiagnosticsAreKeptOutOfTheLog() {
    let watch = watch()
    feed(watch, "not json", Self.hello)
    watch.receive(.diagnostic(session: "s9", text: "a traceback"))
    #expect(watch.recent.isEmpty)
    #expect(watch.presentation.label == "Running")
  }

  @Test func losingTheAttachmentStartsTheStateOver() {
    let watch = watch()
    watch.attached()
    feed(watch, Self.hello, Self.microboxes, Self.held("20261119070000-isos-arch.md"))
    watch.lostAttachment()
    #expect(!watch.isAttached)
    #expect(watch.held.isEmpty)
    #expect(watch.recent.isEmpty)
    #expect(watch.presentation.label == "Running")
  }

  @Test func anAttachRefusedLeavesAProblem() {
    let watch = watch()
    watch.attachFailed("no session s9")
    #expect(watch.problem == "Couldn't watch Macromail: no session s9.")
    watch.attached()
    #expect(watch.problem == nil)
  }

  // MARK: Actions

  @Test func deliverNowAndRestartSendTheMoversTwoRequests() {
    let sent = Sent()
    let watch = watch(sent: sent)
    watch.deliverNow()
    watch.restart()
    #expect(sent.all == [#"{"type":"collect-deliver"}"#, #"{"type":"restart"}"#])
  }

  @Test func aRefusedRequestIsReportedUntilTheNextOne() async {
    var refuse: (@Sendable (String) -> Void)?
    let watch = HarnessMoverWatch(session: "s9") { _, refused in refuse = refused }
    watch.deliverNow()
    refuse?("not on the phone")
    #expect(await eventually { watch.actionProblem == "fx-macroharness refused it: not on the phone" })
    watch.restart()
    #expect(watch.actionProblem == nil)
  }

  // MARK: Words and paths

  @Test func theStateLineWordsEachPhase() {
    #expect(MacromailPresentation(phase: .off, heldCount: 0).label == "Stopped")
    #expect(MacromailPresentation(phase: .ended, heldCount: 0).tone == .stopped)
    #expect(MacromailPresentation(phase: .exited(nil), heldCount: 0).label == "Exited (signal)")
    #expect(MacromailPresentation(phase: .failedToStart("no"), heldCount: 0).label == "Couldn't start")
    #expect(MacromailPresentation(phase: .watching, heldCount: 0).tone == .running)
  }

  @Test func theLastDeliveryIsInWords() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(
      MacromailPresentation.lastDeliveryText(nil, now: now)
        == "No delivery since this phone connected")
    #expect(
      MacromailPresentation.lastDeliveryText(now.addingTimeInterval(-300), now: now)
        == "Last delivery 5 minutes ago")
  }

  @Test func aHoldsAddressesComeFromItsFileName() {
    let hold = Hold(id: "20261119055702-arch-isos.md", path: "", reason: .unknownAddress)
    #expect(MacromailPresentation.addresses(inID: hold.id)?.from == "arch")
    #expect(MacromailPresentation.holdAddressesText(hold) == "arch → isos")
    #expect(MacromailPresentation.addresses(inID: "notes.md") == nil)
    #expect(MacromailPresentation.addresses(inID: "20261119-a-b-c.md") == nil)
    #expect(MacromailPresentation.holdTitle(hold) == hold.id)
    #expect(MacromailPresentation.holdTitle(Hold(id: "x", path: "", reason: .collision, subject: "Hi")) == "Hi")
  }

  @Test func aMessageOpensInItsMicrospacesViewer() {
    let id = "20261119055702-arch-isos.md"
    let target = MacromailPresentation.target(for: Self.box + "inbox/" + id, root: Self.root)
    #expect(target == .init(location: "scopes/fx-isoscope", path: ".microspace/mail/inbox/" + id))
    #expect(target?.archived == .init(location: "scopes/fx-isoscope", path: ".microspace/mail/archive/" + id))
    let held = MacromailPresentation.target(for: Self.box + "outbox/" + id, root: Self.root + "/")
    #expect(held?.archived?.path == ".microspace/mail/archive/" + id)
  }

  @Test func theRootsOwnMailboxIsLocationDot() {
    let target = MacromailPresentation.target(
      for: Self.root + "/.microspace/mail/inbox/a.md", root: Self.root)
    #expect(target == .init(location: ".", path: ".microspace/mail/inbox/a.md"))
  }

  @Test func aPathOutsideTheRootOrAMailboxHasNoTarget() {
    #expect(MacromailPresentation.target(for: "/elsewhere/.microspace/mail/inbox/a.md", root: Self.root) == nil)
    #expect(MacromailPresentation.target(for: Self.root + "/scopes/fx-isoscope/docs/a.md", root: Self.root) == nil)
    #expect(MacromailPresentation.target(for: Self.root + "-more/.microspace/mail/a.md", root: Self.root) == nil)
    #expect(MacromailPresentation.target(for: Self.box + "inbox/a.md", root: Self.root)?.archived?.path
      == ".microspace/mail/archive/a.md")
    let bare = MacromailPresentation.Target(location: "x", path: ".microspace/mail/a.md")
    #expect(bare.archived == nil)
  }

  // MARK: Through a harness

  private func online(_ fake: FakeHarness, mover: String?) async -> HarnessConnection {
    let sessions =
      mover.map { [$0] } ?? [
        #"{"session":"s1","kind":"terminal","location":".","watchers":0,"summary":{}}"#
      ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      func line(_ text: String) -> FakeHarness.Response { .init(status: 200, lines: [text]) }
      switch type {
      case "list":
        return line(
          #"{"type":"sessions","req":"\#(req)","sessions":[\#(sessions.joined(separator: ","))]}"#)
      case "attach":
        return line(
          #"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"mover","location":"."}"#)
      case "detach":
        return line(#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#)
      case "input":
        return .init(status: 204)
      default:
        return line(#"{"type":"error","req":"\#(req)","message":"no"}"#)
      }
    }
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(4, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.sessions.count == 1 })
    return harness
  }

  private static let moverJSON =
    #"{"session":"s9","kind":"mover","location":".","watchers":1,"summary":{"held":2}}"#

  @Test func theRowCountsWhatTheMoverHolds() async {
    let harness = await online(FakeHarness(), mover: Self.moverJSON)
    #expect(harness.moverSession?.session == "s9")
    #expect(harness.heldMailCount == 2)
  }

  @Test func withNoMoverThereIsNoCount() async {
    let harness = await online(FakeHarness(), mover: nil)
    #expect(harness.moverSession == nil)
    #expect(harness.heldMailCount == nil)
  }

  @Test func theScreenJoinsTheMoverAndLeavesItRunning() async {
    let fake = FakeHarness()
    let harness = await online(fake, mover: Self.moverJSON)
    let watch = harness.watchMover("s9")
    #expect(await eventually { watch.isAttached })
    harness.unwatchMover("s9")
    #expect(await eventually { fake.types.contains("detach") })
    let types = fake.types
    #expect(types.contains("attach"))
    #expect(!types.contains("start"))
    #expect(!types.contains("stop"))
  }

  // MARK: Who a message is addressed to

  private static let comms = HarnessConversation(
    location: "scopes/fx-agents-arch", id: "2026-11-20-100000+1100-comms",
    stamp: "2026-11-20-100000+1100", short: "comms", slug: "comms")

  private static func delivery(
    from: String = "isos", to: String = "arch", fromConversation: String? = nil,
    toConversation: String? = nil, subject: String? = "Done", urgent: Bool? = nil,
    fromAgent: String? = nil, toAgent: String? = nil
  ) -> Delivery {
    Delivery(
      id: "20261120100000-isos-arch.md", from: from, to: to, fromPath: "/a", toPath: "/b",
      at: "2026-11-20T10:00:00+11:00", subject: subject, fromConversation: fromConversation,
      toConversation: toConversation, urgent: urgent, fromAgent: fromAgent, toAgent: toAgent)
  }

  // MARK: The urgent badge (agents-mail design, step F)

  @Test func anUrgentMessageCarriesTheBadgeAndSaysUrgent() {
    let urgent = Self.delivery(urgent: true)
    #expect(MacromailPresentation.deliverySymbol(urgent) == "exclamationmark.circle.fill")
    #expect(
      MacromailPresentation.deliveryLabel(urgent, conversations: [Self.comms])
        == "Urgent, isos → arch/(recipient): Done")
    #expect(
      MacromailPresentation.deliveryText(urgent, conversations: [Self.comms])
        == "isos → arch/(recipient): Done", "the line itself is unchanged")
  }

  @Test func aDeliveryRowSaysItsTime() {
    #expect(
      MacromailPresentation.deliveryLabel(
        Self.delivery(urgent: true), conversations: [Self.comms], time: "7:29:49 pm")
        == "Urgent, isos → arch/(recipient): Done, 7:29:49 pm")
    #expect(
      MacromailPresentation.deliveryLabel(Self.delivery(), conversations: [], time: "7:29:49 pm")
        == "isos → arch/(recipient): Done, 7:29:49 pm")
  }

  @Test func aMessageWithNoUrgentIsUnchanged() {
    for plain in [Self.delivery(), Self.delivery(urgent: false)] {
      #expect(MacromailPresentation.deliverySymbol(plain) == "checkmark.circle")
      #expect(
        MacromailPresentation.deliveryLabel(plain, conversations: [Self.comms])
          == "isos → arch/(recipient): Done")
    }
  }

  @Test func aDeliveryShowsTheConversationItIsAddressedTo() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(toConversation: "2026-11-20-100000+1100"), conversations: [Self.comms])
    #expect(text == "isos → arch/comms: Done")
  }

  @Test func aStampWithNoConversationOrHeaderShowsTheStamp() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(toConversation: "2026-11-20-100000+1100"), conversations: [])
    #expect(text == "isos → arch/2026-11-20-100000+1100: Done", "old mail has no header")
  }

  // MARK: The from-agent and to-agent headers (agents without stamps)

  @Test func theAgentHeadersNameWhatTheListCannot() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(
        from: "arch", to: "isos", fromConversation: "2026-11-20-100000+1100",
        toConversation: "2026-11-21-100000+1100", fromAgent: "arch/comms",
        toAgent: "isos/engineer"),
      conversations: [])
    #expect(text == "arch/comms → isos/engineer: Done")
  }

  @Test func theListWinsOverAnAgentHeader() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(toConversation: "2026-11-20-100000+1100", toAgent: "arch/old-name"),
      conversations: [Self.comms])
    #expect(text == "isos → arch/comms: Done", "the list has the name after a rename")
  }

  @Test func anAgentHeaderWithAnotherCodeIsIgnored() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(fromAgent: "macs/maha", toAgent: "arch/comms"), conversations: [])
    #expect(text == "isos → arch/comms: Done", "the sender's header names another code")
  }

  @Test func aMessageWithNoToConversationShowsTheRecipient() {
    let text = MacromailPresentation.deliveryText(Self.delivery(), conversations: [Self.comms])
    #expect(text == "isos → arch/(recipient): Done")
  }

  @Test func theSenderShowsItsConversationWhenTheHeaderHasOne() {
    let text = MacromailPresentation.deliveryText(
      Self.delivery(from: "arch", to: "isos", fromConversation: "2026-11-20-100000+1100"),
      conversations: [Self.comms])
    #expect(text == "arch/comms → isos/(recipient): Done")
  }

  // MARK: Each microspace's agents under its mailbox (agents-mail design, step F)

  private static func agent(
    _ stamp: String, _ slug: String, live: Bool, location: String = "_common/fx-agents-arch"
  ) -> HarnessConversation {
    HarnessConversation(
      location: location, id: "\(stamp)-\(slug)", stamp: stamp, short: slug, slug: slug,
      session: live ? "s-\(slug)" : nil)
  }

  private static let archComms = agent("2026-11-20-072555+1100", "comms", live: true)
  private static let archManager = agent("2026-11-19-090000+1100", "manager", live: true)
  private static let archOld = agent("2026-11-10-080000+1100", "old", live: false)

  private static func mailbox(
    _ path: String, _ address: String?, recipient: String? = nil, to: [String?] = []
  ) -> Microbox {
    Microbox(
      path: root + "/" + path, address: address, inbox: to.count, recipient: recipient,
      inboxMessages: to.enumerated().map { InboxMessage(id: "m\($0.offset)", toConversation: $0.element) })
  }

  private static func lines(_ boxes: [MacromailPresentation.Mailbox]) -> [String] {
    boxes.flatMap { box in
      ["\(box.title) \(box.unread)"]
        + box.rows.map {
          "  \(MacromailPresentation.recipientText($0))\($0.isReceiver ? " (receiver)" : "")"
            + " \($0.unread)\($0.live ? "" : " idle")"
        }
    }
  }

  @Test func eachMailboxListsItsLiveAgentsWithTheReceiverFirst() {
    let boxes = MacromailPresentation.mailboxes(
      [Self.mailbox("_common/fx-agents-arch", "arch", recipient: Self.archManager.stamp)],
      conversations: [Self.archComms, Self.archManager, Self.archOld], root: Self.root)
    #expect(Self.lines(boxes) == ["arch 0", "  arch/manager (receiver) 0", "  arch/comms 0"])
  }

  @Test func anInactiveAgentShowsOnlyWithUnreadMailGreyed() {
    let boxes = MacromailPresentation.mailboxes(
      [
        Self.mailbox(
          "_common/fx-agents-arch", "arch", recipient: Self.archComms.stamp,
          to: [Self.archOld.stamp, nil])
      ],
      conversations: [Self.archComms, Self.archManager, Self.archOld], root: Self.root)
    #expect(
      Self.lines(boxes) == [
        "arch 2", "  arch/comms (receiver) 1", "  arch/manager 0", "  arch/old 1 idle",
      ])
  }

  @Test func aMailboxWithNoAgentsAndNoMailIsLeftOut() {
    let boxes = MacromailPresentation.mailboxes(
      [
        Self.mailbox("scopes/fx-isoscope", "isos"),
        Self.mailbox("_common/fx-agents-arch", "arch", recipient: Self.archComms.stamp),
      ],
      conversations: [Self.archComms], root: Self.root)
    #expect(boxes.map(\.title) == ["arch"])
  }

  @Test func mailWithNoAgentToReadItShowsTheRecipientRow() {
    let boxes = MacromailPresentation.mailboxes(
      [Self.mailbox("scopes/fx-isoscope", "isos", to: [nil])], conversations: [], root: Self.root)
    #expect(Self.lines(boxes) == ["isos 1", "  isos/(recipient) (receiver) 1 idle"])
  }

  @Test func theReceiverIsMarkedByTheEnvelopeNotAStarAndStillSpoken() throws {
    let boxes = MacromailPresentation.mailboxes(
      [
        Self.mailbox(
          "_common/fx-agents-arch", "arch", recipient: Self.archComms.stamp,
          to: [Self.archComms.stamp, Self.archOld.stamp])
      ],
      conversations: [Self.archComms, Self.archManager, Self.archOld], root: Self.root)
    let rows = try #require(boxes.first?.rows)
    let receiver = try #require(rows.first { $0.isReceiver })
    #expect(MacromailPresentation.recipientText(receiver) == "arch/comms", "no star")
    #expect(MacromailPresentation.receiverSymbol == "envelope", "the navigation's receiver envelope")
    #expect(MacromailPresentation.recipientLabel(receiver) == "arch/comms, receiver, 1 unread")
    let other = try #require(rows.first { $0.display.text == "arch/manager" })
    #expect(MacromailPresentation.recipientLabel(other) == "arch/manager")
    let idle = try #require(rows.first { $0.display.text == "arch/old" })
    #expect(MacromailPresentation.recipientLabel(idle) == "arch/old, not running, 1 unread")
  }

  @Test func mailboxesAreSortedByTitle() {
    let isos = Self.agent("2026-11-21-100000+1100", "engineer", live: true, location: "scopes/fx-isoscope")
    let boxes = MacromailPresentation.mailboxes(
      [
        Self.mailbox("scopes/fx-isoscope", "isos"),
        Self.mailbox("_common/fx-agents-arch", "arch"),
      ],
      conversations: [Self.archComms, isos], root: Self.root)
    #expect(boxes.map(\.title) == ["arch", "isos"])
  }
}

extension FakeHarness {
  /// The `type` of each request seen so far, in order.
  fileprivate var types: [String] {
    seen.map { Self.request($0.body).type }.filter { !$0.isEmpty }
  }
}
