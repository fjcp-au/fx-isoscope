import Foundation
import MacroHarness
import MacsRemoteAPI
import Testing
import UserNotifications

@testable import FXIsoscope

/// Phone notifications (fx-macroharness 1.2.0): the request lines, reading a push's `fx`,
/// matching its harness, which delivered ones are stale, and what each harness is told
/// (registering as it connects, turning one off, focus, a tap's screen).
@MainActor
struct PushTests {
  nonisolated private static let root = "/Users/me/fx-agents"
  nonisolated private static let host = "3f9c1e0a5b7d2468"

  private static func payload(_ fx: [String: Any], aps: [String: Any]? = nil) -> PushPayload? {
    var info: [AnyHashable: Any] = ["fx": fx]
    info["aps"] = aps
    return PushPayload(userInfo: info)
  }

  private static func ask(
    session: String = "s3", root: String? = PushTests.root, host: String? = PushTests.host,
    conversation: String? = "C1"
  ) -> PushPayload {
    var harness: [String: Any] = [:]
    if let root { harness["root"] = root } else { harness["anonymous"] = true }
    harness["host"] = host
    var fx: [String: Any] = ["harness": harness, "session": session, "kind": "agent", "location": "ms"]
    fx["conversation"] = conversation
    return payload(fx)!
  }

  // MARK: The wire

  @Test func theTokenIsHex() {
    #expect(PushWire.hex(Data([0x0a, 0xff, 0x00])) == "0aff00")
  }

  @Test func theEnvironmentFollowsTheEntitlement() {
    #expect(PushEnvironment(apsEnvironment: "development") == .sandbox)
    #expect(PushEnvironment(apsEnvironment: "production") == .production)
    #expect(PushEnvironment(apsEnvironment: nil) == .sandbox)
  }

  // MARK: The payload

  @Test func anAlertsFieldIsRead() throws {
    let line =
      #"{"aps":{"alert":{"body":"tabs needs your approval"},"sound":"default","badge":1,"thread-id":"/Users/me/Development/fx-agents"},"fx":{"harness":{"root":"/Users/me/Development/fx-agents","host":"3f9c1e0a5b7d2468"},"session":"s3","kind":"agent","location":"microagent/fx-microharness","conversation":"2026-11-05-100000+1100"}}"#
    let info = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let payload = try #require(PushPayload(userInfo: info))
    #expect(payload.root == "/Users/me/Development/fx-agents")
    #expect(payload.host == Self.host)
    #expect(!payload.anonymous)
    #expect(payload.session == "s3")
    #expect(payload.kind == "agent")
    #expect(payload.location == "microagent/fx-microharness")
    #expect(payload.conversation == "2026-11-05-100000+1100")
    #expect(!payload.ended)
    #expect(payload.badge == 1)
  }

