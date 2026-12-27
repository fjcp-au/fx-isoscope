import Foundation
import MacroHarness
import MacsSharedCore
import Testing
import UserNotifications

@testable import FXIsoscope

/// Approve and Deny on an approval's notification (fx-macroharness 1.8.0's `decide`),
/// against a pretend harness (`FakeHarness`): the request sent, each refusal in the user's
/// words, no connection, which pairing a push names, and the categories' actions.
struct NotificationAnswerTests {
  private static let root = "/Users/me/fx-agents"
  private static let host = "3f9c1e0a5b7d2468"

  private static func payload(ask: String? = "1794481363814") -> PushPayload {
    var fx: [String: Any] = [
      "harness": ["root": root, "host": host], "session": "s3", "kind": "agent", "location": "ms",
    ]
    fx["ask"] = ask
    return PushPayload(userInfo: ["fx": fx, "aps": ["category": "approval"]])!
  }

  /// A fake that opens its stream and answers `decide` with `reply` (given the request).
  private static func fake(reply: @escaping @Sendable ([String: Any]) -> String) -> FakeHarness {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(9, resumed: false), FakeHarness.hello], stayOpen: true)
    ]
    fake.reply = { body in .init(status: 200, lines: [reply(FakeHarness.request(body).object)]) }
    return fake
  }

  private static func decided(_ request: [String: Any]) -> String {
    let decision = request["decision"] as? String ?? ""
    return #"{"type":"decided","req":"decide","session":"s3","ask":"1794481363814","decision":"\#(decision)"}"#
  }

  private static func refusal(_ message: String) -> @Sendable ([String: Any]) -> String {
    { _ in #"{"type":"error","req":"decide","session":"s3","message":"\#(message)"}"# }
  }

  private static func answer(
    _ decision: ApprovalDecision, _ fake: FakeHarness, payload: PushPayload = payload()
  ) async -> NotificationAnswer.Outcome {
    await NotificationAnswer.answer(
      decision, for: payload,
      candidates: [.init(baseURL: fake.baseURL, token: "tok")], session: fake.session)
  }

  // MARK: Answering

  @Test(arguments: ApprovalDecision.allCases)
  func anAnswerIsDecidedForExactlyThatAsk(decision: ApprovalDecision) async throws {
    let fake = Self.fake(reply: Self.decided)
    #expect(await Self.answer(decision, fake) == .decided)
    let post = try #require(fake.seen.first { $0.method == "POST" })
    #expect(post.query == "client=9")
    #expect(post.authorization == "Bearer tok")
    let request = FakeHarness.request(post.body).object
    #expect(request["type"] as? String == "decide")
    #expect(request["session"] as? String == "s3")
    #expect(request["ask"] as? String == "1794481363814")
    #expect(request["decision"] as? String == decision.rawValue)
    #expect(request["attach"] == nil, "no attach needed")
    #expect(fake.seen.contains { $0.method == "DELETE" && $0.query == "client=9" }, "it leaves")
  }

  @Test(arguments: [
    ("the approval 1794481363814 was already answered", "It was already answered."),
    (
      "the approval 1794481363814 is over: the session has asked again since",
      "The agent has asked again since: see its newer notification."
    ),
    ("no session s3", "The agent has stopped."),
    ("no approval 1794481363814 in this session", "That approval isn't the agent's any more."),
    ("this session asks for no approvals", "That agent asks for no approvals."),
  ])
  func aRefusalIsSaidInTheUsersWords(message: String, words: String) async {
    let fake = Self.fake(reply: Self.refusal(message))
    #expect(await Self.answer(.approve, fake) == .notAnswered(words))
  }

  @Test func noConnectionIsNotAnswered() async {
    let gone = NotificationAnswer.Candidate(
      baseURL: URL(string: "http://nobody-\(UUID().uuidString.prefix(8)).test:8123/")!, token: "tok")
    let outcome = await NotificationAnswer.answer(
      .deny, for: Self.payload(), candidates: [gone], session: FakeHarness().session)
    guard case .notAnswered(let why) = outcome else {
      Issue.record("expected not answered, got \(outcome)")
      return
    }
    #expect(why.contains("Can't find"))
  }

  @Test func aFailedConnectionTriesTheNextPairing() async {
    let fake = Self.fake(reply: Self.decided)
    let gone = NotificationAnswer.Candidate(
      baseURL: URL(string: "http://nobody-\(UUID().uuidString.prefix(8)).test:8123/")!, token: "tok")
    let outcome = await NotificationAnswer.answer(
      .approve, for: Self.payload(),
      candidates: [gone, .init(baseURL: fake.baseURL, token: "tok")], session: fake.session)
    #expect(outcome == .decided)
  }

  @Test func aRefusedTokenIsNotAnswered() async {
    let fake = FakeHarness()
    fake.streams = [.init(status: 401)]
    guard case .notAnswered(let why) = await Self.answer(.approve, fake) else {
      Issue.record("expected not answered")
      return
    }
    #expect(why.contains("pairing token"))
    #expect(!fake.seen.contains { $0.method == "POST" })
  }

  @Test func aPushWithNoAskOrNoPairingIsNotAnswered() async {
    let fake = Self.fake(reply: Self.decided)
    #expect(await Self.answer(.approve, fake, payload: Self.payload(ask: nil)) != .decided)
    let none = await NotificationAnswer.answer(.approve, for: Self.payload(), candidates: [])
    #expect(none == .notAnswered("This phone isn't paired with that window any more."))
    #expect(fake.seen.isEmpty)
  }

  // MARK: The push and its harness

  @Test func thePushNamesItsAsk() {
    #expect(Self.payload().ask == "1794481363814")
    #expect(Self.payload(ask: nil).ask == nil)
  }

  @Test func theCandidatesAreThePairingsOfThePushsHarnessWithATokenEach() {
    let mine = UUID()
    let otherRoot = UUID()
    let otherMac = UUID()
    let noToken = UUID()
    let url = URL(string: "http://home-mac.local:8123/")!
    func pairing(_ id: UUID, root: String, host: String) -> Pairing {
      var pairing = Pairing(id: id, baseURL: url, addedAt: .now)
      pairing.root = root
      pairing.anonymous = false
      pairing.host = HarnessHost(id: host, name: "air")
      return pairing
    }
    let pairings = [
      pairing(mine, root: Self.root, host: Self.host),
      pairing(otherRoot, root: "/elsewhere", host: Self.host),
      pairing(otherMac, root: Self.root, host: "another-mac"),
      pairing(noToken, root: Self.root, host: Self.host),
    ]
    let tokens = [mine: "a", otherRoot: "b", otherMac: "c"]
    #expect(
      NotificationAnswer.candidates(for: Self.payload(), pairings: pairings, tokens: tokens)
        == [.init(baseURL: url, token: "a")])
  }

  // MARK: The category

  @MainActor
  @Test func approveNeedsThePhoneUnlockedAndDenyDoesNot() throws {
    let category = try #require(PushCenter.categories.first { $0.identifier == "approval" })
    #expect(category.actions.map(\.identifier) == ["approve", "deny"])
    let approve = try #require(category.actions.first { $0.identifier == "approve" })
    let deny = try #require(category.actions.first { $0.identifier == "deny" })
    #expect(approve.options.contains(.authenticationRequired))
    #expect(!approve.options.contains(.foreground))
    #expect(!deny.options.contains(.authenticationRequired))
    #expect(!deny.options.contains(.foreground))
    #expect(approve.icon != nil)
    #expect(deny.icon != nil)
  }

  @MainActor
  @Test func aTimedApprovalAlsoOffersFiveMinutesBetweenApproveAndDeny() throws {
    #expect(
      Set(PushCenter.categories.map(\.identifier))
        == [
          "approval", "approval-timed", "question", "cold-resume", "yes-no-cancel", "limited",
          EmergencyPush.limitedEmergency, EmergencyPush.emergencyOver,
        ])
    let category = try #require(
      PushCenter.categories.first { $0.identifier == "approval-timed" })
    #expect(category.actions.map(\.identifier) == ["approve", "five-minutes", "deny"])
    let fiveMinutes = try #require(category.actions.first { $0.identifier == "five-minutes" })
    #expect(fiveMinutes.title == "Approve for 5 Minutes")
    #expect(fiveMinutes.options.contains(.authenticationRequired))
    #expect(!fiveMinutes.options.contains(.foreground))
    #expect(fiveMinutes.icon != nil)
    #expect(ApprovalDecision(action: fiveMinutes.identifier) == .fiveMinutes)
  }

  /// Every category of an ask tells the app of a dismissal (fx-scopekit 6.32.0's `dismiss`);
  /// a question's has no buttons of its own. A limit's and the emergency provider's aren't
  /// asks, so they have none.
  @MainActor
  @Test func everyCategoryReportsItsDismissalAndAQuestionHasNoButtons() throws {
    let notAsks: Set = ["limited", EmergencyPush.limitedEmergency, EmergencyPush.emergencyOver]
    for category in PushCenter.categories where !notAsks.contains(category.identifier) {
      #expect(category.options.contains(.customDismissAction), "\(category.identifier)")
    }
    let question = try #require(PushCenter.categories.first { $0.identifier == PushWire.questionCategory })
    #expect(question.actions.isEmpty)
  }

  // MARK: A gate with choices

  private static let choices = ApprovalChoices.decode(
    choices: [
      ["id": "send", "label": "Send"], ["id": "compact", "label": "Compact first"],
      ["id": "cancel", "label": "Cancel"],
    ], default: "send")

  @Test func onAGateWithChoicesApproveIsRefusedAndDenyIsItsCancel() throws {
    let choices = try #require(Self.choices)
    #expect(NotificationAnswer.route(.approve, choices: nil) == .plain)
    #expect(NotificationAnswer.route(.deny, choices: nil) == .plain)
    #expect(NotificationAnswer.route(.deny, choices: choices) == .choice("cancel"))
    for decision in [ApprovalDecision.approve, .fiveMinutes, .readPass] {
      guard case .refuse = NotificationAnswer.route(decision, choices: choices) else {
        Issue.record("\(decision) must not answer a gate with choices")
        continue
      }
    }
  }

  @Test func approveOnAGateWithChoicesSendsNothing() async {
    let fake = Self.fake(reply: Self.decided)
    let outcome = await NotificationAnswer.answer(
      .approve, for: Self.payload(), choices: Self.choices,
      candidates: [.init(baseURL: fake.baseURL, token: "tok")], session: fake.session)
    #expect(outcome == .notAnswered("It offers choices: open FXIsoscope to choose."))
    #expect(fake.seen.isEmpty, "never a y for Send")
  }

  @Test func denyOnAGateWithChoicesSendsItsCancelChoice() async throws {
    let fake = Self.fake(reply: Self.decided)
    let outcome = await NotificationAnswer.answer(
      .deny, for: Self.payload(), choices: Self.choices,
      candidates: [.init(baseURL: fake.baseURL, token: "tok")], session: fake.session)
    #expect(outcome == .decided)
    let post = try #require(fake.seen.first { $0.method == "POST" })
    let request = FakeHarness.request(post.body).object
    #expect(request["type"] as? String == "decide")
    #expect(request["ask"] as? String == "1794481363814")
    #expect(request["choice"] as? String == "cancel")
  }

  // MARK: Dismissing

  private static func dismissed(_ request: [String: Any]) -> String {
    let ask = request["ask"] as? String ?? ""
    return #"{"type":"dismissed","req":"dismiss","session":"s3","ask":"\#(ask)"}"#
  }

  @Test func aDismissalIsSentForThatAskWhereTheHarnessOffersIt() async throws {
    let fake = Self.fake(reply: Self.dismissed)
    let sent = await NotificationAnswer.dismiss(
      Self.payload(), candidates: [.init(baseURL: fake.baseURL, token: "tok", dismisses: true)],
      session: fake.session)
    #expect(sent)
    let post = try #require(fake.seen.first { $0.method == "POST" })
    let request = FakeHarness.request(post.body).object
    #expect(request["type"] as? String == "dismiss")
    #expect(request["session"] as? String == "s3")
    #expect(request["ask"] as? String == "1794481363814")
  }

  @Test func noDismissalWhereTheHarnessDoesntOfferItOrForAnEnd() async {
    let fake = Self.fake(reply: Self.dismissed)
    let older = await NotificationAnswer.dismiss(
      Self.payload(), candidates: [.init(baseURL: fake.baseURL, token: "tok")], session: fake.session)
    #expect(!older, "its last hello didn't offer dismiss")
    let end = PushPayload(
      userInfo: ["fx": ["harness": ["root": Self.root], "session": "s3", "ask": "1", "ended": true]])!
    let ended = await NotificationAnswer.dismiss(
      end, candidates: [.init(baseURL: fake.baseURL, token: "tok", dismisses: true)], session: fake.session)
    #expect(!ended)
    #expect(fake.seen.isEmpty)
  }

  @Test func heldMailIsDismissedAsHeld() {
    let mover = PushPayload(
      userInfo: ["fx": ["harness": ["root": Self.root], "session": "m1", "kind": "mover"]])!
    #expect(NotificationAnswer.dismissedAsk(mover) == "held")
    #expect(NotificationAnswer.dismissedAsk(Self.payload()) == "1794481363814")
    #expect(NotificationAnswer.dismissedAsk(Self.payload(ask: nil)) == nil, "an agent with nothing open")
  }

  @Test func aSwipeAwayIsADismissalAndATapIsNot() {
    let info: [AnyHashable: Any] = [
      "fx": ["harness": ["root": Self.root], "session": "s3", "kind": "agent", "ask": "17"]
    ]
    #expect(PushCenter.dismissed(action: UNNotificationDismissActionIdentifier, userInfo: info)?.ask == "17")
    #expect(PushCenter.dismissed(action: UNNotificationDefaultActionIdentifier, userInfo: info) == nil)
  }

  @Test func theCandidatesSayWhichOfferDismiss() {
    let id = UUID()
    let url = URL(string: "http://home-mac.local:8123/")!
    var pairing = Pairing(id: id, baseURL: url, addedAt: .now)
    pairing.root = Self.root
    pairing.anonymous = false
    pairing.features = ["dismiss", "unpause"]
    #expect(
      NotificationAnswer.candidates(for: Self.payload(), pairings: [pairing], tokens: [id: "a"])
        == [.init(baseURL: url, token: "a", dismisses: true)])
  }

  @Test func aRefusedFiveMinutesIsNotApprovedInTheHarnesssWords() async {
    let message =
      "the approval 1794481363814 opens no five-minute pass (a Chrome or read-pass approval): answer it another way"
    let fake = Self.fake(reply: Self.refusal(message))
    guard case .notAnswered(let why) = await Self.answer(.fiveMinutes, fake) else {
      Issue.record("expected not answered")
      return
    }
    #expect(!why.isEmpty)
    #expect(NotificationAnswer.title(.fiveMinutes) == "Not approved")
  }

  @Test func theFiveMinuteDecideLineIsTheProtocols() throws {
    let line = HarnessRequest.decide(
      session: "s3", ask: "17", decision: ApprovalDecision.fiveMinutes.harnessDecision
    ).wireLine(req: "d")
    let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    #expect(object["decision"] == "five-minutes")
  }

  @Test func theDecideLineIsTheProtocols() throws {
    let line = HarnessRequest.decide(
      session: "s3", ask: "17", decision: ApprovalDecision.deny.harnessDecision
    ).wireLine(req: "d")
    let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    #expect(object == ["type": "decide", "req": "d", "session": "s3", "ask": "17", "decision": "deny"])
  }
}
