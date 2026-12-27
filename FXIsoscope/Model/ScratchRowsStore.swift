import Foundation
import MacroHarness

/// The Scratch rows of one Mac as last listed (074814, row 10), kept in the app's defaults so a
/// cold launch shows them before any window has listed: the scratch microspaces, and each
/// scratch agent by its conversation stamp (a session id is per harness run, so none is kept).
/// Nothing live is stored: no summaries, mail marks or attention.
struct StoredScratchRows: Codable, Equatable {
  struct Folder: Codable, Equatable {
    var location: String
    var name: String
    var title: String?
  }

  struct Agent: Codable, Equatable {
    var stamp: String
    var location: String
    var title: String?
  }

  var folders: [Folder]
  var agents: [Agent]

  /// The rows to remember from what a reader lists: its scratch microspaces, and the agents
  /// (inactive conversations, then live sessions' conversations) at their locations. Nil when
  /// nothing is listed yet, so a connection that hasn't listed never wipes what is stored.
  static func capture(
    folders: [HarnessMicrospace]?, inactive: [HarnessConversation],
    live: [(stamp: String, location: String, title: String?)]
  ) -> StoredScratchRows? {
    guard let folders else { return nil }
    let scratch = folders.filter(\.scratch)
    let here = Set(scratch.map(\.location))
    var agents: [Agent] = []
    var seen: Set<String> = []
    for item in live where here.contains(item.location) && seen.insert(item.stamp).inserted {
      agents.append(Agent(stamp: item.stamp, location: item.location, title: item.title))
    }
    for item in inactive where here.contains(item.location) && seen.insert(item.stamp).inserted {
      agents.append(Agent(stamp: item.stamp, location: item.location, title: item.slug))
    }
    return StoredScratchRows(
      folders: scratch.map { Folder(location: $0.location, name: $0.name, title: $0.title) },
      agents: agents)
  }

  /// The scratch microspaces as the screen's listing takes them.
  var microspaces: [HarnessMicrospace] {
    folders.map {
      HarnessMicrospace(location: $0.location, name: $0.name, scratch: true, title: $0.title)
    }
  }

  /// The agents as inactive conversations (a tap opens nothing: they are as last listed);
  /// the id is the stamp.
  var conversations: [HarnessConversation] {
    agents.map {
      let short = $0.title.flatMap { $0.isEmpty ? nil : $0 } ?? $0.stamp
      return HarnessConversation(
        location: $0.location, id: $0.stamp, stamp: $0.stamp, short: short, slug: $0.title)
    }
  }

  // MARK: Defaults

  nonisolated static func key(mac: String) -> String { "scratchRows." + mac }

  static func load(_ defaults: UserDefaults, mac: String) -> StoredScratchRows? {
    defaults.data(forKey: key(mac: mac)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
  }

  static func save(_ rows: StoredScratchRows, _ defaults: UserDefaults, mac: String) {
    guard let data = try? JSONEncoder().encode(rows) else { return }
    defaults.set(data, forKey: key(mac: mac))
  }
}
