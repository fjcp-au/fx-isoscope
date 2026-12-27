import CarPlay
import FXLog
import MacroHarness
import MacsSharedCore
import Observation
import UIKit
import UserNotifications

/// Phone notifications, the system's side: permission, this phone's APNs token, a tap on
/// a notification, and taking delivered ones away when their ask has ended. One for the
/// app (the system's delegate outlives a demo reset's new `AppState`); `AppState` tells
/// the harnesses (`HarnessConnection+Push`), `RootView` opens a tap.
@MainActor
@Observable
final class PushCenter: NSObject {
  static let shared = PushCenter()

  /// This phone's APNs token, as hex; the last one is kept, so a harness can still be
  /// told to stop when notifications are turned off before a new one arrives.
  private(set) var token: String?
  /// What the system allows: alerts, sounds and badges once the user says yes.
  private(set) var authorization: UNAuthorizationStatus = .notDetermined
  /// A notification tapped, until the root opens it.
  var pendingTap: PushPayload?
  /// A nanoagent's "answer finished" notification tapped (its conversation's id), until
  /// the root opens it. Local, so it has no `PushPayload`.
  var pendingNano: String?

  @ObservationIgnored private let defaults = UserDefaults.standard
  /// The app's state, set by the root as it appears (a demo reset makes a new one): where
  /// a "couldn't answer" note is reported to the audit trail.
  @ObservationIgnored weak var state: AppState?
  static let tokenKey = "pushToken"

  override private init() {
    super.init()
    token = defaults.string(forKey: Self.tokenKey)
  }

  /// Whether pushes can show: allowed, provisionally or for good.
  var allowed: Bool {
    switch authorization {
    case .authorized, .provisional, .ephemeral: true
    default: false
    }
  }

  private var center: UNUserNotificationCenter { .current() }

  /// What the system allows now, and (if it allows them) a fresh token: Apple may change
  /// it, so it's asked for every launch.
  func refresh() async {
    authorization = await center.notificationSettings().authorizationStatus
    // Again at every refresh, not only at launch: the phone's Approve and Deny are these
    // (arch backlog 20261121232435), and registering is idempotent.
    center.setNotificationCategories(Self.categories)
    if allowed { UIApplication.shared.registerForRemoteNotifications() }
  }

  /// Asks for alerts, sounds and badges, the first time only (the system asks once; after
  /// that only the Settings app can change it).
  func requestPermission() async {
    await refresh()
    guard authorization == .notDetermined else { return }
    _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    await refresh()
  }

  func tokenArrived(_ data: Data) {
    let hex = PushWire.hex(data)
    guard hex != token else { return }
    token = hex
    defaults.set(hex, forKey: Self.tokenKey)
  }

  // MARK: Answering