  @Test func anEndAndAnAnonymousHarness() throws {
    let end = try #require(
      Self.payload(
        ["harness": ["anonymous": true], "session": "s2", "ended": true],
        aps: ["content-available": 1, "badge": 0]))
    #expect(end.anonymous)
    #expect(end.root == nil)
    #expect(end.ended)
    #expect(end.badge == 0)
  }

  @Test func otherNotificationsAreNotOurs() {
    #expect(PushPayload(userInfo: ["aps": ["badge": 1]]) == nil)
    #expect(Self.payload(["harness": ["root": "/r"]]) == nil)  // no session
    #expect(Self.payload(["harness": [:], "session": "s1"]) == nil)  // no root, not anonymous
  }

  @Test func aHarnessIsMatchedByRootAndMac() {
    let ask = Self.ask()
    #expect(ask.matches(root: Self.root, anonymous: false, host: Self.host))
    #expect(ask.matches(root: Self.root, anonymous: false, host: nil))  // an older harness
    #expect(!ask.matches(root: Self.root, anonymous: false, host: "another-mac"))
    #expect(!ask.matches(root: "/elsewhere", anonymous: false, host: Self.host))
    #expect(!ask.matches(root: nil, anonymous: true, host: Self.host))
    let anonymous = Self.ask(root: nil)
    #expect(anonymous.matches(root: nil, anonymous: true, host: Self.host))
    #expect(!anonymous.matches(root: Self.root, anonymous: false, host: Self.host))
  }

  @Test func anEndTakesAwayItsSessionsNotificationsOnly() {
    let ask = Self.ask()
    #expect(ask.isSameSession(as: Self.ask()))
    #expect(!ask.isSameSession(as: Self.ask(session: "s4")))
    #expect(!ask.isSameSession(as: Self.ask(root: "/elsewhere")))
  }

  @Test func tidyingTakesOnlyThoseKnownToHaveEnded() {
    let delivered = [
      (id: "a", payload: Self.ask(session: "s1")),
      (id: "b", payload: Self.ask(session: "s2")),
      (id: "c", payload: Self.ask(session: "s3")),
    ]
    let stale = PushTidy.stale(delivered) { payload in
      switch payload.session {
      case "s1": true  // still asking
      case "s2": false  // answered
      default: nil  // can't say yet
      }
    }
    #expect(stale == ["b"])
  }

  /// An end alert (`ended-alert`, fx-scopekit 6.32.0) is never shown in the foreground and
  /// is always tidied away; an ask still shows.
  @Test func anEndAlertIsQuietInTheForegroundAndAlwaysTidied() {
    let end: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "session": "s2", "ended": true]]
    #expect(PushCenter.presentation(userInfo: end) == [])
    let ask: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "session": "s1", "kind": "agent"]]
    #expect(PushCenter.presentation(userInfo: ask) == [.banner, .list, .sound, .badge])
    let stale = PushTidy.stale([(id: "e", payload: PushPayload(userInfo: end)!), (id: "a", payload: Self.ask())]) { _ in
      true
    }
    #expect(stale == ["e"])
    #expect(PushCenter.tapped(action: UNNotificationDefaultActionIdentifier, userInfo: end) == nil, "opens nothing")
  }

  // MARK: Nanoagent answers' notifications (arch isos-5)

  /// Never while the app is in front; else at once ("All"), after the grace ("Only in the
  /// Background", which the return to the front withdraws), or not at all ("None").
  @Test func anAnswersNotificationFollowsTheSetting() {
    for setting in NanoNotificationSetting.allCases {
      #expect(NanoNotifier.delivery(setting, inFront: true) == nil, "\(setting) in front")
    }
    #expect(NanoNotifier.delivery(.all, inFront: false) == .now)
    #expect(NanoNotifier.delivery(.background, inFront: false) == .after(NanoNotifier.grace))
    #expect(NanoNotifier.delivery(.off, inFront: false) == nil)
    #expect(NanoNotifier.grace >= 5, "longer than a trip to Working Copy")
  }

  @Test func theSettingIsAllUntilChosenAndIsKept() throws {
    let suite = "PushTests.nano.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(NanoNotificationSetting.current(defaults) == .all, "today's behaviour by default")
    defaults.set(NanoNotificationSetting.background.rawValue, forKey: NanoNotificationSetting.key)
    #expect(NanoNotificationSetting.current(defaults) == .background)
    defaults.set(NanoNotificationSetting.off.rawValue, forKey: NanoNotificationSetting.key)
    #expect(NanoNotificationSetting.current(defaults) == .off)
    defaults.set("sometimes", forKey: NanoNotificationSetting.key)
    #expect(NanoNotificationSetting.current(defaults) == .all, "an unknown one falls back")
    #expect(NanoNotificationSetting.allCases.map(\.title) == ["All", "Only in the Background", "None"])
  }

  /// In front, an answer's notification shows under "All" only; a harness's ask always
  /// shows and an end alert never does, whatever the setting.
  @Test func theSettingNeverTouchesAHarnesssPush() {
    let nano: [AnyHashable: Any] = ["nano": "conversation-1"]
    let ask: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "session": "s1", "kind": "agent"]]
    let end: [AnyHashable: Any] = ["fx": ["harness": ["root": Self.root], "session": "s2", "ended": true]]
    let shown: UNNotificationPresentationOptions = [.banner, .list, .sound, .badge]
    #expect(PushCenter.presentation(userInfo: nano, nano: .all) == shown)
    #expect(PushCenter.presentation(userInfo: nano, nano: .background) == [])
    #expect(PushCenter.presentation(userInfo: nano, nano: .off) == [])
    for setting in NanoNotificationSetting.allCases {
      #expect(PushCenter.presentation(userInfo: ask, nano: setting) == shown, "an ask under \(setting)")
      #expect(PushCenter.presentation(userInfo: end, nano: setting) == [], "an end alert under \(setting)")
    }
  }

  /// The settings file's `phone_agents.notify` (isos-3 step 2, which replaced the picker) names
  /// every choice, and takes only those.
  @Test func theSettingsFileSaysWhatEachChoiceMeans() {
    let key = PhoneSettingKey.nanoNotify
    for setting in NanoNotificationSetting.allCases {
      #expect(key.meaning.contains(setting.rawValue))
      #expect(key.value(from: setting.rawValue.uppercased()) == .success(.string(setting.rawValue)))
    }
    #expect((try? key.value(from: "sometimes").get()) == nil)
  }

  @Test func anEmptyDeliveredListSetsTheBadgeToZero() {
    let none = PushTidy.outcome([], asking: { _ in nil }, waiting: nil)
    #expect(none.remove.isEmpty)
    #expect(none.badge == 0, "a badge a lost push left behind goes")
    let nothingWaits = PushTidy.outcome([], asking: { _ in nil }, waiting: 0)
    #expect(nothingWaits.badge == 0)
  }

  @Test func theBadgeIsWhatWaitsWhenKnownElseWhatsDeliveredAndLeft() {
    let delivered = [
      (id: "a", payload: Self.ask(session: "s1")),
      (id: "b", payload: Self.ask(session: "s2")),
      (id: "c", payload: Self.ask(session: "s3")),
    ]
    let ended: (PushPayload) -> Bool? = { $0.session == "s2" ? false : nil }
    let unknown = PushTidy.outcome(delivered, asking: ended, waiting: nil)
    #expect(unknown.remove == ["b"])
    #expect(unknown.badge == 2, "the notifications left")
    let known = PushTidy.outcome(delivered, asking: ended, waiting: 5)
    #expect(known.remove == ["b"])
    #expect(known.badge == 5, "what really waits, mail included")
    #expect(PushTidy.outcome([], asking: { _ in nil }, waiting: -1).badge == 0, "never below 0")
  }

  @Test func noHarnessMeansNothingWaits() {
    let state = AppState(defaults: defaults, tokens: tokens, demo: nil)
    #expect(state.settledAttentionCount == 0)
  }

  @Test func aNoteIsReportedOnlyToItsHarnessWhenItCanTakeIt() async {
    let none = AppState(defaults: defaults, tokens: tokens, demo: nil)
    #expect(!none.reportNotAnswered(Self.ask(session: "s1"), title: "t", body: "b"), "no harness")
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    #expect(
      !state.reportNotAnswered(Self.ask(session: "s1", root: "/elsewhere"), title: "t", body: "b"),
      "another harness's push")
    #expect(
      !state.reportNotAnswered(Self.ask(session: "s1"), title: "t", body: "b"),
      "a harness with no audit session")
    harness.suspend()
    #expect(!state.reportNotAnswered(Self.ask(session: "s1"), title: "t", body: "b"), "not connected")
    #expect(!sent(fake, "input").contains { ($0["payload"] as? NSDictionary)?["type"] as? String == "audit-notified" })
  }

  // MARK: The harness

  private let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
  private let tokens = MemoryTokens()

  /// A harness online, listing s1 (asking for approval, on C1), s2 (idle, on C2) and s3 (an
  /// agent whose summary names no conversation yet); its `conversations` list has C3 on s3
  /// and C4 on s2.
  private func online(_ fake: FakeHarness) async -> (AppState, HarnessConnection) {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      switch type {
      case "list":
        return .init(
          status: 200,
          lines: [
            #"{"type":"sessions","req":"\#(req)","sessions":[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"approval","conversation":"C1"}},{"session":"s2","kind":"agent","location":"ms","watchers":1,"summary":{"state":"idle","conversation":"C2"}},{"session":"s3","kind":"agent","location":"ms","watchers":0,"summary":{"state":"idle"}},{"session":"s5","kind":"terminal","location":"ms","watchers":0},{"session":"s6","kind":"mover","location":".","watchers":1,"summary":{"held":1}}]}"#
          ])
      case "push-register": return .init(status: 200, lines: [#"{"type":"push-registered","req":"\#(req)"}"#])
      case "push-unregister": return .init(status: 200, lines: [#"{"type":"push-unregistered","req":"\#(req)"}"#])
      case "focus": return .init(status: 200, lines: [#"{"type":"focused","req":"\#(req)"}"#])
      case "conversations":
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversations","req":"\#(req)","items":[{"location":"ms","id":"C3-x","stamp":"C3","short":"x","active_elsewhere":false,"session":"s3"},{"location":"ms","id":"C4","stamp":"C4","short":"y","active_elsewhere":false,"session":"s2"}]}"#
          ])
      default: return .init(status: 400, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    let state = AppState(
      defaults: defaults, tokens: tokens, 
      harnessSession: fake.session, probe: { _ in .harness }, demo: nil)
    let harness = state.pairHarness(PairingLink(string: fake.baseURL.absoluteString + "?t=tok")!)
    _ = await eventually { harness.status == .online && harness.listedSinceOpen }
    return (state, harness)
  }

  private func sent(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func theWaitingCountIsKnownOnlyOnceEveryHarnessHasListed() async {
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    #expect(state.settledAttentionCount == 1, "s1 asks for approval")
    harness.suspend()
    #expect(state.settledAttentionCount == nil, "not connected: the count would be short")
  }

  @Test func theTokenIsRegisteredAndEachConnectRegistersItAgain() async {
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    #expect(sent(fake, "push-register").isEmpty)  // no token yet
    state.pushChanged(token: "ab12", allowed: true)
    #expect(await eventually { sent(fake, "push-register").count == 1 })
    let first = sent(fake, "push-register").first
    #expect(first?["token"] as? String == "ab12")
    #expect(first?["environment"] as? String == "sandbox")
    #expect(first?["features"] as? [String] == ["ended-alert"], "asks for end alerts")
    harness.suspend()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: true), FakeHarness.hello],
        stayOpen: true)
    ]
    harness.connect()
    #expect(await eventually { sent(fake, "push-register").count == 2 })
  }

  @Test func turningAHarnessOffUnregistersAndIsKept() async {
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    state.pushChanged(token: "ab12", allowed: true)
    state.setNotifications(false, for: harness)
    #expect(await eventually { sent(fake, "push-unregister").count == 1 })
    #expect(!state.notificationsOn(harness))
    #expect(PairingStore(defaults: defaults).load().first?.notificationsOff == true)
    state.setNotifications(true, for: harness)
    #expect(await eventually { sent(fake, "push-register").count == 2 })
  }

  @Test func notAllowedByTheSystemUnregisters() async {
    let fake = FakeHarness()
    let (state, _) = await online(fake)
    state.pushChanged(token: "ab12", allowed: false)
    #expect(await eventually { sent(fake, "push-unregister").count == 1 })
    #expect(sent(fake, "push-register").isEmpty)
  }

  @Test func forgettingAHarnessUnregisters() async {
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    state.pushChanged(token: "ab12", allowed: true)
    #expect(await eventually { sent(fake, "push-register").count == 1 })
    state.forget(harness)
    #expect(await eventually { sent(fake, "push-unregister").count == 1 })
  }

  @Test func focusFollowsTheScreenAndComesBackWithTheStream() async {
    let fake = FakeHarness()
    let (_, harness) = await online(fake)
    harness.focus(on: "s1")
    #expect(await eventually { sent(fake, "focus").count == 1 })
    #expect(sent(fake, "focus").last?["session"] as? String == "s1")
    // The next screen took it before this one went: it stays.
    harness.focus(on: "s2")
    harness.unfocus("s1")
    #expect(await eventually { sent(fake, "focus").count == 2 })
    #expect(sent(fake, "focus").last?["session"] as? String == "s2")
    // Leaving the front clears the claim (115258); the stream's reopening sends it again.
    harness.suspend()
    #expect(await eventually { sent(fake, "focus").count == 3 })
    #expect(sent(fake, "focus").last?["session"] == nil)
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: true), FakeHarness.hello],
        stayOpen: true)
    ]
    harness.connect()
    #expect(await eventually { sent(fake, "focus").count == 4 })
    #expect(sent(fake, "focus").last?["session"] as? String == "s2")
    harness.unfocus("s2")
    #expect(await eventually { sent(fake, "focus").count == 5 })
    #expect(sent(fake, "focus").last?["session"] == nil)
  }

  /// Item 115258: the app in the background or the phone locked claims no screen.
  @Test func leavingTheFrontClearsTheFocus() async {
    let fake = FakeHarness()
    let (_, harness) = await online(fake)
    harness.focus(on: "s1")
    #expect(await eventually { sent(fake, "focus").count == 1 })
    harness.suspend()
    #expect(await eventually { sent(fake, "focus").count == 2 })
    #expect(sent(fake, "focus").last?["session"] == nil)
  }

  @Test func aTapFindsItsHarnessAndScreen() async {
    let fake = FakeHarness()
    let (state, harness) = await online(fake)
    // The fake's hello names the root and no Mac, as an older harness.
    #expect(state.harness(for: Self.ask(session: "s1")) === harness)
    #expect(state.harness(for: Self.ask(root: "/elsewhere")) == nil)
    #expect(
      state.tapRoute(Self.ask(session: "s1"), on: harness)
        == .agent(HarnessSessionRef(pairingID: harness.id, session: "s1")))
    // A terminal has no screen of its own on the phone: the window's list.
    #expect(state.tapRoute(Self.ask(session: "s5", conversation: nil), on: harness) == nil)
    // A held message's push (the mover names no conversation): the Macromail screen.
    #expect(
      state.tapRoute(Self.ask(session: "s6", conversation: nil), on: harness)
        == .macromail(HarnessMacromailRef(pairingID: harness.id)))
    // The session is gone, but its conversation runs on in another (arch → isos
    // 20261121083341): that one's screen, by the conversation.
    let s1 = DetailRoute.agent(HarnessSessionRef(pairingID: harness.id, session: "s1"))
    #expect(state.tapRoute(Self.ask(session: "s9"), on: harness) == s1)
    // The id names another session now (the harness restarted and numbered from s1
    // again): the conversation's own session, never the wrong screen.
    #expect(state.tapRoute(Self.ask(session: "s5", conversation: "C1"), on: harness) == s1)
    #expect(state.tapRoute(Self.ask(session: "s2", conversation: "C1"), on: harness) == s1)
    // No session runs the conversation: the window's list.
    #expect(state.tapRoute(Self.ask(session: "s1", conversation: "C9"), on: harness) == nil)
    #expect(state.tapRoute(Self.ask(session: "s9", conversation: "C9"), on: harness) == nil)
    // The conversations list names the session when no summary does yet; never one whose
    // summary names another conversation.
    #expect(await harness.conversations.refresh())
    let s3 = DetailRoute.agent(HarnessSessionRef(pairingID: harness.id, session: "s3"))
    #expect(state.tapRoute(Self.ask(session: "s9", conversation: "C3"), on: harness) == s3)
    #expect(state.tapRoute(Self.ask(session: "s9", conversation: "C3-x"), on: harness) == s3)
    #expect(state.tapRoute(Self.ask(session: "s9", conversation: "C4"), on: harness) == nil)
  }

  @Test func aHarnessIsFoundByWhatItsPairingKeptBeforeItAnswers() async {
    let fake = FakeHarness()
    let (_, harness) = await online(fake)
    #expect(harness.pairing.root == Self.root)
    #expect(harness.pairing.anonymous == false)
    harness.suspend()
    let again = AppState(
      defaults: defaults, tokens: tokens, 
      harnessSession: FakeHarness().session, probe: { _ in .harness }, demo: nil)
    #expect(again.harness(for: Self.ask())?.id == harness.id)
  }

  @Test func whetherADeliveredAskStillAsks() async {
    let fake = FakeHarness()
    let (state, _) = await online(fake)
    #expect(state.stillAsking(Self.ask(session: "s1")) == true)
    #expect(state.stillAsking(Self.ask(session: "s2", conversation: "C2")) == false)  // answered
    #expect(state.stillAsking(Self.ask(session: "s9")) == true)  // gone, but C1 asks in s1
    #expect(state.stillAsking(Self.ask(session: "s9", conversation: "C2")) == false)  // C2 is answered
    #expect(state.stillAsking(Self.ask(session: "s1", conversation: "C9")) == false)  // runs nowhere
    #expect(state.stillAsking(Self.ask(root: "/elsewhere")) == nil)  // not this phone's
  }

  /// 20261120100823: a scratch agent's tap, with no scratch window shared, shows on the Mac's
  /// Scratch card (where its row is), not the window that backs it.
  @Test func aScratchAgentsTapShowsOnTheScratchCard() {
    let window = UUID()
    let card = UUID()
    let scratch: Set<String> = ["/Users/me/Scratch/s-1"]
    // A scratch agent, no scratch window shared: the card.
    #expect(
      AppState.tapWindowID(
        location: "/Users/me/Scratch/s-1", scratchLocations: scratch, window: window, scratchEntry: card)
        == card)
    // The scratch window is shared (no card): its harness's window.
    #expect(
      AppState.tapWindowID(
        location: "/Users/me/Scratch/s-1", scratchLocations: scratch, window: window, scratchEntry: nil)
        == window)
    // Not a scratch agent, or no location: its window.
    #expect(
      AppState.tapWindowID(
        location: "tools/x", scratchLocations: scratch, window: window, scratchEntry: card) == window)
    #expect(
      AppState.tapWindowID(location: nil, scratchLocations: scratch, window: window, scratchEntry: card)
        == window)
  }
}

