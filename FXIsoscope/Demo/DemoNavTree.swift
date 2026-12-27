import Foundation
import MacsSharedCore

/// The demo harness's navigation tree (`nav-tree` and `nav-levels`; isos-5 and isos-6), as
/// maha sends it (fx-macroharness `docs/protocol.md`, Navigation tree). Built afresh from the
/// harness's state each time it is sent.
///
/// - **The outline:** the folders down to each microspace (the root `.` one of them, labelled
///   with the root folder's name); each microspace's rows are its agents, inside the directories
///   they sit in, a file's agent under its file's row.
/// - **The levels:** the same small project in every microspace (`README.md`, `Sources/` with a
///   file, and a hidden `.gitignore` while hidden files show), merged with the outline's rows; a
///   directory of the outline lists its outline rows; anything else is `missing`.
/// - **A link (isos-8):** the `linkIn` microspace alone (`scopes/fx-isoscope` in the demo) also
///   lists `Latest`, a link to its `Sources` folder (maha's `link`; protocol.md, Links), so the arrow can be tested.
/// - **Keys:** as maha's: a folder, microspace or directory its path from the root (the root
///   microspace `microspace:.`), `file:<path>`, `agent:<microspace>|<id>`.
/// - **Order:** Finder's (`NavOrder`), every kind together; the scratch window's scratch
///   microspaces last.
struct DemoNavTree {
  /// An agent row: running (`session`) or not.
  struct Agent {
    var location: String
    /// The folder inside its microspace it sits in; empty at the root.
    var folder: String
    var id: String
    var session: String?
    var label: String
    /// The file it is attached to, from the microspace's root.
    var file: String?
  }

  /// A row, as the wire carries it.
  struct Node {
    var key: String
    var kind: String
    var label: String
    var children: [Node] = []
    var location: String?
    var id: String?
    var session: String?
    var path: String?
    var hidden = false
    /// A link's `link` object (`to`, `key`, `folder`, `gone`).
    var link: [String: Any]?

    var object: [String: Any] {
      var object: [String: Any] = [
        "key": key, "kind": kind, "label": label, "children": children.map(\.object),
      ]
      object["location"] = location
      object["id"] = id
      object["session"] = session
      object["path"] = path
      if hidden { object["hidden"] = true }
      object["link"] = link
      return object
    }
  }

  /// The root folder's name: the root microspace's label.
  var rootName: String
  /// The macrospace's walked microspaces (relative; `.` the root).
  var microspaces: [String]
  /// The scratch window's own scratch microspaces (absolute), each with its label: last.
  var scratch: [(location: String, label: String)]
  var agents: [Agent]
  /// The window's root folder, absolute: where a link's `to` starts.
  var rootPath = ""
  /// The microspace whose level lists `Latest`, a link to its `Sources` folder: one only.
  var linkIn: String?

  /// Every microspace the outline holds, in its order.
  var locations: [String] {
    func walk(_ nodes: [Node]) -> [String] {
      nodes.flatMap { $0.kind == "microspace" ? [$0.location ?? ""] : walk($0.children) }
    }
    return walk(rootNodes)
  }

  /// The `nav-root` line's object.
  var root: [String: Any] { ["type": "nav-root", "nodes": rootNodes.map(\.object)] }

  private var rootNodes: [Node] {
    var walked = Self.folders(microspaces.filter { $0 != "." }, under: "")
    if microspaces.contains(".") {
      walked = Self.sorted(walked + [Node(key: "microspace:.", kind: "microspace", label: rootName, location: ".")])
    }
    let scratchRows = scratch.map {
      Node(key: $0.location, kind: "microspace", label: $0.label, location: $0.location)
    }
    return walked + scratchRows
  }

  /// Each `nav-microspace` line's object, in the outline's order.
  var microspaceObjects: [[String: Any]] {
    locations.map { location in
      ["type": "nav-microspace", "location": location, "nodes": rows(of: location).map(\.object)]
    }
  }