  /// The approval categories: `approval` has Approve and Deny; `approval-timed` (an
  /// approval that offers the five-minute pass) has Approve, Approve for 5 Minutes and
  /// Deny. Both approvals need the phone unlocked, Deny works from the lock screen; none
  /// brings the app to the front (12 Nov). On the phone they show when the
  /// notification is pressed and held (or swiped left and View on the lock screen), with an
  /// icon each (1.137.0); on the watch, under it. Registered before the harness sends
  /// `approval-timed` (its setting is off until this build is installed), so a phone never
  /// gets a category it has no actions for. `question` (a question, Macromail's held mail)
  /// has none. Every one reports a dismissal (`customDismissAction`, UX wave 3), which
  /// `dismiss` sends on. `cold-resume` (isos-5 part 2) has Compact first and Send (unlocked,
  /// as they spend) and Not now (from the lock screen, as Deny is); `yes-no-cancel` (175825)
  /// has Yes and No (unlocked) and Cancel (from the lock screen), and a dismissal; `limited` has Try now
  /// (unlocked) and no dismissal, as it isn't an ask. Their action ids are scopekit's
  /// `HarnessPushAction`s. `limited-emergency` has Emergency Provider for All and
  /// `emergency-over` Emergency Off for All (em-isos-1), neither unlocked nor a dismissal;
  /// their ids are the phone's own (`EmergencyPushAction`).
  static var categories: Set<UNNotificationCategory> {
    let approve = UNNotificationAction(
      identifier: ApprovalDecision.approve.rawValue, title: "Approve",
      options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
    let fiveMinutes = UNNotificationAction(
      identifier: ApprovalDecision.fiveMinutes.rawValue, title: "Approve for 5 Minutes",
      options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "timer"))
    let deny = UNNotificationAction(
      identifier: ApprovalDecision.deny.rawValue, title: "Deny", options: [],
      icon: UNNotificationActionIcon(systemImageName: "xmark.circle"))
    return [
      UNNotificationCategory(
        identifier: PushWire.approvalCategory, actions: [approve, deny], intentIdentifiers: [],
        options: [.customDismissAction]),
      UNNotificationCategory(
        identifier: PushWire.approvalTimedCategory, actions: [approve, fiveMinutes, deny],
        intentIdentifiers: [], options: [.customDismissAction]),
      UNNotificationCategory(
        identifier: PushWire.questionCategory, actions: [], intentIdentifiers: [],
        options: [.customDismissAction]),
      UNNotificationCategory(
        identifier: HarnessPushAction.coldResumeCategory,
        actions: HarnessPushAction.actions(forCategory: HarnessPushAction.coldResumeCategory)
          .map(Self.action),
        intentIdentifiers: [], options: [.customDismissAction]),
      UNNotificationCategory(
        identifier: HarnessPushAction.yesNoCancelCategory,
        actions: HarnessPushAction.actions(forCategory: HarnessPushAction.yesNoCancelCategory)
          .map(Self.action),
        intentIdentifiers: [], options: [.customDismissAction]),
      UNNotificationCategory(
        identifier: HarnessPushAction.limitedCategory,
        actions: HarnessPushAction.actions(forCategory: HarnessPushAction.limitedCategory)
          .map(Self.action),
        intentIdentifiers: [], options: []),
      emergencyCategory(EmergencyPush.limitedEmergency),
      emergencyCategory(EmergencyPush.emergencyOver),
    ]
  }

  /// An emergency push's category, its buttons needing no unlock.
  static func emergencyCategory(_ identifier: String) -> UNNotificationCategory {
    UNNotificationCategory(
      identifier: identifier,
      actions: EmergencyPushAction.actions(forCategory: identifier).map { action in
        UNNotificationAction(
          identifier: action.rawValue, title: action.title, options: [],
          icon: UNNotificationActionIcon(systemImageName: action.icon))
      },
      intentIdentifiers: [], options: [])
  }

  /// A limits push's button: its title and icon, and whether the phone must be unlocked
  /// (all but Not now, the decline).
  static func action(_ action: HarnessPushAction) -> UNNotificationAction {
    UNNotificationAction(
      identifier: action.rawValue, title: action.title,
      options: action.choiceID == ApprovalChoices.cancel ? [] : [.authenticationRequired],
      icon: UNNotificationActionIcon(systemImageName: icon(action)))
  }

  static func icon(_ action: HarnessPushAction) -> String {
    switch action {
    case .compact: "arrow.down.right.and.arrow.up.left"
    case .send: "paperplane"
    case .notNow: "xmark.circle"
    case .tryNow: "arrow.clockwise"
    case .yes: "checkmark.circle"
    case .no: "hand.thumbsdown"
    case .cancel: "minus.circle"
    }
  }

