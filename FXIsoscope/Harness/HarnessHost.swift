import Foundation
import MacsSharedCore

/// The Mac a harness runs on, from its `hello`'s `host`:
/// `id` is stable per Mac and the same over the LAN and Tailscale, so the root screen and
/// the switcher group shared windows on it; `name` heads the group. Kept with the pairing,
/// so a window stays under its Mac while it's offline.
struct HarnessHost: Codable, Hashable, Sendable {
  let id: String
  let name: String
}

/// One Mac on the root screen and in the switcher: its shared windows, by name.
struct HarnessMacGroup: Identifiable {
  /// The harness's `host.id`, else the link's host name (a window paired but not yet
  /// reached, so its Mac is unknown).
  let id: String
  let name: String
  var windows: [HarnessConnection]

  /// The shared windows grouped by Mac: Macs by name, each one's windows by name.
  @MainActor static func groups(_ harnesses: [HarnessConnection]) -> [HarnessMacGroup] {
    var byMac: [String: HarnessMacGroup] = [:]
    for harness in harnesses {
      byMac[harness.macID, default: HarnessMacGroup(id: harness.macID, name: harness.macName, windows: [])]
        .windows.append(harness)
    }
    return byMac.values
      .map { group in
        var group = group
        group.windows.sort { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
        return group
      }
      .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
  }
}

extension HarnessConnection {
  /// The Mac this window is on, for grouping: the harness's `host.id`, else, until its
  /// first `hello`, the link's host.
  var macID: String {
    pairing.host.map { "host:" + $0.id } ?? "link:" + pairing.hostName.lowercased()
  }

  /// The Mac's name: the harness's `host.name`, else the link's short host name.
  var macName: String { pairing.host?.name ?? pairing.shortName }

  /// The window row's second line: its agent sessions, else why it's not connected.
  var windowSummary: String {
    guard status.isOnline else { return status.explanation }
    let count = agentSessions.count
    return count == 1 ? "1 active agent" : "\(count) active agents"
  }
}
