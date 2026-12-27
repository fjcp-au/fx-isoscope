import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Switching shared windows comes back where the user was in each, and stays there (arch
/// backlog 20261108103830): the stack he left a window with is the one it returns with.
struct WindowStacksTests {
  private let one = UUID()
  private let two = UUID()

  @Test func eachWindowsStackSurvivesSwitchingBackAndForth() {
    var stacks = WindowStacks<[String]>()
    // In window one, a session open; to window two, not seen yet: its root.
    var path = stacks.switching(from: one, leaving: ["session-a"], to: two, empty: [])
    #expect(path == [])
    // A session open in two too; back to one, then two again, twice over.
    path = stacks.switching(from: two, leaving: ["session-b"], to: one, empty: [])
    #expect(path == ["session-a"])
    path = stacks.switching(from: one, leaving: path, to: two, empty: [])
    #expect(path == ["session-b"])
    path = stacks.switching(from: two, leaving: path, to: one, empty: [])
    #expect(path == ["session-a"])
  }

  @Test func whereTheUserWentSinceIsWhatsKept() {
    var stacks = WindowStacks<[String]>()
    _ = stacks.switching(from: one, leaving: ["session-a"], to: two, empty: [])
    _ = stacks.switching(from: two, leaving: [], to: one, empty: [])
    // Back at one's root, then another session: that's what two's return brings back.
    _ = stacks.switching(from: one, leaving: ["session-c", "folder"], to: two, empty: [])
    #expect(stacks.switching(from: two, leaving: [], to: one, empty: []) == ["session-c", "folder"])
  }

  @Test func noWindowAnyMoreShowsTheEmptyStack() {
    var stacks = WindowStacks<[String]>()
    #expect(stacks.switching(from: one, leaving: ["session-a"], to: nil, empty: []) == [])
    #expect(stacks.stack(for: one) == ["session-a"])
  }

  @Test func aForgottenWindowsStackGoes() {
    var stacks = WindowStacks<[String]>()
    _ = stacks.switching(from: one, leaving: ["session-a"], to: two, empty: [])
    stacks.keep(only: [two])
    #expect(stacks.stack(for: one) == nil)
    #expect(stacks.switching(from: two, leaving: [], to: one, empty: []) == [])
  }
}

/// No root row and no mover row on a harness's screen (12 Nov).
struct NoRootRowTests {
  private func info(_ session: String, _ kind: String, _ location: String) -> HarnessSessionInfo {
    HarnessSessionInfo(session: session, kind: kind, location: location, watchers: 0)
  }

  private let folders = [
    HarnessMicrospace(location: ".", name: "fx-agents"),
    HarnessMicrospace(location: "fx-root", name: "fx-root"),
    HarnessMicrospace(location: "scopes/a", name: "a"),
  ]

  @Test(arguments: [AgentFilter.active, .all, .allFiles])
  func neitherIsListed(view: AgentFilter) {
    let listing = HarnessScreen.listing(
      sessions: [info("m1", HarnessKinds.mover, "."), info("s1", HarnessKinds.agent, "scopes/a")],
      mail: [:], inactive: [], folders: folders, anonymous: false, view: view)
    #expect(!listing.groups.contains { $0.location == "." })
    #expect(!listing.groups.flatMap(\.sessions).contains { $0.kind == HarnessKinds.mover })
    #expect(listing.groups.contains { $0.location == "scopes/a" })
  }

  @Test func theMicrospacesInTheRootStayFirst() {
    let listing = HarnessScreen.listing(
      sessions: [info("m1", HarnessKinds.mover, ".")], mail: [:], inactive: [],
      folders: folders, anonymous: false, view: .allFiles)
    let panels = HarnessScreen.listPanels(listing.groups)
    #expect(panels.first?.id == "fx-root")
    #expect(panels.dropFirst().first?.id == "folder:scopes", "its folder keeps its row")
  }

  @Test func aSessionAtTheRootIsStillListed() {
    let listing = HarnessScreen.listing(
      sessions: [info("m1", HarnessKinds.mover, "."), info("s1", HarnessKinds.agent, ".")],
      mail: [:], inactive: [], folders: folders, anonymous: false, view: .allFiles)
    #expect(listing.groups.first { $0.location == "." }?.sessions.map(\.session) == ["s1"])
  }

  @Test func theMiniatureFollows() {
    let listing = HarnessScreen.listing(
      sessions: [info("m1", HarnessKinds.mover, ".")], mail: [:], inactive: [],
      folders: folders, anonymous: false, view: .allFiles)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx-agents", maxRows: 9)
    #expect(!rows.shown.contains { $0.kind == .heading("fx-agents") })
  }
}
