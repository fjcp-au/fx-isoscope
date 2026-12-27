import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Drilling down through the macrospace a level at a time (item 145158): the preview's row
/// budget, what a level lists, and what a folder's icon rolls up.
@MainActor
struct DrillDownTests {
  private static func session(_ id: String, _ state: String) -> HarnessSessionInfo {
    HarnessSessionInfo(
      session: id, kind: "agent", location: "a", watchers: 1,
      summary: HarnessSessionSummary(state: state))
  }

  private static var outline: NavSections { NavSections(NavSectionsTests.tree()) }

  private static func group(_ sessions: [HarnessSessionInfo]) -> HarnessScreen.LocationGroup {
    var group = HarnessScreen.LocationGroup(location: "a")
    group.sessions = sessions
    return group
  }

  // MARK: The row budget

  @Test func aBudgetIsSpentInOrderAndNeverOverdrawn() {
    var budget = DrillRows.Budget(5)
    #expect(budget.take([1, 2, 3]) == [1, 2, 3])
    #expect(budget.take([4, 5, 6]) == [4, 5])
    #expect(budget.take([7]).isEmpty)
    var unlimited = DrillRows.Budget(nil)
    #expect(unlimited.take(Array(0..<50)).count == 50)
  }

  @Test func aPlaceIsALevelByItsPath() {
    #expect(DrillRows.sits(nil, at: ""))
    #expect(DrillRows.sits(".", at: ""))
    #expect(DrillRows.sits("docs", at: "docs"))
    #expect(!DrillRows.sits("docs/x", at: "docs"))
    #expect(DrillRows.isUnder("docs/x", folder: "docs"))
    #expect(!DrillRows.isUnder("docsy", folder: "docs"))
  }

  // MARK: What a level lists

  @Test func theFileViewListsOnlyTheFoldersOwnAgents() {
    let group = Self.group([Self.session("s-deep", "idle"), Self.session("s2", "idle")])
    let root = HarnessScreen.levelContent(
      group, path: "", view: .allFiles, outline: Self.outline, treeRows: [], sharedScratch: false,
      limit: nil)
    let docs = HarnessScreen.levelContent(
      group, path: "docs", view: .allFiles, outline: Self.outline, treeRows: [],
      sharedScratch: false, limit: nil)
    #expect(root.sessions.map(\.session) == ["s2"], "s-deep sits in docs")
    #expect(docs.sessions.map(\.session) == ["s-deep"])
  }

  @Test func theOtherViewsListEveryAgentOfTheMicrospaceFlat() {
    let group = Self.group([Self.session("s-deep", "idle"), Self.session("s2", "idle")])
    let all = HarnessScreen.levelContent(
      group, path: "", view: .all, outline: Self.outline, treeRows: [], sharedScratch: false,
      limit: nil)
    #expect(all.sessions.count == 2)
  }

  @Test func aLimitHoldsAtMostThatManyRows() {
    let many = (0..<9).map { Self.session("s\($0)", "idle") }
    let preview = HarnessScreen.levelContent(
      Self.group(many), path: "", view: .all, outline: nil, treeRows: [],
      sharedScratch: false, limit: 5)
    #expect(preview.sessions.count == 5)
    let full = HarnessScreen.levelContent(
      Self.group(many), path: "", view: .all, outline: nil, treeRows: [],
      sharedScratch: false, limit: nil)
    #expect(full.sessions.count == 9)
  }

  @Test func aMicrospacesFolderIsWhereNewMicrospaceStarts() {
    #expect(HarnessScreen.parentFolder(of: "scopes/fx-isoscope") == "scopes")
    #expect(HarnessScreen.parentFolder(of: "a/b/c") == "a/b")
    #expect(HarnessScreen.parentFolder(of: "notes") == nil, "a root microspace has no folder")
  }

