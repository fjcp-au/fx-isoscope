import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The list's sections from the harness's outline (isos-5, fx-agents-arch's
/// `2026-12-04-tree-on-expand-design.md`): which microspace and folder each agent sits in, the
/// outline's order, and the listing drawn from it.
@MainActor
struct NavSectionsTests {
  /// A small outline: a folder `tools` holding microspace `tools/b`, and microspace `a` at the
  /// root; `a`'s own rows (its `nav-microspace`) hold a directory `docs` with an agent in it,
  /// then two agents at its root, Finder's order (`item 2` before `item 10`).
  static func tree() -> NavTreeStore {
    var tree = NavTreeStore()
    tree.apply(
      .root(nodes: [
        NavNode(key: "a", kind: .microspace, label: "a", location: "a"),
        NavNode(
          key: "tools", kind: .folder, label: "tools",
          children: [NavNode(key: "tools/b", kind: .microspace, label: "b", location: "tools/b")]),
      ]))
    tree.apply(
      .microspace(
        location: "a",
        nodes: [
          NavNode(
            key: "a/docs", kind: .directory, label: "docs",
            children: [
              NavNode(
                key: "agent:a|d1", kind: .agent, label: "deep",
                children: [
                  NavNode(key: "shell:s-deep|1", kind: .shell, label: "zsh", session: "s-deep")
                ],
                id: "d1", session: "s-deep")
            ]),
          NavNode(key: "agent:a|i2", kind: .agent, label: "item 2", id: "i2", session: "s2"),
          NavNode(key: "agent:a|i10", kind: .agent, label: "item 10", id: "i10"),
          NavNode(key: "terminal:t1", kind: .terminal, label: "Terminal", session: "t1"),
        ]))
    tree.apply(
      .microspace(
        location: "tools/b",
        nodes: [
          NavNode(
            key: "file:tools/b/notes/plan.md", kind: .file, label: "plan.md",
            children: [
              NavNode(key: "agent:tools/b|f1", kind: .agent, label: "plan", id: "f1", session: "s-file")
            ],
            path: "notes/plan.md")
        ]))
    return tree
  }

  @Test func microspacesInTheOutlinesOrder() {
    let sections = NavSections(Self.tree())
    #expect(sections.microspaces == ["a", "tools/b"])
    #expect(sections.microspaceKeys["tools/b"] == "tools/b")
  }

  @Test func agentsInTheirMicrospaceAndFolder() {
    let sections = NavSections(Self.tree())
    #expect(sections.agentPlace(id: "d1", at: "a")?.microspace == "a")
    #expect(sections.agentPlace(id: "d1", at: "a")?.place.folder == "docs")
    #expect(sections.sessionFolders["s-deep"] == "docs")
    #expect(sections.agentPlace(id: "i2", at: "a")?.place.folder == nil, "at the microspace's root")
    #expect(sections.sessionLocations["s-file"] == "tools/b")
    #expect(sections.sessionFolders["s-file"] == "notes", "a file's agent sits in its file's folder")
    #expect(sections.sessionLocations["t1"] == nil, "terminals are left out")
    #expect(sections.sessionLocations["shell:s-deep|1"] == nil)
  }

  @Test func agentsRankInTheOutlinesOrder() {
    let sections = NavSections(Self.tree())
    let ids = ["i10", "f1", "i2", "d1"]
    #expect(NavSections.ordered(ids) { sections.agentPlace(id: $0, at: "a")?.place.rank } == ["d1", "i2", "i10", "f1"])
    #expect(
      NavSections.ordered(["new", "i10", "old", "d1"]) {
        sections.agentPlace(id: $0, at: "a")?.place.rank
      }
        == ["d1", "i10", "new", "old"], "one the outline doesn't hold keeps its order, last")
  }

  /// 110750: a package's id is its path in its microspace, so `reviewer.agent` is in every
  /// microspace; each keeps its own place, and a conversation not in the outline's holder
  /// stays where its own location says.
  @Test func theSameIdInTwoMicrospacesKeepsEachPlace() {
    var tree = NavTreeStore()
    tree.apply(
      .root(nodes: [
        NavNode(key: "arch", kind: .microspace, label: "arch", location: "arch"),
        NavNode(key: "isos", kind: .microspace, label: "isos", location: "isos"),
      ]))
    for location in ["arch", "isos"] {
      tree.apply(
        .microspace(
          location: location,
          nodes: [
            NavNode(
              key: "agent:\(location)|reviewer", kind: .agent, label: "reviewer",
              id: "reviewer.agent")
          ]))
    }
    let sections = NavSections(tree)
    #expect(sections.agentPlace(id: "reviewer.agent", at: "arch")?.microspace == "arch")
    #expect(sections.agentPlace(id: "reviewer.agent", at: "isos")?.microspace == "isos")
    #expect(sections.agentPlace(id: "reviewer.agent", at: "macs") == nil, "ambiguous, none is macs")
  }

  @Test func anEmptyTreeHasNoSections() {
    #expect(NavSections(NavTreeStore()).isEmpty)
    #expect(NavSections().isEmpty)
  }

  // MARK: The listing from the outline

  private static func conversation(_ id: String, at location: String, starred: Bool = false)
    -> HarnessConversation
  {
    var found = HarnessConversation(location: location, id: id, stamp: id, short: id)
    found.isStarred = starred
    return found
  }

  /// With an outline, an agent sits where the outline puts it, and the agents keep its order:
  /// nothing starred comes first (4 Dec).
  @Test func theListingTakesTheOutlinesPlacesAndOrder() {
    let sections = NavSections(Self.tree())
    let deep = HarnessSessionInfo(
      session: "s-deep", kind: HarnessKinds.agent, location: "a/docs", watchers: 0)
    let two = HarnessSessionInfo(session: "s2", kind: HarnessKinds.agent, location: "a", watchers: 0)
    let listing = HarnessScreen.listing(
      sessions: [two, deep], mail: [:],
      inactive: [Self.conversation("i10", at: "a", starred: true)],
      folders: [], anonymous: false, view: .allFiles, outline: sections)
    let a = listing.groups.first { $0.location == "a" }
    #expect(a?.sessions.map(\.session) == ["s-deep", "s2"])
    #expect(a?.inactive.map(\.id) == ["i10"])
    #expect(!listing.groups.contains { $0.location == "a/docs" }, "no section for its folder")
  }

  /// 110750: `reviewer.agent` is in arch and in isos; with All agents, each stays in its own
  /// section (every copy was put under the first microspace that held the id).
  @Test func sameIdInTwoMicrospacesListsUnderEach() {
    var tree = NavTreeStore()
    tree.apply(
      .root(nodes: [
        NavNode(key: "arch", kind: .microspace, label: "arch", location: "arch"),
        NavNode(key: "isos", kind: .microspace, label: "isos", location: "isos"),
      ]))
    for location in ["arch", "isos"] {
      tree.apply(
        .microspace(
          location: location,
          nodes: [
            NavNode(
              key: "agent:\(location)|reviewer", kind: .agent, label: "reviewer",
              id: "reviewer.agent")
          ]))
    }
    let listing = HarnessScreen.listing(
      sessions: [], mail: [:],
      inactive: [
        Self.conversation("reviewer.agent", at: "arch"),
        Self.conversation("reviewer.agent", at: "isos"),
      ],
      folders: [], anonymous: false, view: .allFiles, outline: NavSections(tree))
    #expect(listing.groups.first { $0.location == "arch" }?.inactive.count == 1)
    #expect(listing.groups.first { $0.location == "isos" }?.inactive.count == 1)
  }

  /// Without one (an older harness), starred agents still come first.
  @Test func withoutAnOutlineStarredComeFirst() {
    let listing = HarnessScreen.listing(
      sessions: [], mail: [:],
      inactive: [Self.conversation("x", at: "a"), Self.conversation("y", at: "a", starred: true)],
      folders: [], anonymous: false, view: .allFiles)
    #expect(listing.groups.first?.inactive.map(\.id) == ["y", "x"])
  }

  @Test func aDirectoryHeadingFromTheOutline() {
    let sections = NavSections(Self.tree())
    #expect(HarnessScreen.place("s-deep", outline: sections) == "docs")
    #expect(HarnessScreen.place("s2", outline: sections) == nil)
  }

  /// 153922: the package's folder is the only place; a session the outline lacks, or no
  /// outline at all, is the microspace's root (the summary's home and cwd place nothing).
  @Test func aSessionTheOutlineLacksSitsAtTheRoot() {
    let sections = NavSections(Self.tree())
    #expect(HarnessScreen.place("s-unknown", outline: sections) == nil)
    #expect(HarnessScreen.place("s-deep", outline: nil) == nil)
  }

  @Test func locationsInFindersOrder() {
    let sorted = ["tools-x", "item 10", "tools/extra", "Item 2", "tools"].sorted(
      by: HarnessScreen.locationPrecedes)
    #expect(sorted == ["Item 2", "item 10", "tools", "tools/extra", "tools-x"])
  }
}
