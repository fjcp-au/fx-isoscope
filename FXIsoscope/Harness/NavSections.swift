import Foundation
import MacroHarness

/// What the harness's outline (`nav-root` and each `nav-microspace`, scopekit's `NavTreeStore`)
/// says about the list's sections (isos-5, fx-agents-arch's `2026-12-04-tree-on-expand-design.md`):
/// the microspaces in the outline's order, which microspace and folder each agent sits in, and
/// the agents' order. The phone's layout stays its own; where things sit and their order are
/// maha's.
///
/// - **From the outline alone,** never the levels (`nav-level`): a level holds the outline's
///   rows too, but a folder's own rows only once it is open, so the outline is the one place
///   every agent is found.
/// - **The order** is the outline's, depth first: every list there is one alphabetical list in
///   Finder's order, so an agent in a folder comes where the folder does.
/// - **Keys are opaque:** a folder's path inside its microspace is its rows' labels joined, never
///   read from a key.
/// - **Left out:** shells, reminders and terminals (the phone draws an agent's shells and
///   reminders from its summary, and leaves the Mac's terminals out).
struct NavSections: Equatable, Sendable {
  /// Each microspace's location, in the outline's order.
  private(set) var microspaces: [String] = []
  /// Each microspace's row key, by its location: the key its level opens by.
  private(set) var microspaceKeys: [String: String] = [:]
  /// Where each agent sits, by its conversation's `id` (the `conversations` listing's), then
  /// its microspace: a package's `id` is its path in its microspace (`reviewer.agent`), so
  /// the same `id` is in many microspaces (110750).
  private(set) var agentPlaces: [String: [String: AgentPlace]] = [:]
  /// Each running agent's microspace, by its session.
  private(set) var sessionLocations: [HarnessSessionID: String] = [:]
  /// The same, by session.
  private(set) var sessionFolders: [HarnessSessionID: String] = [:]
  /// Each agent node's row key, by its session: what `listedKeys` lists it by (082752).
  private(set) var sessionKeys: [HarnessSessionID: String] = [:]
  /// The same, by conversation `id`, then microspace.
  private(set) var agentKeys: [String: [String: String]] = [:]

  /// An agent's place in its microspace: its rank in the outline's order, and the folder
  /// inside the microspace (`docs/specs`; nil at the root).
  struct AgentPlace: Equatable, Sendable {
    var rank: Int
    var folder: String?
  }
  /// The same, by session.
  private(set) var sessionRanks: [HarnessSessionID: Int] = [:]

  init() {}

  /// The sections of `tree`'s outline; empty when it holds none.
  init(_ tree: NavTreeStore) {
    var rank = 0
    func walk(_ nodes: [NavNode], microspace: String?, folder: String?) {
      for node in nodes {
        switch node.kind {
        case .folder:
          walk(node.children, microspace: nil, folder: nil)
        case .microspace:
          guard let location = node.location else { continue }
          if microspaceKeys[location] == nil {
            microspaces.append(location)
            microspaceKeys[location] = node.key
          }
          walk(node.children + (tree.microspaces[location] ?? []), microspace: location, folder: nil)
        case .directory:
          guard microspace != nil else { continue }
          walk(
            node.children, microspace: microspace,
            folder: folder.map { $0 + "/" + node.label } ?? node.label)
        case .file:
          // A file agent's row hangs under its file's: it sits in the file's folder.
          let parent = node.path.map { ($0 as NSString).deletingLastPathComponent } ?? ""
          walk(node.children, microspace: microspace, folder: parent.isEmpty ? folder : parent)
        case .agent:
          guard let microspace else { continue }
          place(node, in: microspace, folder: folder, rank: rank)
          rank += 1
        case .shell, .reminder, .terminal:
          continue
        }
      }
    }
    walk(tree.root, microspace: nil, folder: nil)
  }

  /// Records an agent node; the first place it shows wins (one node per agent).
  private mutating func place(_ node: NavNode, in microspace: String, folder: String?, rank: Int) {
    if let id = node.id, agentPlaces[id]?[microspace] == nil {
      agentPlaces[id, default: [:]][microspace] = AgentPlace(rank: rank, folder: folder)
      agentKeys[id, default: [:]][microspace] = node.key
    }
    if let session = node.session, sessionLocations[session] == nil {
      sessionLocations[session] = microspace
      sessionRanks[session] = rank
      sessionKeys[session] = node.key
      if let folder { sessionFolders[session] = folder }
    }
  }

  /// The place of the conversation `id` of the microspace at `location`: that microspace's
  /// when the outline holds it there, else the only one holding the `id`; nil when the outline
  /// has none, or several and none is `location` (an `id` is not unique across microspaces).
  func agentPlace(id: String, at location: String) -> (microspace: String, place: AgentPlace)? {
    guard let places = agentPlaces[id] else { return nil }
    if let place = places[location] { return (location, place) }
    guard places.count == 1, let only = places.first else { return nil }
    return (only.key, only.value)
  }

  /// The row key of the conversation `id` of the microspace at `location`, as `agentPlace` finds
  /// its place; nil when the outline has none.
  func agentKey(id: String, at location: String) -> String? {
    guard let found = agentPlace(id: id, at: location) else { return nil }
    return agentKeys[id]?[found.microspace]
  }

  /// No microspace in it.
  var isEmpty: Bool { microspaces.isEmpty }

  /// `items` in the outline's order by `rank` (nil: not in the outline); those it doesn't hold
  /// keep their order, after the rest.
  static func ordered<T>(_ items: [T], rank: (T) -> Int?) -> [T] {
    items.enumerated()
      .sorted { a, b in
        switch (rank(a.element), rank(b.element)) {
        case let (x?, y?): return x != y ? x < y : a.offset < b.offset
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return a.offset < b.offset
        }
      }
      .map(\.element)
  }
}
