import Foundation
import MacroHarness
import MacsSharedCore
import Testing
import UserNotifications

@testable import FXIsoscope

/// The usage-limit and cold-resume pushes (isos-5 part 2; fx-macroharness 1.141.0, scopekit
/// 7.5.0): their categories, a push with no session, the cold-resume buttons' `decide` with
/// `choice` for every gate (and nothing without the gate's choices), and Try now.
struct LimitsPushTests {
  private static let root = "/Users/me/fx-agents"
  private static var choices: [[String: Any]] {
    [
    ["id": "send", "label": "Send"], ["id": "compact", "label": "Compact first"],
    ["id": "clear", "label": "Clear context"], ["id": "cancel", "label": "Cancel"],
    ]
  }

  /// A gathered cold-resume push: no `fx.session`, every gate in `fx.gates`.
  private static func gathered(choices: [[String: Any]]? = choices) -> HarnessLimitsPush {
    var fx: [String: Any] = [
      "harness": ["root": root],
      "gates": [["session": "s3", "ask": "a-1"], ["session": "s4", "ask": "a-2"]],
    ]
    fx["choices"] = choices
    fx["default"] = "send"
    return HarnessLimitsPush(fx: fx)
  }

  private static func limited(tryNow: Bool = true, ended: Bool = false) -> HarnessLimitsPush {
    HarnessLimitsPush(fx: [
      "harness": ["root": root], "limit": ["kind": "session", "resets_at": 1_795_000_000],
      "try_now": tryNow, "ended": ended,
      "agents": [
        ["session": "s3", "microspace": "tools/a", "stamp": "2026-11-26-101010+1100"],
        ["session": "s4", "microspace": ".", "stamp": "2026-11-26-111111+1100"],
      ],
    ])
  }

