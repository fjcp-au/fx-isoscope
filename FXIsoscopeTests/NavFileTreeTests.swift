import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// A microspace's file tree from the harness's levels (isos-6): a section from a small tree
/// with one open level, "and N more", a refused folder, a gone one, hidden rows, folding, and
/// the rows the tree leaves to others.
@MainActor
struct NavFileTreeTests {
  /// Microspace `ms` at the root; its level open, holding a hidden `.git`, a folder `docs`
  /// (open, with a file and 3 rows past the cap), a refused `private`, a file `README.md`, an
  /// agent and a terminal.
  static func tree() -> NavTreeStore {
    var tree = NavTreeStore()
    tree.apply(.root(nodes: [NavNode(key: "ms", kind: .microspace, label: "ms", location: "ms")]))
    tree.apply(
      .microspace(
        location: "ms",
        nodes: [NavNode(key: "agent:ms|a1", kind: .agent, label: "engineer", id: "a1", session: "s1")]))
    tree.apply(
      .level(
        NavLevel(
          key: "ms",
          nodes: [
            NavNode(key: "ms/.git", kind: .directory, label: ".git", hidden: true),
            NavNode(key: "ms/docs", kind: .directory, label: "docs"),
            NavNode(key: "ms/private", kind: .directory, label: "private"),
            NavNode(key: "file:ms/README.md", kind: .file, label: "README.md", path: "README.md"),
            NavNode(key: "agent:ms|a1", kind: .agent, label: "engineer", id: "a1", session: "s1"),
            NavNode(key: "terminal:t1", kind: .terminal, label: "Shell 1", session: "t1"),
          ])))
    tree.apply(
      .level(
        NavLevel(
          key: "ms/docs",
          nodes: [NavNode(key: "file:ms/docs/plan.md", kind: .file, label: "plan.md", path: "docs/plan.md")],
          more: 3)))
    tree.apply(.level(NavLevel(key: "ms/private", denied: "Operation not permitted")))
    return tree
  }

  static let open: Set<String> = ["ms", "ms/docs", "ms/private"]