  /// The `nav-level` line's object for the row `key`.
  func level(_ key: String, showsHidden: Bool) -> [String: Any] {
    for location in locations {
      let outline = rows(of: location)
      var nodes: [Node]?
      if key == Self.key(ofMicrospace: location) {
        var merged = outline
        var files = [
          Node(key: "file:" + Self.join(location, "README.md"), kind: "file", label: "README.md", path: "README.md"),
          Node(key: Self.join(location, "Sources"), kind: "directory", label: "Sources"),
        ]
        if location == linkIn {
          let sources = Self.join(location, "Sources")
          let to = location.hasPrefix("/") ? location + "/Sources" : rootPath + "/" + sources
          files.append(
            Node(
              key: "file:" + Self.join(location, "Latest"), kind: "file", label: "Latest", path: "Latest",
              link: ["to": to, "key": sources, "folder": true]))
        }
        if showsHidden {
          files.append(
            Node(
              key: "file:" + Self.join(location, ".gitignore"), kind: "file", label: ".gitignore",
              path: ".gitignore", hidden: true))
        }
        for file in files where !merged.contains(where: { $0.key == file.key }) { merged.append(file) }
        nodes = merged
      } else if key == Self.join(location, "Sources") {
        nodes = [
          Node(
            key: "file:" + Self.join(location, "Sources/main.swift"), kind: "file", label: "main.swift",
            path: "Sources/main.swift")
        ]
      } else if let found = Self.find(key, in: outline), found.kind == "directory" {
        nodes = found.children
      }
      if let nodes {
        return ["type": "nav-level", "key": key, "nodes": Self.sorted(nodes).map(\.object)]
      }
    }
    return ["type": "nav-level", "key": key, "nodes": [] as [Any], "missing": true]
  }

  /// A microspace's own rows: its agents, in their folders.
  func rows(of location: String) -> [Node] {
    var nodes: [Node] = []
    for agent in agents where agent.location == location {
      var node = Node(
        key: "agent:\(location)|\(agent.id)", kind: "agent", label: agent.label, id: agent.id,
        session: agent.session)
      if let file = agent.file {
        node = Node(
          key: "file:" + Self.join(location, file), kind: "file",
          label: (file as NSString).lastPathComponent, children: [node], path: file)
      }
      let folders = agent.folder.split(separator: "/").map(String.init)
      Self.insert(node, at: folders, into: &nodes, location: location, path: "")
    }
    return Self.sorted(nodes)
  }

  /// A microspace's row key: its path, the root's `microspace:.`.
  static func key(ofMicrospace location: String) -> String {
    location == "." ? "microspace:." : location
  }

  /// `path` inside the microspace at `location`, from the macrospace root.
  static func join(_ location: String, _ path: String) -> String {
    location == "." ? path : location + "/" + path
  }

  /// Puts `node` in the directory `folders` names, making the directories it needs; a file's
  /// row met twice takes the second's agents.
  private static func insert(
    _ node: Node, at folders: [String], into nodes: inout [Node], location: String, path: String
  ) {
    guard let first = folders.first else {
      if node.kind == "file", let index = nodes.firstIndex(where: { $0.key == node.key }) {
        nodes[index].children += node.children
      } else {
        nodes.append(node)
      }
      return
    }
    let here = path.isEmpty ? first : path + "/" + first
    let key = join(location, here)
    let index: Int
    if let found = nodes.firstIndex(where: { $0.key == key }) {
      index = found
    } else {
      nodes.append(Node(key: key, kind: "directory", label: first))
      index = nodes.count - 1
    }
    insert(node, at: Array(folders.dropFirst()), into: &nodes[index].children, location: location, path: here)
  }

  /// The folders down to each of `locations` (relative, not the root), below `prefix`.
  private static func folders(_ locations: [String], under prefix: String) -> [Node] {
    var byName: [String: [String]] = [:]
    for location in locations {
      let rest = prefix.isEmpty ? location : String(location.dropFirst(prefix.count + 1))
      let name = rest.split(separator: "/").first.map(String.init) ?? rest
      byName[name, default: []].append(location)
    }
    let nodes = byName.map { name, held -> Node in
      let key = prefix.isEmpty ? name : prefix + "/" + name
      if held.contains(key) {
        return Node(key: key, kind: "microspace", label: name, location: key)
      }
      return Node(key: key, kind: "folder", label: name, children: folders(held, under: key))
    }
    return sorted(nodes)
  }

  private static func find(_ key: String, in nodes: [Node]) -> Node? {
    for node in nodes {
      if node.key == key { return node }
      if let found = find(key, in: node.children) { return found }
    }
    return nil
  }

  /// In Finder's order at every depth, ties by key.
  static func sorted(_ nodes: [Node]) -> [Node] {
    nodes.map { node in
      var node = node
      node.children = sorted(node.children)
      return node
    }
    .sorted {
      switch NavOrder.natural($0.label, $1.label) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame: $0.key < $1.key
      }
    }
  }
}