  /// A notification swiped away: `dismiss` to its harness, from the saved pairings (the
  /// app may have woken with none connected), so it goes from the other devices too. Only
  /// to a harness that offered `dismiss`; nothing for an end alert, nothing in demo mode,
  /// and nothing said when it isn't taken (a stale dismissal does nothing).
  func dismiss(_ payload: PushPayload) async {
    guard DemoScenario(environment: ProcessInfo.processInfo.environment) == nil else { return }
    let keychain = TokenKeychain()
    let pairings = PairingStore().load()
    var tokens: [UUID: String] = [:]
    for pairing in pairings { tokens[pairing.id] = keychain.load(for: pairing.id) }
    let candidates = NotificationAnswer.candidates(for: payload, pairings: pairings, tokens: tokens)
    await NotificationAnswer.dismiss(payload, candidates: candidates)
  }

  /// Approve, Approve for 5 Minutes or Deny on a notification: sent to its harness (`NotificationAnswer`), from
  /// the saved pairings, as the app may have woken with none connected. Taken: the
  /// notification goes. Not: a quiet notification says why, and is reported to the audit
  /// trail on the harness the push came from, if it is connected (`AppState.reportNotAnswered`).
  /// Nothing in demo mode.
  func answer(
    _ decision: ApprovalDecision, for payload: PushPayload, choices: ApprovalChoices?,
    notification: String, alert: String, thread: String
  ) async {
    guard DemoScenario(environment: ProcessInfo.processInfo.environment) == nil else { return }
    let candidates = Self.candidates(for: payload)
    AppLog.push.info(
      AppLog.approvalAction(
        source: "banner", verdict: decision.rawValue, ask: payload.ask, agent: payload.session))
    switch await NotificationAnswer.answer(
      decision, for: payload, choices: choices, candidates: candidates)
    {
    case .decided:
      AppLog.push.info(
        AppLog.approvalOutcome(ask: payload.ask, verdict: decision.rawValue, refusal: nil))
      center.removeDeliveredNotifications(withIdentifiers: [notification])
    case .notAnswered(let why):
      AppLog.push.info(
        AppLog.approvalOutcome(ask: payload.ask, verdict: decision.rawValue, refusal: why))
      let content = UNMutableNotificationContent()
      content.title = NotificationAnswer.title(decision)
      content.body = alert.isEmpty ? why : "\(why)\n\(alert)"
      content.threadIdentifier = thread
      content.interruptionLevel = .passive
      let request = UNNotificationRequest(
        identifier: "not-answered-\(notification)", content: content, trigger: nil)
      try? await center.add(request)
      state?.reportNotAnswered(payload, title: content.title, body: content.body)
    }
  }

  /// The paired harnesses that may be the push's, with their tokens.
  private static func candidates(for payload: PushPayload) -> [NotificationAnswer.Candidate] {
    let keychain = TokenKeychain()
    let pairings = PairingStore().load()
    var tokens: [UUID: String] = [:]
    for pairing in pairings { tokens[pairing.id] = keychain.load(for: pairing.id) }
    return NotificationAnswer.candidates(for: payload, pairings: pairings, tokens: tokens)
  }

  /// Compact first, Send, Not now or Try now on a limits push (`LimitsPushAnswer`), from
  /// the saved pairings. Taken: a cold-resume notification goes (the harness ends or updates
  /// it too); a limit's stays until the harness says it lifted. Not: a quiet notification
  /// says why, as for Approve. Nothing in demo mode.
  func answer(
    _ action: HarnessPushAction, userInfo: [AnyHashable: Any], notification: String,
    alert: String, thread: String
  ) async {
    guard DemoScenario(environment: ProcessInfo.processInfo.environment) == nil else { return }
    // A push with no `fx` parses as an empty one: no choices and no gates, so `refusal`
    // says "Open FXIsoscope to choose" and nothing is sent.
    let push = HarnessLimitsPush(userInfo: userInfo) ?? HarnessLimitsPush()
    let harness = PushPayload(harnessOf: userInfo)
    let candidates = harness.map(Self.candidates) ?? []
    let outcome =
      action == .tryNow
      ? await LimitsPushAnswer.tryNow(push: push, candidates: candidates)
      : await LimitsPushAnswer.answer(action, push: push, candidates: candidates)
    switch outcome {
    case .decided:
      if action != .tryNow { center.removeDeliveredNotifications(withIdentifiers: [notification]) }
    case .notAnswered(let why):
      let content = UNMutableNotificationContent()
      content.title = LimitsPushAnswer.title(action)
      content.body = alert.isEmpty ? why : "\(why)\n\(alert)"
      content.threadIdentifier = thread
      content.interruptionLevel = .passive
      let request = UNNotificationRequest(
        identifier: "not-answered-\(notification)", content: content, trigger: nil)
      try? await center.add(request)
      // Reported only for a push about one session (one cold gate): the audit's note names
      // a session, which a limit's and the gathered gates' pushes don't have.
      if let harness, !harness.session.isEmpty {
        state?.reportNotAnswered(harness, title: content.title, body: content.body)
      }
    }
  }