  @Test func macromailRisesAboveTheMicrospacesOnlyWithMailHeld() {
    let rows: [ServicesGroup.Row] = [.macromail, .resuming]
    #expect(HarnessScreen.newsRows(of: rows, held: 0) == [.resuming])
    #expect(HarnessScreen.newsRows(of: rows, held: nil) == [.resuming])
    #expect(HarnessScreen.newsRows(of: rows, held: 3) == [.macromail, .resuming])
    #expect(HarnessScreen.newsRows(of: [.macromail], held: 0).isEmpty)
  }

  @Test func anItemsStackIsEachLevelAboveItTopFirst() {
    let id = UUID()
    let deep = HarnessLevelRef.chain(
      pairingID: id, location: "scopes/a", microspaceTitle: "a", place: "docs/notes")
    #expect(deep.map(\.path) == ["", "docs", "docs/notes"])
    #expect(deep.map(\.title) == ["a", "docs", "notes"])
    #expect(deep.allSatisfy { $0.key == nil && $0.location == "scopes/a" })
    let top = HarnessLevelRef.chain(
      pairingID: id, location: "scopes/a", microspaceTitle: "a", place: nil)
    #expect(top.map(\.path) == [""], "an item at the root has only the microspace above it")
  }

  @Test func aRouteNamesTheAgentSessionToBuildTheStackFor() {
    let ref = HarnessSessionRef(pairingID: UUID(), session: "s1")
    #expect(RootView.session(of: .agent(ref)) == ref)
    #expect(RootView.session(of: .shell(HarnessShellTarget(ref: ref, shell: "x"))) == ref)
    #expect(RootView.session(of: .macromail(HarnessMacromailRef(pairingID: ref.pairingID))) == nil)
  }

  @Test func aScratchAgentGetsNoLevelsAboveIt() {
    let window = UUID()
    let scratch = "/Users/me/scratch/scratch-20261110-0930"
    #expect(
      RootView.buildsStack(
        location: "scopes/fx-isoscope", window: window, scratchWindow: UUID(),
        scratchLocations: [scratch]),
      "a microspace's agent: its levels")
    #expect(
      !RootView.buildsStack(
        location: scratch, window: window, scratchWindow: nil, scratchLocations: [scratch]),
      "a scratch row another window of its Mac serves: none")
    #expect(
      !RootView.buildsStack(
        location: "scratch-20261110-0930", window: window, scratchWindow: window,
        scratchLocations: []),
      "the scratch window's own agent: none")
  }

  // MARK: A folder's roll-up

  @Test func aFoldersStateIsTheHighestOfItsChildren() {
    let sessions = [Self.session("s-deep", "working"), Self.session("s2", "idle")]
    let summaries = Dictionary(uniqueKeysWithValues: sessions.map { ($0.session, $0.summary!) })
    let docs = HarnessScreen.folderRollUp(
      location: "a", path: "docs", sessions: sessions, summaries: summaries, outline: Self.outline)
    let quiet = HarnessScreen.folderRollUp(
      location: "a", path: "docs", sessions: [sessions[1]], summaries: summaries,
      outline: Self.outline)
    #expect(docs.level2 != quiet.level2, "the working agent in docs lifts the folder")
  }

  // MARK: An agent's screen (070313)

  /// 013930: an agent's screen holds its own things only, never the agents it started.
  @Test func anAgentsScreenListsNoOtherAgents() {
    #expect(HarnessScreen.agentScreenSections(shells: false, reminders: false) == [.conversation])
    #expect(
      HarnessScreen.agentScreenSections(shells: true, reminders: true)
        == [.conversation, .shells, .reminders])
    #expect(
      HarnessScreen.agentScreenSections(shells: false, reminders: true)
        == [.conversation, .reminders])
  }

  @Test func thePhonesFiltersAreScopekitsOrderWithoutSelected() {
    // Scopekit's order (144915 puts Needs attention first): the phone keeps no list of its own.
    #expect(AgentFilter.phoneFilters == [.attention, .active, .all, .allFiles])
    #expect(
      AgentFilter.phoneFilters.map(\.phoneTitle)
        == ["Needs attention", "Active agents", "All agents", "All files"])
  }
}