  @Test func aSectionFromATreeWithOneOpenLevel() {
    let rows = NavFileTree.rows(Self.tree(), microspace: "ms", open: Self.open)
    #expect(rows.map(\.kind) == [
      .folder(name: ".git", path: ".git", key: "ms/.git", isOpen: false, isMicrospace: false),
      .folder(name: "docs", path: "docs", key: "ms/docs", isOpen: true, isMicrospace: false),
      .file(name: "plan.md", path: "docs/plan.md"),
      .more(3, path: "docs"),
      .folder(name: "private", path: "private", key: "ms/private", isOpen: true, isMicrospace: false),
      .denied("Operation not permitted", path: "private"),
      .file(name: "README.md", path: "README.md"),
    ])
    #expect(rows.map(\.depth) == [0, 0, 1, 1, 0, 1, 0])
    #expect(rows.map(\.hidden) == [true, false, false, false, false, false, false])
    #expect(Set(rows.map(\.id)).count == rows.count, "ids are unique")
  }

  /// A folder gone from the disk: its own level comes back `missing` (the store forgets it),
  /// and its parent's level comes again without it, which is what drops its row.
  @Test func aGoneFolderGoesWithItsParentsLevel() {
    var tree = NavTreeStore()
    tree.apply(.root(nodes: [NavNode(key: "ms", kind: .microspace, label: "ms", location: "ms")]))
    tree.apply(.level(NavLevel(key: "ms", nodes: [NavNode(key: "ms/old", kind: .directory, label: "old")])))
    tree.apply(.level(NavLevel(key: "ms/old", nodes: [])))
    #expect(NavFileTree.rows(tree, microspace: "ms", open: ["ms", "ms/old"]).count == 1)
    tree.apply(.level(NavLevel(key: "ms/old", missing: true)))
    tree.apply(.level(NavLevel(key: "ms", nodes: [])))
    #expect(NavFileTree.rows(tree, microspace: "ms", open: ["ms", "ms/old"]).isEmpty)
  }

  @Test func aClosedFolderShowsNoRows() {
    let rows = NavFileTree.rows(Self.tree(), microspace: "ms", open: ["ms"])
    #expect(!rows.contains { $0.kind == .file(name: "plan.md", path: "docs/plan.md") })
    #expect(!rows.contains { if case .more = $0.kind { true } else { false } })
  }

  @Test func beforeItsLevelTheOutlineStands() {
    var tree = NavTreeStore()
    tree.apply(.root(nodes: [NavNode(key: "ms", kind: .microspace, label: "ms", location: "ms")]))
    tree.apply(
      .microspace(
        location: "ms",
        nodes: [
          NavNode(
            key: "file:ms/notes.md", kind: .file, label: "notes.md",
            children: [NavNode(key: "agent:ms|n", kind: .agent, label: "notes.md", id: "n")],
            path: "notes.md")
        ]))
    #expect(
      NavFileTree.rows(tree, microspace: "ms", open: ["ms"]).map(\.kind)
        == [.file(name: "notes.md", path: "notes.md")])
  }

  @Test func foldingClosesEveryOpenFolderBelow() {
    var tree = Self.tree()
    tree.apply(
      .level(NavLevel(key: "ms/docs", nodes: [NavNode(key: "ms/docs/specs", kind: .directory, label: "specs")])))
    let open: Set<String> = ["ms", "ms/docs", "ms/docs/specs", "ms/private"]
    #expect(Set(NavFileTree.openKeys(tree, under: "ms/docs", open: open)) == ["ms/docs", "ms/docs/specs"])
    #expect(NavFileTree.openKeys(tree, under: "ms/.git", open: open).isEmpty, "not open")
  }

  @Test func andNMore() {
    #expect(NavFileTree.moreLabel(3) == "and 3 more")
  }

  /// The shared scratch microspace's tree leaves out its notes folder, what is in it, and a
  /// line about it (isos-9).
  @Test func theSharedMicrospacesTreeLeavesOutTheNotesFolder() {
    let rows = [
      NavFileTree.Row(
        id: "a", depth: 0, kind: .folder(name: "notes", path: "notes", key: "n", isOpen: true, isMicrospace: false)),
      NavFileTree.Row(id: "b", depth: 1, kind: .file(name: "a.md", path: "notes/a.md")),
      NavFileTree.Row(id: "m", depth: 1, kind: .more(2, path: "notes")),
      NavFileTree.Row(id: "c", depth: 0, kind: .file(name: "plan.md", path: "plan.md")),
      NavFileTree.Row(id: "d", depth: 0, kind: .denied("No.", path: "docs")),
      NavFileTree.Row(id: "r", depth: 0, kind: .more(1, path: "")),
    ]
    #expect(HarnessScreen.treeRows(rows, sharedScratch: true).map(\.id) == ["c", "d", "r"])
    #expect(HarnessScreen.treeRows(rows, sharedScratch: false).count == rows.count)
  }

  /// Item 142248: a closed file the tree lists has one row, its agents under it.
  @Test func aFileTheTreeListsTakesItsClosedFile() {
    let rows = NavFileTree.rows(Self.tree(), microspace: "ms", open: Self.open)
    typealias ViewerEntry = HarnessScreen.ViewerEntry
    let readme = ViewerEntry(
      info: ViewerEntry.closedFileInfo(path: "README.md", location: "ms"), path: "README.md")
    let other = ViewerEntry(
      info: ViewerEntry.closedFileInfo(path: "gone.md", location: "ms"), path: "gone.md")
    let placed = HarnessScreen.placingClosedFiles([readme, other], treeRows: rows)
    #expect(placed.inTree.keys.sorted() == ["README.md"])
    #expect(placed.standIns.map(\.path) == ["gone.md"])
  }

  @Test func theFindersOrderIsCaseInsensitiveWithNaturalNumbers() {
    let names = ["file10", "File2", "apple", "Banana", "file1"]
    #expect(names.sorted(by: NavFileTree.finderPrecedes) == ["apple", "Banana", "file1", "File2", "file10"])
  }

  /// Microspace `ms` holding a link to a file, a link to a folder and a broken link (item
  /// 084229): each comes as a file row.
  static func linkTree() -> NavTreeStore {
    var tree = NavTreeStore()
    tree.apply(.root(nodes: [NavNode(key: "ms", kind: .microspace, label: "ms", location: "ms")]))
    tree.apply(
      .level(
        NavLevel(
          key: "ms",
          nodes: [
            NavNode(
              key: "file:ms/notes", kind: .file, label: "notes", path: "notes",
              link: NavLink(to: "/Users/me/notes.md")),
            NavNode(
              key: "file:ms/shared", kind: .file, label: "shared", path: "shared",
              link: NavLink(to: "/Users/me/shared", folder: true)),
            NavNode(
              key: "file:ms/old", kind: .file, label: "old", path: "old",
              link: NavLink(to: "/Users/me/old.md", gone: true)),
            NavNode(key: "file:ms/plain.md", kind: .file, label: "plain.md", path: "plain.md"),
          ])))
    return tree
  }

  @Test func aLinkToAFileShowsAFileWithTheArrow() throws {
    let rows = NavFileTree.rows(Self.linkTree(), microspace: "ms", open: ["ms"])
    let link = try #require(rows.first(where: { $0.kind == .file(name: "notes", path: "notes") })?.link)
    #expect(NavFileTree.fileSymbol(link: link) == "doc.text")
    #expect(NavFileTree.linkLine(link) == "Link to /Users/me/notes.md")
    #expect(NavFileTree.linkBadge == "arrow.up.right")
  }

  @Test func aLinkToAFolderShowsAFolderWithTheArrow() throws {
    let rows = NavFileTree.rows(Self.linkTree(), microspace: "ms", open: ["ms"])
    let row = try #require(rows.first(where: { $0.kind == .file(name: "shared", path: "shared") }))
    let link = try #require(row.link)
    #expect(NavFileTree.fileSymbol(link: link) == "folder")
    #expect(NavFileTree.linkLine(link) == "Link to /Users/me/shared")
  }

  @Test func aBrokenLinkSaysItsOriginalIsGone() throws {
    let rows = NavFileTree.rows(Self.linkTree(), microspace: "ms", open: ["ms"])
    let link = try #require(rows.first(where: { $0.kind == .file(name: "old", path: "old") })?.link)
    #expect(NavFileTree.linkLine(link) == "Its original isn't on disk")
  }

  @Test func aPlainFileHasNoLink() throws {
    let rows = NavFileTree.rows(Self.linkTree(), microspace: "ms", open: ["ms"])
    let row = try #require(rows.first(where: { $0.kind == .file(name: "plain.md", path: "plain.md") }))
    #expect(row.link == nil)
    #expect(NavFileTree.fileSymbol(link: nil) == "doc.text")
  }

  @Test func aLinksPathFromDiskIsShownSafely() {
    #expect(NavFileTree.linkLine(NavLink()) == "Link")
    #expect(NavFileTree.linkLine(NavLink(to: "/a\u{1B}[31m/b\n")) == "Link to /a[31m/b")
    let long = "/" + String(repeating: "x", count: 2000)
    #expect(
      NavFileTree.linkLine(NavLink(to: long))
        == "Link to /" + String(repeating: "x", count: NavFileTree.linkTargetMax - 1))
  }

  @Test func aFileConversationRecordsItsFile() throws {
    let line = #"""
      {"type":"conversations","req":"c1","items":[{"location":"ms","id":"2026-11-05-100000+1100-x","stamp":"2026-11-05-100000+1100","short":"x","active_elsewhere":false,"about":{"kind":"file","path":"docs/a.md","file_id":"f1"}}]}
      """#
    guard case .conversations(_, let items)? = HarnessMessage(line: line) else {
      Issue.record("not a conversations reply")
      return
    }
    let conversation = try #require(items.first)
    #expect(conversation.isAbout(file: "docs/a.md"))
    #expect(!conversation.isAbout(file: "docs/b.md"))
  }
}