  /// A fake that opens its stream and answers each request with `reply`.
  private static func fake(
    reply: @escaping @Sendable (_ req: String, _ type: String, _ request: [String: Any]) -> FakeHarness.Response
  ) -> FakeHarness {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(9, resumed: false), FakeHarness.hello], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      return reply(req, type, object)
    }
    return fake
  }

  /// Takes every `decide`, echoing its gate; starts a resume session `s8`; takes every input.
  private static func harness() -> FakeHarness {
    fake { req, type, request in
      switch type {
      case "decide":
        let session = request["session"] as? String ?? ""
        let ask = request["ask"] as? String ?? ""
        return .init(
          status: 200,
          lines: [#"{"type":"decided","req":"\#(req)","session":"\#(session)","ask":"\#(ask)","decision":"approve"}"#])
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s8","kind":"resume","location":"."}"#])
      case "input": return .init(status: 204)
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
  }

  private static func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.filter { $0.method == "POST" }.map { FakeHarness.request($0.body) }
      .filter { $0.type == type }.map(\.object)
  }

  private static func candidates(_ fake: FakeHarness) -> [NotificationAnswer.Candidate] {
    [.init(baseURL: fake.baseURL, token: "tok")]
  }

  // MARK: Categories

  @MainActor
  @Test func theColdResumeCategoryOffersCompactSendAndNotNowAndReportsItsDismissal() throws {
    let category = try #require(PushCenter.categories.first { $0.identifier == "cold-resume" })
    #expect(category.actions.map(\.identifier) == ["cold-resume-compact", "cold-resume-send", "cold-resume-cancel"])
    #expect(category.actions.map(\.title) == ["Compact first", "Send", "Not now"])
    #expect(category.options.contains(.customDismissAction))
    let options = category.actions.map(\.options)
    #expect(options[0].contains(.authenticationRequired))
    #expect(options[1].contains(.authenticationRequired))
    #expect(!options[2].contains(.authenticationRequired), "Not now from the lock screen")
  }

  @MainActor
  @Test func theYesNoCancelCategoryOffersYesNoAndCancelAndReportsItsDismissal() throws {
    let category = try #require(PushCenter.categories.first { $0.identifier == "yes-no-cancel" })
    #expect(
      category.actions.map(\.identifier)
        == ["yes-no-cancel-yes", "yes-no-cancel-no", "yes-no-cancel-cancel"])
    #expect(category.actions.map(\.title) == ["Yes", "No", "Cancel"])
    #expect(category.options.contains(.customDismissAction))
    let options = category.actions.map(\.options)
    #expect(options[0].contains(.authenticationRequired))
    #expect(options[1].contains(.authenticationRequired))
    #expect(!options[2].contains(.authenticationRequired), "Cancel from the lock screen")
  }

  @MainActor
  @Test func theLimitedCategoryOffersTryNowBehindTheLock() throws {
    let category = try #require(PushCenter.categories.first { $0.identifier == "limited" })
    #expect(category.actions.map(\.identifier) == ["limited-try-now"])
    #expect(category.actions.map(\.title) == ["Try now"])
    #expect(category.actions.first?.options.contains(.authenticationRequired) == true)
    #expect(!category.options.contains(.customDismissAction))
  }

  // MARK: A push with no session

  @Test func aLiftedLimitWithNoSessionIsQuietInTheForeground() {
    let ended: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "ended": true]]
    #expect(PushCenter.presentation(userInfo: ended) == [])
    let limited: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "try_now": true]]
    #expect(PushCenter.presentation(userInfo: limited) == [.banner, .list, .sound, .badge])
  }

  @Test func aSessionlessPushStillNamesItsHarness() throws {
    let userInfo: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root, "host": "3f9c"]]]
    #expect(PushPayload(userInfo: userInfo) == nil, "an ask's push names its session")
    let payload = try #require(PushPayload(harnessOf: userInfo))
    #expect(payload.root == Self.root)
    #expect(payload.host == "3f9c")
    #expect(payload.session.isEmpty)
  }

  // MARK: Cold-resume buttons

  @Test func aButtonIsRefusedWithoutTheGatesChoicesOrAGate() {
    #expect(LimitsPushAnswer.refusal(.send, push: Self.gathered()) == nil)
    #expect(LimitsPushAnswer.refusal(.notNow, push: Self.gathered()) == nil)
    #expect(LimitsPushAnswer.refusal(.tryNow, push: Self.gathered()) == "That button isn't a choice.")
    #expect(
      LimitsPushAnswer.refusal(.send, push: Self.gathered(choices: nil)) == "Open FXIsoscope to choose.",
      "an older harness would take choice as approve")
    #expect(
      LimitsPushAnswer.refusal(.compact, push: Self.gathered(choices: [["id": "send", "label": "Send"]]))
        == "The approval doesn't offer Compact first.")
    let gateless = HarnessLimitsPush(fx: ["choices": Self.choices])
    #expect(LimitsPushAnswer.refusal(.send, push: gateless) == "The notification didn't say which approval it was.")
  }

  @Test(arguments: [HarnessPushAction.compact, .send, .notNow])
  func aButtonAnswersEveryGateWithItsChoice(action: HarnessPushAction) async throws {
    let fake = Self.harness()
    let outcome = await LimitsPushAnswer.answer(
      action, push: Self.gathered(), candidates: Self.candidates(fake), session: fake.session)
    #expect(outcome == .decided)
    let decides = Self.requests(fake, "decide")
    #expect(decides.map { $0["session"] as? String } == ["s3", "s4"])
    #expect(decides.map { $0["ask"] as? String } == ["a-1", "a-2"])
    #expect(decides.allSatisfy { $0["choice"] as? String == action.choiceID })
  }

  @Test func notNowAnswersCancel() {
    #expect(HarnessPushAction.notNow.choiceID == ApprovalChoices.cancel)
  }

  @Test func aButtonWithoutTheGatesChoicesSendsNothing() async {
    let fake = Self.harness()
    let outcome = await LimitsPushAnswer.answer(
      .send, push: Self.gathered(choices: nil), candidates: Self.candidates(fake), session: fake.session)
    #expect(outcome == .notAnswered("Open FXIsoscope to choose."))
    #expect(fake.seen.isEmpty)
  }

  @Test func noPairingIsSaid() async {
    let outcome = await LimitsPushAnswer.answer(.send, push: Self.gathered(), candidates: [])
    #expect(outcome == .notAnswered("This phone isn't paired with that window any more."))
  }

  @Test func theGatesOutcomesReadAsOne() {
    let taken = HarnessDecideOutcome.decided(.approve)
    #expect(LimitsPushAnswer.outcome([taken, taken], of: 2) == .decided)
    #expect(LimitsPushAnswer.outcome([taken], of: 1) == .decided)
    guard case .notAnswered(let some) = LimitsPushAnswer.outcome([taken], of: 2) else {
      Issue.record("a gate not sent isn't decided")
      return
    }
    #expect(some.hasPrefix("1 of 2 weren't answered."), "\(some)")
    guard case .notAnswered(let one) = LimitsPushAnswer.outcome([], of: 1) else {
      Issue.record("nothing sent isn't decided")
      return
    }
    #expect(!one.contains(" of "))
  }

  // MARK: Try now

  @Test func tryNowStartsTheResumeSessionAndGoesForEachAgent() async throws {
    let fake = Self.harness()
    let outcome = await LimitsPushAnswer.tryNow(
      push: Self.limited(), candidates: Self.candidates(fake), session: fake.session)
    #expect(outcome == .decided)
    let start = try #require(Self.requests(fake, "start").first)
    #expect(start["kind"] as? String == "resume")
    let inputs = Self.requests(fake, "input")
    #expect(inputs.count == 2)
    #expect(inputs.allSatisfy { $0["session"] as? String == "s8" })
    // The payload goes as an object; the two inputs may arrive in either order.
    let payloads = inputs.compactMap { $0["payload"] as? [String: Any] }
    #expect(payloads.allSatisfy { $0["type"] as? String == "resume-go" })
    #expect(
      Set(payloads.map { "\($0["microspace"] as? String ?? "")|\($0["stamp"] as? String ?? "")" })
        == ["tools/a|2026-11-26-101010+1100", ".|2026-11-26-111111+1100"])
  }

  @Test func tryNowSendsNothingWhenItIsntOffered() async {
    let fake = Self.harness()
    let off = await LimitsPushAnswer.tryNow(
      push: Self.limited(tryNow: false), candidates: Self.candidates(fake), session: fake.session)
    #expect(off == .notAnswered("There's nothing to try now."))
    let lifted = await LimitsPushAnswer.tryNow(
      push: Self.limited(ended: true), candidates: Self.candidates(fake), session: fake.session)
    #expect(lifted == .notAnswered("The limit has lifted already."))
    #expect(fake.seen.isEmpty)
  }

  @Test func aRefusedStartIsSaid() async {
    let fake = Self.fake { req, _, _ in
      .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"resume is off"}"#])
    }
    let outcome = await LimitsPushAnswer.tryNow(
      push: Self.limited(), candidates: Self.candidates(fake), session: fake.session)
    guard case .notAnswered(let why) = outcome else {
      Issue.record("a refused start isn't tried")
      return
    }
    #expect(why.contains("resume is off"), "\(why)")
    #expect(Self.requests(fake, "input").isEmpty)
  }

  @Test func theQuietNoteSaysWhatWasntDone() {
    #expect(LimitsPushAnswer.title(.tryNow) == "Not tried")
    #expect(LimitsPushAnswer.title(.send) == "Not answered")
  }
}
