import Foundation
import MacroHarness
import Observation
import UIKit

/// What a Home Screen quick action asks for: a new scratch agent, a new scratch note, or
/// (from a dynamic item an earlier build left behind) one saved or running conversation.
enum QuickAction: Equatable, Sendable {
  case newScratch
  case newScratchNote
  case conversation(pairing: UUID, stamp: String)

  static let newScratchType = "au.fjcp.fx-isoscope.new-scratch"
  static let newScratchNoteType = "au.fjcp.fx-isoscope.new-scratch-note"
  /// Only on dynamic items an earlier build made; `QuickActions.update` clears them.
  static let conversationType = "au.fjcp.fx-isoscope.conversation"

  /// The shortcut item's `userInfo` keys for a conversation.
  static let pairingKey = "pairing"
  static let stampKey = "stamp"

  /// Whether it makes something new in the Mac's Scratch window (an agent or a note).
  var makesScratch: Bool {
    if case .conversation = self { false } else { true }
  }

  /// The action a shortcut item stands for; nil for one this build doesn't know (or a
  /// conversation's with its window or stamp missing).
  init?(_ item: UIApplicationShortcutItem) {
    switch item.type {
    case Self.newScratchType:
      self = .newScratch
    case Self.newScratchNoteType:
      self = .newScratchNote
    case Self.conversationType:
      guard let pairing = (item.userInfo?[Self.pairingKey] as? String).flatMap(UUID.init(uuidString:)),
        let stamp = item.userInfo?[Self.stampKey] as? String, !stamp.isEmpty
      else { return nil }
      self = .conversation(pairing: pairing, stamp: stamp)
    default:
      return nil
    }
  }
}

/// One conversation worth a quick action: a recent one, from any paired window.
struct QuickRecent: Equatable, Sendable {
  var pairing: UUID
  var stamp: String
  var title: String
  /// The microspace's folder name; nil at the root.
  var subtitle: String?
  var lastActive: Date?
  /// When the user last spoke to it (fx-macroharness's `last_human`); nil from a harness that
  /// doesn't say yet, or a conversation never spoken to.
  var lastHuman: Date? = nil

  /// Whether `self` ranks before `other`, as scki's `HarnessConversation.isSpokenToMoreRecently`
  /// (the rule the Live Activity picks by): any `lastHuman` above none, the newer first; those
  /// without by `lastActive`, the newer first, a nil last. Equal ranks neither way.
  func isSpokenToMoreRecently(than other: QuickRecent) -> Bool {
    switch (lastHuman, other.lastHuman) {
    case (let a?, let b?): return a > b
    case (_?, nil): return true
    case (nil, _?): return false
    case (nil, nil):
      switch (lastActive, other.lastActive) {
      case (let a?, let b?): return a > b
      case (_?, nil): return true
      default: return false
      }
    }
  }

  /// The most recently spoken to first (`isSpokenToMoreRecently`); ties keep their order.
  /// With no harness saying `last_human`, it's the most recently active first, as before.
  static func newestFirst(_ recents: [QuickRecent]) -> [QuickRecent] {
    recents.enumerated().sorted { a, b in
      a.element.isSpokenToMoreRecently(than: b.element)
        || (!b.element.isSpokenToMoreRecently(than: a.element) && a.offset < b.offset)
    }.map(\.element)
  }
}

enum QuickActions {
  /// Each window's conversations the Live Activity can open: not one a MICA outside holds,
  /// not a file's (it has no place away from its file).
  @MainActor
  static func recents(of harnesses: [HarnessConnection]) -> [QuickRecent] {
    harnesses.flatMap { harness in
      (harness.conversations.items ?? [])
        .filter { !$0.activeElsewhere && $0.about == nil }
        .map { conversation in
          let live = conversation.session.flatMap { harness.summary($0)?.title }
          let title = (live?.isEmpty == false ? live : nil) ?? conversation.short
          let folder = conversation.location.split(separator: "/").last.map(String.init)
          return QuickRecent(
            pairing: harness.id, stamp: conversation.stamp, title: title,
            subtitle: folder, lastActive: conversation.lastActive,
            lastHuman: conversation.lastHuman)
        }
    }
  }

  /// What a quick action does with a listed conversation.
  enum Pick: Equatable, Sendable {
    /// Open its running agent session.
    case open(HarnessSessionID)
    /// Resume it into a new agent session.
    case resume
    /// Nothing: the list shows it (held by a MICA outside, or by a file's agent, whose
    /// lock a resumed session would only collide with).
    case list
  }

  /// `pick`'s rule, as a pure function: a session that isn't an agent's (a file's viewer
  /// or editor holding the conversation) is never opened as an agent nor resumed beside.
  static func pick(
    session: HarnessSessionID?, activeElsewhere: Bool, isAgentSession: (HarnessSessionID) -> Bool
  ) -> Pick {
    if let session { return isAgentSession(session) ? .open(session) : .list }
    return activeElsewhere ? .list : .resume
  }

  /// Clears the Home Screen's dynamic items: the icon offers only its static two (New
  /// Scratch Agent, New Scratch Note, from Info.plist), and an earlier build's recent
  /// conversations go.
  @MainActor
  static func update(_ state: AppState) {
    guard !state.isDemo, UIApplication.shared.shortcutItems?.isEmpty == false else { return }
    UIApplication.shared.shortcutItems = []
  }
}

/// A quick action chosen, for `RootView` to carry out (as `PushCenter.pendingTap` is for a
/// notification). One for the app: a launch's action arrives before any view exists.
@MainActor
@Observable
final class QuickActionCenter {
  static let shared = QuickActionCenter()

  var pending: QuickAction?
}

/// Takes a quick action chosen while the app runs (a launch's comes through
/// `AppDelegate.application(_:configurationForConnecting:options:)`).
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
  func windowScene(
    _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    guard let action = QuickAction(shortcutItem) else { return completionHandler(false) }
    Task { @MainActor in QuickActionCenter.shared.pending = action }
    completionHandler(true)
  }
}