  /// Emergency Provider for All or Emergency Off for All on an emergency push
  /// (`EmergencyPushAnswer`), from the saved pairings. Taken: the notification goes. Not: a
  /// quiet notification says why. Nothing in demo mode.
  func answer(
    _ action: EmergencyPushAction, userInfo: [AnyHashable: Any], notification: String,
    alert: String, thread: String
  ) async {
    guard DemoScenario(environment: ProcessInfo.processInfo.environment) == nil else { return }
    let candidates = PushPayload(harnessOf: userInfo).map(Self.candidates) ?? []
    switch await EmergencyPushAnswer.answer(action, candidates: candidates) {
    case .decided:
      center.removeDeliveredNotifications(withIdentifiers: [notification])
    case .notAnswered(let why):
      let content = UNMutableNotificationContent()
      content.title = EmergencyPushAnswer.title
      content.body = alert.isEmpty ? why : "\(why)\n\(alert)"
      content.threadIdentifier = thread
      content.interruptionLevel = .passive
      let request = UNNotificationRequest(
        identifier: "not-answered-\(notification)", content: content, trigger: nil)
      try? await center.add(request)
    }
  }

  // MARK: Tidying

  /// An ask ended (a background push): its session's delivered notifications go, and the
  /// badge is the harness's count.
  func ended(_ payload: PushPayload) async {
    let ids = await center.deliveredNotifications().compactMap { note -> String? in
      guard let other = PushPayload(userInfo: note.request.content.userInfo),
        other.isSameSession(as: payload)
      else { return nil }
      return note.request.identifier
    }
    center.removeDeliveredNotifications(withIdentifiers: ids)
    if let badge = payload.badge { try? await center.setBadgeCount(badge) }
  }

  /// As the app opens: the delivered notifications whose session no longer asks go
  /// (`PushTidy`), and the badge is set, always (a lost "ended" push once left it stuck
  /// when nothing was stale): to `waiting`, what really waits on the user while every harness
  /// is connected, else to the notifications left. 0 when nothing waits.
  func tidy(asking: (PushPayload) -> Bool?, waiting: Int?) async {
    let delivered = await center.deliveredNotifications().compactMap { note in
      PushPayload(userInfo: note.request.content.userInfo).map { (id: note.request.identifier, payload: $0) }
    }
    let outcome = PushTidy.outcome(delivered, asking: asking, waiting: waiting)
    if !outcome.remove.isEmpty { center.removeDeliveredNotifications(withIdentifiers: outcome.remove) }
    await setBadge(outcome.badge)
  }

  /// The icon's badge, kept in step with what waits while the app is open.
  func setBadge(_ count: Int) async {
    try? await center.setBadgeCount(count)
  }
}

