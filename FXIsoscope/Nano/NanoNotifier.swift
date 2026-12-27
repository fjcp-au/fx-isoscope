import UIKit
import UserNotifications

/// Which finished answers notify (Settings → Nanoagent answers; arch isos-5). Only a
/// nanoagent's own answers: the harnesses' pushes (an approval or a question waiting for
/// The user, Macromail's held mail, the quiet end alert) are never touched by it.
enum NanoNotificationSetting: String, CaseIterable, Identifiable, Sendable {
  /// An answer that finishes while FXIsoscope isn't in front notifies at once (as before).
  case all
  /// Only once FXIsoscope has been away for `NanoNotifier.grace`: a trip to Working Copy or
  /// a glance at another app doesn't notify.
  case background
  /// No notifications for answers.
  case off

  static let key = "nano.notifications"
  /// Today's behaviour, kept: The user called a notification for every reply "fine".
  static let fallback = NanoNotificationSetting.all

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: "All"
    case .background: "Only in the Background"
    case .off: "None"
    }
  }

  /// The setting as saved; `fallback` when none is, or an unknown one.
  static func current(_ defaults: UserDefaults = .standard) -> NanoNotificationSetting {
    defaults.string(forKey: key).flatMap(NanoNotificationSetting.init(rawValue:)) ?? fallback
  }
}

/// When a finished answer's notification goes: at once, or after a delay that the app's
/// return to the front cancels.
enum NanoNotificationDelivery: Equatable, Sendable {
  case now
  case after(TimeInterval)
}

/// What a nanoagent tells the person outside the app: a finished answer, while the app is
/// not in front. A seam, so tests and the demo ask for nothing from the system.
@MainActor
protocol NanoNotifying {
  /// Asks the system's permission for notifications, the first time only.
  func requestPermissionIfNeeded() async
  /// An answer finished: a local notification, only while the app isn't in front, as the
  /// setting says (`NanoNotifier.delivery`). True when a notification was handed to the
  /// system (one waiting out its grace included), for the audit record's `shown`.
  @discardableResult
  func answerFinished(conversationID: String, title: String, preview: String) -> Bool
}

/// The system's notifications. The tap carries the conversation's id (`nano` in the
/// notification's user info), which `PushCenter.pendingNano` hands to the root.
struct NanoNotifier: NanoNotifying {
  static let thread = "nano-agents"
  /// An answer's notification's identifier starts with this, then the conversation's id.
  static let identifierPrefix = "nano-"
  /// How long FXIsoscope must stay away before "Only in the Background" notifies: longer
  /// than a trip to Working Copy (a commit, pull or push and its callback back), short
  /// enough to still feel like "it just finished".
  static let grace: TimeInterval = 10

  /// Whether, and when, an answer that just finished notifies: never while the app is in
  /// front (the answer is on screen, or a tap away), else as the setting says.
  static func delivery(_ setting: NanoNotificationSetting, inFront: Bool) -> NanoNotificationDelivery? {
    guard !inFront else { return nil }
    switch setting {
    case .all: return .now
    case .background: return .after(grace)
    case .off: return nil
    }
  }

  /// As the app comes back to the front: the answers' notifications still waiting out
  /// their grace go, so a trip to Working Copy never notifies. Delivered ones stay.
  static func withdrawPending() async {
    let center = UNUserNotificationCenter.current()
    let ids = await center.pendingNotificationRequests().map(\.identifier)
      .filter { $0.hasPrefix(identifierPrefix) }
    if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
  }

  func requestPermissionIfNeeded() async {
    // With answers' notifications off there is nothing to ask for.
    guard NanoNotificationSetting.current() != .off else { return }
    let center = UNUserNotificationCenter.current()
    guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
    _ = try? await center.requestAuthorization(options: [.alert, .sound])
  }

  @discardableResult
  func answerFinished(conversationID: String, title: String, preview: String) -> Bool {
    guard
      let delivery = Self.delivery(
        .current(), inFront: UIApplication.shared.applicationState == .active)
    else { return false }
    let trigger: UNNotificationTrigger? =
      switch delivery {
      case .now: nil
      case .after(let seconds): UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
      }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = preview
    content.sound = .default
    content.threadIdentifier = Self.thread
    content.userInfo = ["nano": conversationID]
    let request = UNNotificationRequest(
      identifier: Self.identifierPrefix + conversationID, content: content, trigger: trigger)
    UNUserNotificationCenter.current().add(request)
    return true
  }

  /// A short, one-line preview of an answer for the notification's body.
  static func preview(_ answer: String, limit: Int = 140) -> String {
    let collapsed = answer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard collapsed.count > limit else { return collapsed }
    return String(collapsed.prefix(limit - 1)) + "…"
  }
}

/// Notifies no one: the tests' and the demo's.
@MainActor
final class SilentNanoNotifier: NanoNotifying {
  /// The conversations an answer finished in, for a test to read.
  private(set) var finished: [String] = []
  /// Whether it says a notification went out (the audit record's `shown`).
  var notifies = true

  func requestPermissionIfNeeded() async {}

  @discardableResult
  func answerFinished(conversationID: String, title: String, preview: String) -> Bool {
    finished.append(conversationID)
    return notifies
  }
}
