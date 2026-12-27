import Foundation
import MacroHarness
import MacsSharedCore

/// A microspace's folders and files as the list draws them, from the harness's levels (isos-6,
/// fx-agents-arch's `2026-12-04-tree-on-expand-design.md`): each row opened is a `nav-open`,
/// answered with a `nav-level` (scopekit's `NavTreeStore`); a folder's rows show once it is
/// open. The hub lists, orders, caps and hides; the phone only draws.
///
/// - **Left out:** agents, shells, reminders and terminals (the list draws the agents from
///   the sessions and conversations, and leaves the Mac's terminals out); a file's agents
///   hang under its row as before (`HarnessScreen.placingClosedFiles`).
/// - **No spinner** while a level loads: the outline's rows stand until it comes.
/// - **`denied`** is a greyed line with the reason, in the folder's place; **`more`** is an
///   "and N more" line, which can't be selected.
/// - **A gone folder:** its level comes back `missing` and the store forgets it (the connection
///   forgets its key too); the parent's level, sent again without it, drops its row.
/// - **Hidden rows** come only while Show Hidden Files is on (`nav-hidden`), and are dimmed.
/// - **Paths** inside the microspace: a file's own `path`; a folder's, its rows' labels joined
///   (keys are opaque).
/// - **Links** (item 084229, fx-agents-arch's `docs/2026-12-05-link-arrow-design.md`): a file
///   row that is a symbolic link or a Finder alias carries maha's `link`; it is drawn with an
///   arrow, and a tap shows where it leads (`linkLine`) instead of opening it. The hub decides
///   what is a link; the phone only draws.
enum NavFileTree {
  struct Row: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
      /// A folder (or a microspace inside this one): `key` opens its level.
      case folder(name: String, path: String, key: String, isOpen: Bool, isMicrospace: Bool)
      case file(name: String, path: String)
      /// The rows past the hub's cap, left out of the level `path` names.
      case more(Int, path: String)
      /// macOS refused the folder at `path`: the reason, greyed.
      case denied(String, path: String)
    }
    var id: String
    /// Below the microspace's row: 0 for its own entries.
    var depth: Int
    var kind: Kind
    /// A dot file, a git-ignored path or one under an ignored folder: drawn dimmed.
    var hidden: Bool = false
    /// Where a file row's symbolic link or alias leads; nil for any other row.
    var link: NavLink? = nil

    /// The path the row is at, or is about (a `more` or `denied` line: its folder's).
    var path: String {
      switch kind {
      case .folder(_, let path, _, _, _), .file(_, let path), .more(_, let path), .denied(_, let path):
        return path
      }
    }
  }

  /// The rows under the microspace whose row is `key`: its level's (or the outline's, until the
  /// level comes), and below each folder in `open` its own, indented.
  static func rows(_ tree: NavTreeStore, microspace key: String, open: Set<String>) -> [Row] {
    rows(tree, key: key, path: "", depth: 0, open: open)
  }

  /// One level's rows alone (the drill-down's level screen, 145158): the entries of the row
  /// `key`, at `path`, in the hub's order, folders and files together; a folder is only a row,
  /// which pushes its own screen.
  static func level(_ tree: NavTreeStore, key: String, path: String) -> [Row] {
    rows(tree, key: key, path: path, depth: 0, open: [])
  }

  private static func rows(
    _ tree: NavTreeStore, key: String, path: String, depth: Int, open: Set<String>
  ) -> [Row] {
    let level = tree.levels[key]
    if let denied = level?.denied {
      return [Row(id: key + "\u{1F}denied", depth: depth, kind: .denied(denied, path: path))]
    }
    var out: [Row] = []
    for node in tree.children(of: key) {
      switch node.kind {
      case .directory, .folder, .microspace:
        let here = join(path, node.label)
        let isOpen = open.contains(node.key)
        out.append(
          Row(
            id: node.key, depth: depth,
            kind: .folder(
              name: node.label, path: here, key: node.key, isOpen: isOpen,
              isMicrospace: node.kind == .microspace),
            hidden: node.hidden))
        if isOpen { out += rows(tree, key: node.key, path: here, depth: depth + 1, open: open) }
      case .file:
        out.append(
          Row(
            id: node.key, depth: depth,
            kind: .file(name: node.label, path: node.path ?? join(path, node.label)),
            hidden: node.hidden, link: node.link))
      case .agent, .shell, .reminder, .terminal:
        continue
      }
    }
    if let more = level?.more, more > 0 {
      out.append(Row(id: key + "\u{1F}more", depth: depth, kind: .more(more, path: path)))
    }
    return out
  }

  /// The open keys at or below `key`, as `open` holds them: closing a folder closes them all.
  static func openKeys(_ tree: NavTreeStore, under key: String, open: Set<String>) -> [String] {
    guard open.contains(key) else { return [] }
    var found = [key]
    for node in tree.children(of: key) where open.contains(node.key) {
      found += openKeys(tree, under: node.key, open: open)
    }
    return found
  }

  /// The badge on a link's symbol, the phone's Finder arrow.
  static let linkBadge = "arrow.up.right"

  /// A file row's symbol: a folder's for a link to a folder (a leaf row all the same), else
  /// the file symbol.
  static func fileSymbol(link: NavLink?) -> String {
    link?.folder == true ? "folder" : "doc.text"
  }

  /// The longest link target the phone shows, `PATH_MAX`.
  static let linkTargetMax = 1024

  /// The line a tap on a link shows, as the Mac's tooltip: where it leads, that its original
  /// is gone, or "Link" alone when the alias holds no path. The path comes from the disk, so
  /// it is shown through `UntrustedText`.
  static func linkLine(_ link: NavLink) -> String {
    if link.gone { return "Its original isn't on disk" }
    guard let to = UntrustedText.display(link.to, max: linkTargetMax) else { return "Link" }
    return "Link to \(to)"
  }

  /// "and 3 more": the line for the rows past the cap.
  static func moreLabel(_ count: Int) -> String { "and \(count) more" }

  /// A path joined to a name: `docs` and `a.md` make `docs/a.md`.
  static func join(_ path: String, _ name: String) -> String {
    path.isEmpty ? name : path + "/" + name
  }

  /// The Finder's name order, scopekit's `NavOrder.natural` (the tree's one order):
  /// case-insensitive, numbers in natural order (`file2` before `file10`); for the lists the
  /// phone sorts itself (a repo's files, the folders a new microspace can go in). The tree's
  /// order is the hub's.
  static func finderPrecedes(_ a: String, _ b: String) -> Bool {
    NavOrder.natural(a, b) == .orderedAscending
  }
}
