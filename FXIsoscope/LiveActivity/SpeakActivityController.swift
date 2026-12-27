import ActivityKit
import Foundation
import Observation
import UIKit
import FXLog

/// Settings → Live Activity, kept in the app's own defaults.
enum SpeakActivitySettings {
  /// The Live Activity itself: on by default (the design's D7).
  static let onKey = "liveActivity.on"
  /// "Show the name when locked": on by default (D6).
  static let showNameKey = "liveActivity.showName"
  /// The tap link's key (`SpeakLink`), made once.
  static let linkKey = "liveActivity.key"
  /// The activity this app started, and when (for the 4-hour rule).
  static let activityKey = "liveActivity.id"
  static let startedKey = "liveActivity.started"

  static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: onKey) as? Bool ?? true
  }

  static func showsName(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: showNameKey) as? Bool ?? true
  }

  /// The tap link's key: random, made on first use and kept.
  static func key(_ defaults: UserDefaults = .standard) -> String {
    if let key = defaults.string(forKey: linkKey), !key.isEmpty { return key }
    let key = UUID().uuidString
    defaults.set(key, forKey: linkKey)
    return key
  }
}

/// The activity's rules, pure so they can be tested (S3 of the design).
enum SpeakActivityPolicy {
  /// A live activity older than this is ended and a new one started as the app comes to the
  /// front (iOS ends one after 8 hours; a fresh one keeps it on the Lock Screen).
  static let maxAge: TimeInterval = 4 * 60 * 60

  /// Only the iPhone has it, and its settings row (the iPad has no Lock Screen banner worth it).
  static func isOffered(idiom: UIUserInterfaceIdiom) -> Bool { idiom == .phone }

  /// Whether an activity runs: offered here, the setting on, iOS allowing them, not the demo
  /// (its conversations are made up).
  static func runs(idiom: UIUserInterfaceIdiom, settingOn: Bool, systemAllows: Bool, isDemo: Bool) -> Bool {
    isOffered(idiom: idiom) && settingOn && systemAllows && !isDemo
  }

  enum Plan: Equatable, Sendable {
    /// None is live: start one.
    case start
    /// The live one is young enough: update it.
    case keep
    /// The live one is older than `maxAge`: end it and start a new one.
    case replace
  }

  /// What coming to the front does, given when the live activity (if any) started.
  static func plan(liveSince started: Date?, now: Date) -> Plan {
    guard let started else { return .start }
    return now.timeIntervalSince(started) > maxAge ? .replace : .keep
  }

  /// The activity's content for the conversation spoken to last: "FXIsoscope" with nothing
  /// to open when none is known.
  static func content(
    for recent: QuickRecent?, window: String?, inCar: Bool, showName: Bool
  ) -> SpeakActivityAttributes.ContentState {
    guard let recent else {
      return SpeakActivityAttributes.ContentState(inCar: inCar, showName: showName)
    }
    return SpeakActivityAttributes.ContentState(
      pairing: recent.pairing, stamp: recent.stamp, title: recent.title, window: window,
      lastSpoken: recent.lastHuman ?? recent.lastActive, inCar: inCar, showName: showName)
  }

  /// The conversation spoken to last, of every window's list (the quick actions' rule).
  @MainActor
  static func spokenToLast(_ harnesses: [HarnessConnection]) -> QuickRecent? {
    QuickRecent.newestFirst(QuickActions.recents(of: harnesses)).first
  }
}

/// Starts, refreshes and ends the "Speak to …" Live Activity (S3), and carries a tap on it to
/// `RootView` (`pendingTap`). One for the app.
@MainActor
@Observable
final class SpeakActivityController {
  static let shared = SpeakActivityController()

  /// A tap on the activity, for `RootView` to carry out and clear (as
  /// `QuickActionCenter.pending`).
  var pendingTap = false
  /// The tap was on the activity's mic: the conversation opens dictating, through FXDictate.
  var tapDictates = false
  /// Why the last start failed, for the settings row; nil when it didn't.
  private(set) var failure: String?

  @ObservationIgnored private weak var state: AppState?
  @ObservationIgnored private let defaults: UserDefaults
  private static let logger = FXLog.Logger(category: "live-activity")

  static let offWords = "Live Activity off in iOS Settings"

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// Whether a tap link's key is this app's.
  func accepts(key: String) -> Bool { key == SpeakActivitySettings.key(defaults) }

  /// The tap link opened the app: `RootView` opens the conversation, dictating into its
  /// composer when the mic was tapped.
  func tapped(dictating: Bool) {
    tapDictates = dictating
    pendingTap = true
  }

