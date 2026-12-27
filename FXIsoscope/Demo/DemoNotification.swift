import Foundation
import MacroHarness
import UserNotifications

/// Demo mode only: a link that has the app post a notification shaped as a harness's push
/// (the same `fx` field), so a UI test can tap a real one from the Home Screen, from a
/// cold launch or with the app in front: `fxisoscope-demo://notify?session=Rust%20port&delay=4`.
/// The session is named by its row's title, or `mover` for Macromail's; the current
/// window's. iOS asks to allow notifications the first time.
struct DemoNotification: Equatable, Sendable {
  /// The session's title as its row shows it, or `mover`.
  let session: String
  /// Seconds until it's delivered.
  let delay: TimeInterval

  init?(url: URL) {
    guard url.scheme == DemoScenario.resetScheme, url.host() == "notify",
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let session = items.first(where: { $0.name == "session" })?.value, !session.isEmpty
    else { return nil }
    self.session = session
    delay = items.first { $0.name == "delay" }?.value.flatMap(TimeInterval.init) ?? 3
  }

  /// The push's `userInfo` for the session named, as fx-macroharness sends it; nil when
  /// the window doesn't list it.
  @MainActor static func userInfo(session name: String, on harness: HarnessConnection) -> [String: Any]? {
    guard
      let info = harness.sessions.first(where: { info in
        name == HarnessKinds.mover
          ? info.kind == HarnessKinds.mover
          : info.kind == HarnessKinds.agent
            && HarnessRowText.title(info, harness.summary(info.session)) == name
      })
    else { return nil }
    var origin: [String: Any] = [:]
    if harness.anonymous { origin["anonymous"] = true } else { origin["root"] = harness.root }
    if let host = harness.pairing.host?.id { origin["host"] = host }
    var fx: [String: Any] = [
      "harness": origin, "session": info.session, "kind": info.kind, "location": info.location,
    ]
    if let conversation = harness.summary(info.session)?.conversation { fx["conversation"] = conversation }
    return ["fx": fx]
  }

  /// Posts it for the current window's session, once iOS allows notifications.
  @MainActor func post(in state: AppState) async {
    guard let harness = state.currentWindow,
      let userInfo = Self.userInfo(session: session, on: harness)
    else { return }
    let center = UNUserNotificationCenter.current()
    _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    let content = UNMutableNotificationContent()
    content.body =
      session == HarnessKinds.mover
      ? "Macromail is holding a message" : "\(session) needs your attention"
    content.userInfo = userInfo
    content.threadIdentifier = harness.root ?? ""
    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content,
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(delay, 1), repeats: false))
    try? await center.add(request)
  }
}
