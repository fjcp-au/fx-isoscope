import Foundation
import MacroHarness
import MacsSharedCore

/// Names one level screen of a window (145158, fx-agents-arch's drill-down design): a
/// microspace's own rows, or one of its folders', pushed by a tap on a folder row (or built by a
/// deep link); or an agent's screen (070313), pushed by a tap on its row.
struct HarnessLevelRef: Hashable, Sendable {
  var pairingID: UUID
  /// The microspace's location (`HarnessScreen.root` for the macrospace's own).
  var location: String
  /// The folder's row key, which opens its level; nil for the microspace's own level.
  var key: String?
  /// The folder's path inside the microspace; empty for the microspace's own level. An agent's
  /// screen: the folder its row sits in at All files (empty in the other views).
  var path: String
  /// The screen's title: the microspace's heading, the folder's name, or the agent's.
  var title: String
  /// The agent whose screen this is (070313): what is inside it, one level (its conversation,
  /// shells and reminders). Nil for a microspace's or a folder's level. An agent's
  /// screen opens no level on the hub.
  var agent: HarnessSessionID? = nil

  /// The folder one level down: the same microspace, its row `key`, at `path`.
  func folder(name: String, path: String, key: String) -> HarnessLevelRef {
    HarnessLevelRef(pairingID: pairingID, location: location, key: key, path: path, title: name)
  }

  /// The screen of the agent `session` named `title`, in the microspace at `location`, its row
  /// in the folder at `path` (empty: the microspace's own level).
  static func agent(
    _ session: HarnessSessionID, title: String, pairingID: UUID, location: String,
    path: String = ""
  ) -> HarnessLevelRef {
    HarnessLevelRef(
      pairingID: pairingID, location: location, key: nil, path: path, title: title, agent: session)
  }

  /// The levels above an item at `place` in the microspace at `location`, top first: the
  /// microspace's own, then each folder down to the item's (145158, "The stack is built from an
  /// item's place"). Folder levels carry no key: the screen finds it by the path once the
  /// levels above it have loaded (`HarnessConnection.folderKey`).
  static func chain(
    pairingID: UUID, location: String, microspaceTitle: String, place: String?
  ) -> [HarnessLevelRef] {
    var levels = [
      HarnessLevelRef(
        pairingID: pairingID, location: location, key: nil, path: "", title: microspaceTitle)
    ]
    var path = ""
    for name in DrillRows.level(of: place).split(separator: "/").map(String.init) {
      path = path.isEmpty ? name : path + "/" + name
      levels.append(
        HarnessLevelRef(pairingID: pairingID, location: location, key: nil, path: path, title: name))
    }
    return levels
  }
}

/// What a level shows of a microspace: which rows are at which level.
enum DrillRows {
  /// The folder path a session's row is at inside its microspace, as the level names it: empty
  /// for the root.
  static func level(of place: String?) -> String {
    WorkdirTree.key(place) ?? ""
  }

  /// Whether `place` is the folder `path` itself (empty: the microspace's root).
  static func sits(_ place: String?, at path: String) -> Bool {
    level(of: place) == path
  }

  /// Whether `place` is the folder `path` or anywhere below it: what the folder's icon rolls up.
  static func isUnder(_ place: String?, folder path: String) -> Bool {
    let here = level(of: place)
    return here == path || here.hasPrefix(path + "/")
  }

  /// A budget of rows, spent in order across a microspace's kinds of row; unlimited with nil.
  struct Budget {
    private(set) var left: Int?

    init(_ limit: Int?) { left = limit }

    /// The first rows of `items` the budget still holds.
    mutating func take<T>(_ items: [T]) -> [T] {
      guard let remaining = left else { return items }
      let taken = Array(items.prefix(max(remaining, 0)))
      left = remaining - taken.count
      return taken
    }
  }
}