/// The completion-handler forms, each handler called on the main thread. Not the `async`
/// forms: Swift calls their hidden completion handler from a background thread, and
/// UIKit, opening the app from a tap, aborts on it ("Call must be made on main thread",
/// in `_performBlockAfterCATransactionCommitSynchronizes`), so every tap crashed the app
/// as it opened until 1.27.0 (arch → isos 20261112032527).
extension PushCenter: UNUserNotificationCenterDelegate {
  /// With the app in front: shown as a banner too (a session on screen gets none: the
  /// harness doesn't push for it); a quiet end alert (`fx.ended`) never is.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let options = Self.presentation(userInfo: notification.request.content.userInfo)
    // The fact alone: a notification's words stay out of the log.
    AppLog.push.info("push received with the app in front, \(options.isEmpty ? "kept quiet" : "shown")")
    Self.onMain(completionHandler) { $0(options) }
  }

  /// How a notification shows with the app in front: not at all for an end alert, else
  /// as a banner, in the list, with its sound and badge. A nanoagent's answer (`nano` in its
  /// user info) shows only under "All" (`NanoNotificationSetting`): one that fires as the app
  /// comes back to the front under "Only in the Background" or "None" stays quiet. The
  /// setting never touches a harness's push: an ask waiting for the user always shows.
  nonisolated static func presentation(
    userInfo: [AnyHashable: Any], nano: NanoNotificationSetting = .current()
  ) -> UNNotificationPresentationOptions {
    // `fx.ended` read directly: a lifted limit's and the gathered cold gates' end alerts
    // name no session, so they are no `PushPayload`.
    if (userInfo["fx"] as? [String: Any])?["ended"] as? Bool == true { return [] }
    if userInfo["nano"] is String, nano != .all { return [] }
    return [.banner, .list, .sound, .badge]
  }

  /// A tap: the root opens its session. Approve, Approve for 5 Minutes or Deny: answered
  /// from here, the app
  /// perhaps woken in the background, before the system's handler is called (iOS gives
  /// the app until then, about 30 s).
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let content = response.notification.request.content
    let identifier = response.notification.request.identifier
    if let action = HarnessPushAction(rawValue: response.actionIdentifier) {
      nonisolated(unsafe) let userInfo = content.userInfo
      let alert = content.body
      let thread = content.threadIdentifier
      Self.onMain(completionHandler) { handler in
        nonisolated(unsafe) let done = handler
        Task {
          await PushCenter.shared.answer(
            action, userInfo: userInfo, notification: identifier, alert: alert, thread: thread)
          done()
        }
      }
      return
    }
    if let action = EmergencyPushAction(rawValue: response.actionIdentifier) {
      nonisolated(unsafe) let userInfo = content.userInfo
      let alert = content.body
      let thread = content.threadIdentifier
      Self.onMain(completionHandler) { handler in
        nonisolated(unsafe) let done = handler
        Task {
          await PushCenter.shared.answer(
            action, userInfo: userInfo, notification: identifier, alert: alert, thread: thread)
          done()
        }
      }
      return
    }
    if let decision = ApprovalDecision(action: response.actionIdentifier),
      let payload = PushPayload(userInfo: content.userInfo)
    {
      // A gate with choices (`fx.choices`): Approve never answers `y` for its default
      // (`NotificationAnswer.route`).
      let choices = HarnessLimitsPush(userInfo: content.userInfo)?.choices
      let alert = content.body
      let thread = content.threadIdentifier
      Self.onMain(completionHandler) { handler in
        nonisolated(unsafe) let done = handler
        Task {
          await PushCenter.shared.answer(
            decision, for: payload, choices: choices, notification: identifier, alert: alert,
            thread: thread)
          done()
        }
      }
      return
    }
    if let payload = Self.dismissed(action: response.actionIdentifier, userInfo: content.userInfo) {
      Self.onMain(completionHandler) { handler in
        nonisolated(unsafe) let done = handler
        Task {
          await PushCenter.shared.dismiss(payload)
          done()
        }
      }
      return
    }
    let payload = Self.tapped(action: response.actionIdentifier, userInfo: content.userInfo)
    let nano = Self.nanoTapped(action: response.actionIdentifier, userInfo: content.userInfo)
    Self.onMain(completionHandler) { done in
      if let payload { PushCenter.shared.pendingTap = payload }
      if let nano { PushCenter.shared.pendingNano = nano }
      done()
    }
  }

  /// What a notification's tap opens: its payload, for the default action (the tap
  /// itself, not a dismissal). An end alert opens nothing special: the app, as it was. An
  /// alert or crash push names no session, only its audit entry (`auditSeq`): it opens the
  /// Audit trail there.
  nonisolated static func tapped(action: String, userInfo: [AnyHashable: Any]) -> PushPayload? {
    guard action == UNNotificationDefaultActionIdentifier else { return nil }
    if let payload = PushPayload(userInfo: userInfo) {
      return payload.ended ? nil : payload
    }
    guard let payload = PushPayload(harnessOf: userInfo), payload.auditSeq != nil, !payload.ended
    else { return nil }
    return payload
  }

  /// The ask a swipe-away dismissed: a harness's notification of an ask, for the dismiss
  /// action; never an end alert.
  nonisolated static func dismissed(action: String, userInfo: [AnyHashable: Any]) -> PushPayload? {
    guard action == UNNotificationDismissActionIdentifier,
      let payload = PushPayload(userInfo: userInfo), !payload.ended,
      NotificationAnswer.dismissedAsk(payload) != nil
    else { return nil }
    return payload
  }

  /// The nano conversation a notification's tap opens (`NanoAgents` puts its id under
  /// `nano`), for the default action only.
  nonisolated static func nanoTapped(action: String, userInfo: [AnyHashable: Any]) -> String? {
    guard action == UNNotificationDefaultActionIdentifier else { return nil }
    return userInfo["nano"] as? String
  }

  /// Runs `body` with the system's completion handler on the main thread: at once when
  /// already there, else next on the main queue.
  nonisolated static func onMain<Handler>(
    _ handler: Handler, _ body: @escaping @MainActor @Sendable (Handler) -> Void
  ) {
    nonisolated(unsafe) let handler = handler
    if Thread.isMainThread {
      MainActor.assumeIsolated { body(handler) }
    } else {
      DispatchQueue.main.async { body(handler) }
    }
  }
}