/// A tap on a notification (arch → isos 20261112032527): the system's completion handlers
/// are called on the main thread, from wherever the system calls the delegate (the
/// `async` forms called them from a background thread, and UIKit aborted the app).
struct PushTapTests {
  private let userInfo: [AnyHashable: Any] = [
    "fx": ["harness": ["root": "/r"], "session": "s3", "kind": "agent", "location": "ms"]
  ]

  @Test func aTapOpensItsPayload() {
    let payload = PushCenter.tapped(action: UNNotificationDefaultActionIdentifier, userInfo: userInfo)
    #expect(payload?.session == "s3")
    #expect(payload?.root == "/r")
  }

  @Test func aDismissalOpensNothing() {
    #expect(PushCenter.tapped(action: UNNotificationDismissActionIdentifier, userInfo: userInfo) == nil)
  }

  /// An alert or crash push (fx-macroharness's surfacing) names no session, only the audit
  /// entry it is about: its tap still opens, at that entry.
  @Test func anAlertPushOpensAtItsAuditEntry() {
    let alert: [AnyHashable: Any] = [
      "fx": ["harness": ["root": "/r"], "audit": ["seq": 42, "what": "alert"]]
    ]
    let payload = PushCenter.tapped(action: UNNotificationDefaultActionIdentifier, userInfo: alert)
    #expect(payload?.auditSeq == 42)
    #expect(payload?.root == "/r")
    #expect(payload?.session == "")
    #expect(PushPayload(userInfo: alert) == nil, "never tidied as a session's ask")
    #expect(PushCenter.tapped(action: UNNotificationDefaultActionIdentifier, userInfo: userInfo)?.auditSeq == nil)
  }

  @Test func theHandlerIsCalledOnTheMainThreadFromABackgroundOne() async {
    let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      DispatchQueue.global().async {
        PushCenter.onMain({ continuation.resume(returning: Thread.isMainThread) }) { done in done() }
      }
    }
    #expect(onMain)
  }

  @Test @MainActor func andAtOnceFromTheMainThread() {
    var called = false
    PushCenter.onMain({ called = Thread.isMainThread }) { done in done() }
    #expect(called)
  }
}
