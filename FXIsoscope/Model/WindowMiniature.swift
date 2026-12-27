import Foundation
import MacroHarness
import MacsSharedCore

/// The lines of a shared window's miniature in the switcher's card, in the list's order
/// and as the window's view lists them (`HarnessScreen.listing`, laid out by
/// `HarnessScreen.listPanels`, the Mac's tree): each folder's name, each microspace's name,
/// indented by their depth in the tree, then its agent sessions and terminals with their status, its viewers, and its inactive
/// conversations, dimmed; cut off at a fixed number of lines. A microspace folded on the
/// list still shows its sessions here: the card is a glance at what's running. Kept out
/// of the view so it can be tested.
enum WindowMiniature {
  struct Row: Identifiable, Equatable {
    enum Kind: Equatable {
      /// A folder holding microspaces: its own name.
      case folder(String)
      /// A microspace (or the macrospace's root, or a "(no macrospace)" window's folder):
      /// its name.
      case heading(String)
      /// A live session: an agent session or terminal, with its status.
      case session(String, SessionStatusKind)
      /// A viewer: a file shown, no status.
      case viewer(String)
      /// A session on a file the phone doesn't open (an editor): drawn dimmed.
      case file(String)
      /// A conversation with no session on it: drawn dimmed.
      case inactive(String)
    }
    let id: String
    let kind: Kind
    /// How deep in the list's tree its folder or microspace sits.
    var depth: Int = 0
  }

  /// The lines that fit in `maxRows`, and how many rows didn't (the card's "+ N more").
  /// Folder and microspace headings only appear while there's room for them, and aren't
  /// counted in "+ N more"; a microspace with nothing listed in it isn't drawn.
  static func rows(
    _ listing: HarnessScreen.Listing, summaries: [HarnessSessionID: HarnessSessionSummary],
    macrospace: String, maxRows: Int
  ) -> (shown: [Row], hidden: Int) {
    var shown: [Row] = []
    var hidden = 0
    func add(_ row: Row) {
      if shown.count < maxRows { shown.append(row) } else { hidden += 1 }
    }
    for panel in HarnessScreen.listPanels(listing.groups) {
      // The folders and empty microspaces above the next microspace with lines: drawn only
      // when one is.
      var pending: [Row] = []
      for treeRow in panel.rows {
        pending.removeAll { $0.depth >= treeRow.depth }
        let row: Row
        var lines: [Row] = []
        switch treeRow.item {
        case .folder(let path, let name):
          row = Row(id: "f:" + path, kind: .folder(name), depth: treeRow.depth)
        case .microspace(let group):
          let name = HarnessLocation.heading(
            group.location, folder: group.folder, macrospace: macrospace
          ).name
          row = Row(id: "h:" + group.location, kind: .heading(name), depth: treeRow.depth)
          lines = Self.lines(group, summaries: summaries).map {
            Row(id: $0.id, kind: $0.kind, depth: treeRow.depth)
          }
        }
        guard !lines.isEmpty else {
          pending.append(row)
          continue
        }
        for heading in pending + [row] where shown.count < maxRows { shown.append(heading) }
        pending.removeAll()
        lines.forEach(add)
      }
    }
    return (shown, hidden)
  }

  private static func lines(
    _ group: HarnessScreen.LocationGroup, summaries: [HarnessSessionID: HarnessSessionSummary]
  ) -> [Row] {
    var lines: [Row] = []
    for info in group.sessions {
      let summary = summaries[info.session] ?? info.summary
      let id = "s:" + info.session
      if info.kind == HarnessKinds.agent {
        let status = HarnessRowText.status(summary)
        lines.append(Row(id: id, kind: .session(HarnessRowText.title(info, summary), status)))
      } else if info.kind == HarnessKinds.terminal {
        lines.append(
          Row(id: id, kind: .session(HarnessRowText.terminalTitle(info, summary), .idle)))
      }
    }
    // A file's attached agents follow its file's line (item 084222), by their child rows' names;
    // those not running after them, dimmed (034800).
    func attached(_ entry: HarnessScreen.ViewerEntry) {
      for agent in entry.agents {
        let summary = summaries[agent.session] ?? agent.summary
        lines.append(
          Row(
            id: "s:" + agent.session,
            kind: .session(HarnessRowText.rowTitle(agent, summary), HarnessRowText.status(summary))))
      }
      for conversation in entry.inactiveAgents {
        lines.append(
          Row(
            id: "c:" + group.location + "\n" + conversation.stamp,
            kind: .inactive(HarnessRowText.inactiveTitle(conversation))))
      }
    }
    for viewer in group.viewers {
      lines.append(Row(id: "v:" + viewer.info.session, kind: .viewer(viewer.name)))
      attached(viewer)
    }
    for file in group.files {
      lines.append(Row(id: "e:" + file.info.session, kind: .file(file.name)))
      attached(file)
    }
    for file in group.closedFiles {
      lines.append(Row(id: "cf:" + group.location + "\n" + file.path, kind: .file(file.name)))
      attached(file)
    }
    for conversation in group.inactive {
      let id = "c:" + group.location + "\n" + conversation.stamp
      lines.append(Row(id: id, kind: .inactive(conversation.short)))
    }
    return lines
  }
}
