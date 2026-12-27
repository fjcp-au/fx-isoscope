import Foundation
import Testing
import UIKit

@testable import FXIsoscope

/// The Home Screen's long-press menu: its static items, and the action a shortcut item
/// stands for; and the ranking of conversations the Live Activity opens. The scene
/// delegate that receives a chosen item is checked on a device.
struct QuickActionsTests {
  private let window = UUID()
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private func recent(
    _ stamp: String, ago: TimeInterval?, title: String? = nil, spokenAgo: TimeInterval? = nil
  ) -> QuickRecent {
    QuickRecent(
      pairing: window, stamp: stamp, title: title ?? stamp, subtitle: "proj",
      lastActive: ago.map { t0.addingTimeInterval(-$0) },
      lastHuman: spokenAgo.map { t0.addingTimeInterval(-$0) })
  }

  // 4c of the Live Activity: the most recently spoken to first (scki's `lastHuman` rule).

  @Test func anyConversationSpokenToRanksAboveThoseNot() {
    let sorted = QuickRecent.newestFirst([
      recent("busy", ago: 1), recent("spoken", ago: 9000, spokenAgo: 9000),
      recent("none", ago: nil),
    ])
    #expect(sorted.map(\.stamp) == ["spoken", "busy", "none"])
  }

  @Test func theNewerSpokenToComesFirstWhateverItsActivity() {
    let sorted = QuickRecent.newestFirst([
      recent("older", ago: 1, spokenAgo: 600), recent("newer", ago: 500, spokenAgo: 60),
    ])
    #expect(sorted.map(\.stamp) == ["newer", "older"])
  }

  @Test func equalSpokenTimesKeepTheOrderGiven() {
    let sorted = QuickRecent.newestFirst([
      recent("b", ago: 1, spokenAgo: 5), recent("a", ago: 9, spokenAgo: 5),
    ])
    #expect(sorted.map(\.stamp) == ["b", "a"])
  }

  @Test func withNoneSpokenToItIsTheMostRecentlyActive() {
    let sorted = QuickRecent.newestFirst([recent("old", ago: 300), recent("new", ago: 3)])
    #expect(sorted.map(\.stamp) == ["new", "old"])
  }

  @Test func theNewestComeFirstAndThoseWithNoTimeLast() {
    let sorted = QuickRecent.newestFirst([
      recent("none", ago: nil), recent("old", ago: 3000), recent("new", ago: 10),
      recent("mid", ago: 500),
    ])
    #expect(sorted.map(\.stamp) == ["new", "mid", "old", "none"])
  }

  @Test func equalTimesKeepTheOrderGiven() {
    let sorted = QuickRecent.newestFirst([
      recent("b", ago: 5), recent("a", ago: 5), recent("c", ago: nil), recent("d", ago: nil),
    ])
    #expect(sorted.map(\.stamp) == ["b", "a", "c", "d"])
  }

  /// 022606: the icon offers New Scratch Agent and New Scratch Note, and nothing else.
  @Test func theAppDeclaresTheTwoStaticItems() throws {
    let items = try #require(
      Bundle.main.object(forInfoDictionaryKey: "UIApplicationShortcutItems") as? [[String: Any]])
    #expect(
      items.compactMap { $0["UIApplicationShortcutItemType"] as? String }
        == [QuickAction.newScratchType, QuickAction.newScratchNoteType])
    #expect(
      items.compactMap { $0["UIApplicationShortcutItemTitle"] as? String }
        == ["New Scratch Agent", "New Scratch Note"])
  }

  @Test func theStaticItemIsANewScratch() {
    let item = UIApplicationShortcutItem(
      type: QuickAction.newScratchType, localizedTitle: "New Scratch Agent")
    #expect(QuickAction(item) == .newScratch)
    #expect(QuickAction.newScratch.makesScratch)
  }

  @Test func theSecondStaticItemIsANewScratchNote() {
    let item = UIApplicationShortcutItem(
      type: QuickAction.newScratchNoteType, localizedTitle: "New Scratch Note")
    #expect(QuickAction(item) == .newScratchNote)
    #expect(QuickAction.newScratchNote.makesScratch)
  }

  /// A recent conversation's item an earlier build left behind still opens it.
  @Test func anEarlierBuildsConversationItemStillParses() {
    let item = UIApplicationShortcutItem(
      type: QuickAction.conversationType, localizedTitle: "Fix the tabs", localizedSubtitle: nil,
      icon: nil,
      userInfo: [
        QuickAction.pairingKey: window.uuidString as NSString,
        QuickAction.stampKey: "2026-11-19-100000" as NSString,
      ])
    let action = QuickAction(item)
    #expect(action == .conversation(pairing: window, stamp: "2026-11-19-100000"))
    #expect(action?.makesScratch == false)
  }

  @Test func anItemItDoesNotKnowIsNoAction() {
    let unknown = UIApplicationShortcutItem(type: "other", localizedTitle: "x")
    #expect(QuickAction(unknown) == nil)
    let noWindow = UIApplicationShortcutItem(
      type: QuickAction.conversationType, localizedTitle: "x", localizedSubtitle: nil,
      icon: nil, userInfo: [QuickAction.stampKey: "s" as NSString])
    #expect(QuickAction(noWindow) == nil)
    let badWindow = UIApplicationShortcutItem(
      type: QuickAction.conversationType, localizedTitle: "x", localizedSubtitle: nil,
      icon: nil,
      userInfo: [QuickAction.pairingKey: "nope" as NSString, QuickAction.stampKey: "s" as NSString])
    #expect(QuickAction(badWindow) == nil)
    let noStamp = UIApplicationShortcutItem(
      type: QuickAction.conversationType, localizedTitle: "x", localizedSubtitle: nil,
      icon: nil, userInfo: [QuickAction.pairingKey: window.uuidString as NSString])
    #expect(QuickAction(noStamp) == nil)
  }

  /// 20261121080931: a conversation a file's agent holds is listed with the viewer's
  /// session and not as active elsewhere; it is neither opened as an agent nor resumed.
  @Test func aConversationAFilesAgentHoldsIsNeitherOpenedNorResumed() {
    let agents: Set<String> = ["s1"]
    let isAgent = { (s: String) in agents.contains(s) }
    #expect(QuickActions.pick(session: "s1", activeElsewhere: false, isAgentSession: isAgent) == .open("s1"))
    #expect(QuickActions.pick(session: "s2", activeElsewhere: false, isAgentSession: isAgent) == .list)
    #expect(QuickActions.pick(session: nil, activeElsewhere: false, isAgentSession: isAgent) == .resume)
    #expect(QuickActions.pick(session: nil, activeElsewhere: true, isAgentSession: isAgent) == .list)
  }

}
