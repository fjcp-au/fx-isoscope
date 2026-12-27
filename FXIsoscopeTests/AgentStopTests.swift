import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The stop and carry-on items, and the held and stopped rows (scki 10's states).
@MainActor
struct AgentStopTests {
  static let info = HarnessSessionInfo(
    session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)

  @Test func anOlderHarnessOffersOnlyStopNow() {
    #expect(AgentStopItem.items(canStopAgents: false) == [.stopNow])
  }

  /// All three always shown, as on the Mac (harmonise isos-7); the stop greys the ones that
  /// don't apply.
  @Test func allThreeShowAndTheStopGreysThem() {
    #expect(AgentStopItem.items(canStopAgents: true) == [.stopAfterTurn, .carryOn, .stopNow])
    func live(_ stop: AgentStop?) -> [AgentStopItem] {
      AgentStopItem.items(canStopAgents: true).filter { $0.applies(to: stop) }
    }
    #expect(live(nil) == [.stopAfterTurn, .stopNow])
    #expect(live(AgentStop(state: .other("new"))) == [.stopAfterTurn, .stopNow])
    #expect(live(AgentStop(state: .pending)) == [.carryOn, .stopNow])
    #expect(live(AgentStop(state: .stopped)) == [.carryOn])
  }

  /// An agent's menu has the Mac's titles in the Mac's groups (fx-macroscope's `AgentItem`,
  /// less what the phone hasn't), and no emergency item (harmonise isos-7).
  @Test func theAgentMenuMatchesTheMacs() {
    #expect(
      AgentMenuItem.groups.map { $0.map(\.title) } == [
        ["New Shell", "New Unsandboxed Shell"],
        ["Start", "Restart", "Sleep", "Wake", "Stop After This Turn", "Carry On", "Stop Now"],
        ["Keep Awake", "Receive Mail"],
        ["Rename\u{2026}"],
        ["Move to Bin", "Archive"],
      ])
    #expect(!AgentMenuItem.allCases.contains { $0.title.contains("Emergency") })
    for stop in [AgentStopItem.stopAfterTurn, .carryOn, .stopNow] {
      #expect(AgentMenuItem(stop).title == stop.title)
    }
  }

  /// The Mac's `RowCommand.symbol` for the same actions (D8 of 231939).
  @Test func theSymbolsMatchTheMacs() {
    let macs: [AgentMenuItem: String] = [
      .start: "play", .restart: "restart", .sleep: "moon.zzz", .wake: "sun.max",
      .stopAfterTurn: "stop.circle", .carryOn: "play.circle", .stopNow: "stop.fill",
      .newShell: "terminal", .newUnsandboxedShell: "terminal", .keepAwake: "cup.and.saucer",
      .receiveMail: "envelope", .rename: "pencil", .moveToBin: "trash", .archive: "archivebox",
    ]
    for (item, symbol) in macs { #expect(item.systemImage == symbol, "\(item)") }
  }

  @Test func theTitles() {
    #expect(AgentStopItem.stopAfterTurn.title == "Stop After This Turn")
    #expect(AgentStopItem.stopNow.title == "Stop Now")
    #expect(AgentStopItem.carryOn.title == "Carry On")
  }

  /// A stopped agent reads Held (item 112312); the menu items keep Stop (item 111838).
  @Test func aStoppedRowSaysHeld() {
    let summary = HarnessSessionSummary(state: "idle", stop: AgentStop(state: .stopped))
    let row = HarnessAgentRow(info: Self.info, summary: summary).sidebarRow
    #expect(row.status == .stopped)
    #expect(row.note == "Held")
    #expect(row.label.contains("Held"), "the label: \(row.label)")
  }

  @Test func stoppedWinsOverLimited() {
    let summary = HarnessSessionSummary(
      state: "limited", limit: LimitStatus(kind: .credit), stop: AgentStop(state: .stopped))
    #expect(HarnessRowText.status(summary) == .stopped)
  }

  @Test func aWorkingRowWithAStopPendingSaysSo() {
    let summary = HarnessSessionSummary(state: "working", stop: AgentStop(state: .pending))
    let row = HarnessAgentRow(info: Self.info, summary: summary).sidebarRow
    #expect(row.status == .working)
    #expect(row.note == "Working · held after this turn")
    let plain = HarnessAgentRow(
      info: Self.info, summary: HarnessSessionSummary(state: "working")
    ).sidebarRow
    #expect(plain.note == nil)
  }

  // MARK: An inactive agent with a listed stop (item 110258, scki 10.3.0)

  static func inactive(stop: AgentStop?, activeElsewhere: Bool = false) -> HarnessConversation {
    HarnessConversation(
      location: "ms", id: "2026-11-29-101010+1100-tabs", stamp: "2026-11-29-101010+1100",
      short: "tabs", activeElsewhere: activeElsewhere, stop: stop)
  }

  @Test func anInactiveRowWithAStopSaysHeld() {
    for state in [AgentStop.State.stopped, .pending] {
      let conversation = Self.inactive(stop: AgentStop(state: state))
      let row = HarnessInactiveRow(conversation: conversation).sidebarRow
      #expect(row.status == .stopped, "\(state)")
      #expect(row.note == "Held")
      #expect(row.label == "tabs, Held")
      #expect(HarnessRowText.inactiveDetail(conversation) == "Held")
    }
  }

  @Test func anInactiveRowWithNoStopStaysInactive() {
    for stop in [nil, AgentStop(state: .other("new"))] {
      let row = HarnessInactiveRow(conversation: Self.inactive(stop: stop)).sidebarRow
      #expect(row.status == .inactive)
      #expect(row.note == nil)
      #expect(row.label == "tabs, Inactive")
    }
  }

  @Test func activeElsewhereWinsOverAStop() {
    let conversation = Self.inactive(stop: AgentStop(state: .stopped), activeElsewhere: true)
    #expect(HarnessRowText.inactiveStatus(conversation) == .elsewhere)
    #expect(HarnessInactiveRow(conversation: conversation).sidebarRow.note == nil)
  }

  @Test func anInactiveRowsCarryOnIsLiveOnlyWhenStopped() {
    func live(_ stop: AgentStop?) -> [AgentStopItem] {
      AgentStopItem.items(canStopAgents: true).filter { $0.appliesWhileInactive(to: stop) }
    }
    #expect(live(AgentStop(state: .stopped)) == [.carryOn])
    #expect(live(AgentStop(state: .pending)) == [.carryOn])
    #expect(live(nil).isEmpty)
    #expect(live(AgentStop(state: .other("x"))).isEmpty)
    #expect(
      AgentStopItem.items(canStopAgents: false) == [.stopNow]
        && !AgentStopItem.stopNow.appliesWhileInactive(to: AgentStop(state: .stopped)),
      "an older hub takes no carry-on")
  }
}