/// The app's delegate, for what only one gets: the APNs token and background pushes.
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    // Before launching finishes, so a tap that launched the app is delivered, and an
    // approval's actions are known.
    UNUserNotificationCenter.current().delegate = PushCenter.shared
    UNUserNotificationCenter.current().setNotificationCategories(PushCenter.categories)
    return true
  }

  /// The scene's delegate takes a quick action chosen while the app runs; one that
  /// launched it comes in these options.
  func application(
    _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    if let item = options.shortcutItem, let action = QuickAction(item) {
      Task { @MainActor in QuickActionCenter.shared.pending = action }
    }
    if connectingSceneSession.role == .carTemplateApplication {
      // The car: the voice control template (`CarPlayScene.swift`).
      let car = UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
      car.sceneClass = CPTemplateApplicationScene.self
      car.delegateClass = CarPlaySceneDelegate.self
      return car
    }
    let configuration = UISceneConfiguration(
      name: connectingSceneSession.configuration.name, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushCenter.shared.tokenArrived(deviceToken)
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
    // No push entitlement (a simulator, or a build signed without it): no token, no pushes.
    AppLog.push.warning("no push token: \(error.localizedDescription)")
  }

  /// A background push: an ask ended.
  func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
  ) async -> UIBackgroundFetchResult {
    AppLog.push.info("push received in the background")
    // Any push that wakes the app brings the Live Activity up to date (`SpeakActivityController`).
    await SpeakActivityController.shared.refresh()
    guard let payload = PushPayload(userInfo: userInfo), payload.ended else { return .noData }
    await PushCenter.shared.ended(payload)
    return .newData
  }
}