  private var runs: Bool {
    SpeakActivityPolicy.runs(
      idiom: UIDevice.current.userInterfaceIdiom, settingOn: SpeakActivitySettings.isOn(defaults),
      systemAllows: ActivityAuthorizationInfo().areActivitiesEnabled, isDemo: state?.isDemo ?? true)
  }

  /// The app came to the front: start one if none is live, replace one older than 4 hours,
  /// else update it; any other ends.
  func cameToFront(_ state: AppState) async {
    self.state = state
    guard runs else {
      if !SpeakActivitySettings.isOn(defaults) || state.isDemo { await endAll() }
      if SpeakActivityPolicy.isOffered(idiom: UIDevice.current.userInterfaceIdiom), !state.isDemo,
        SpeakActivitySettings.isOn(defaults), !ActivityAuthorizationInfo().areActivitiesEnabled
      {
        failure = Self.offWords
      }
      return
    }
    failure = nil
    let mine = ours
    let started = mine == nil ? nil : defaults.object(forKey: SpeakActivitySettings.startedKey) as? Date
    switch SpeakActivityPolicy.plan(liveSince: started, now: Date()) {
    case .keep:
      if let mine {
        let id = mine.id
        let now = content(keeping: mine.content.state)
        await endAll(except: id)
        await Self.update(id, to: now)
      }
    case .start, .replace:
      await start(after: mine?.content.state)
    }
  }

  /// The app went to the background, or a push woke it, or the car came or went: the live
  /// activity shows what the windows list now.
  func refresh() async {
    guard runs, let mine = ours else { return }
    let id = mine.id
    let now = content(keeping: mine.content.state)
    await Self.update(id, to: now)
  }

  /// Updates the activity of that id. Found afresh off the main actor: an `Activity` isn't
  /// Sendable, so one held here can't be sent to its own `update`.
  private nonisolated static func update(_ id: String, to state: SpeakActivityAttributes.ContentState) async {
    for activity in Activity<SpeakActivityAttributes>.activities where activity.id == id {
      await activity.update(ActivityContent(state: state, staleDate: nil))
    }
  }

  /// The setting turned off: every activity ends now.
  func turnedOff() async {
    failure = nil
    await endAll()
  }

  /// What the live activity shows now (offline, the conversation it showed before).
  var shown: SpeakActivityAttributes.ContentState? { ours?.content.state }

  private var ours: Activity<SpeakActivityAttributes>? {
    let id = defaults.string(forKey: SpeakActivitySettings.activityKey)
    return Activity<SpeakActivityAttributes>.activities.first {
      $0.id == id && $0.activityState == .active
    }
  }

  private func content(keeping old: SpeakActivityAttributes.ContentState?) -> SpeakActivityAttributes.ContentState {
    let inCar = CarPlayConnection.shared.connected
    let showName = SpeakActivitySettings.showsName(defaults)
    let harnesses = state?.harnesses ?? []
    if let recent = SpeakActivityPolicy.spokenToLast(harnesses) {
      let window = harnesses.first { $0.id == recent.pairing }?.name
      return SpeakActivityPolicy.content(for: recent, window: window, inCar: inCar, showName: showName)
    }
    // No list yet (offline, or a cold launch): the conversation shown before stays.
    var kept = old ?? SpeakActivityPolicy.content(for: nil, window: nil, inCar: inCar, showName: showName)
    kept.inCar = inCar
    kept.showName = showName
    return kept
  }

  private func start(after old: SpeakActivityAttributes.ContentState?) async {
    await endAll()
    let attributes = SpeakActivityAttributes(key: SpeakActivitySettings.key(defaults))
    do {
      let activity = try Activity.request(
        attributes: attributes, content: ActivityContent(state: content(keeping: old), staleDate: nil),
        pushType: nil)
      defaults.set(activity.id, forKey: SpeakActivitySettings.activityKey)
      defaults.set(Date(), forKey: SpeakActivitySettings.startedKey)
      failure = nil
    } catch {
      Self.logger.error("Live Activity not started: \(error.localizedDescription)")
      failure = Self.offWords
    }
  }

  private func endAll(except kept: String? = nil) async {
    for activity in Activity<SpeakActivityAttributes>.activities where activity.id != kept {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
    if kept == nil {
      defaults.removeObject(forKey: SpeakActivitySettings.activityKey)
      defaults.removeObject(forKey: SpeakActivitySettings.startedKey)
    }
  }
}
