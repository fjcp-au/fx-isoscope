import CryptoKit
import Foundation
import MacroHarness
import MacsRemoteAPI
import MicroProtocol

/// Where New Scratch makes its agent on a Mac (`AppState.scratchTarget(onMac:)`): the window
/// that shows it (the real scratch window's id, or the Mac's Scratch entry's), and the window
/// whose connection makes it; nil when none is connected.
@MainActor
struct ScratchTarget {
  let windowID: UUID
  let harness: HarnessConnection?
}

/// A Mac's Scratch window on the phone, for a Mac with no shared window of its own that is the
/// scratch macrospace's (20 Nov: "I can make a scratch agent but can't get back to it").
/// It is a view onto one backing harness of the Mac, a window that is connected: it lists only
/// the scratch rows, as the real Scratch window would, and New Scratch Agent goes through it.
/// When the Mac's own scratch window is shared that one is shown instead, never two
/// (`AppState.scratchEntry(onMac:)` is nil then).
///
/// The limits, because the sessions of a harness are that harness's alone:
/// - the backing is the first connected window in pairing order, with no memory, so it can
///   change; an agent started through one backing, and running in it, is a conversation (not a
///   session) once another backs the entry, until the first is back
/// - the unshared scratch window's own sessions show only as conversations, since that
///   harness is not the backing
/// - mail marks are as the backing harness serves them
@MainActor
struct ScratchEntry: Identifiable {
  /// A virtual window id, the same on every launch (`windowID(mac:)`), so the choice persists.
  let id: UUID
  /// The Mac's `HarnessConnection.macID`.
  let macID: String
  let macName: String
  /// The window the entry reads and acts through: the first connected one of the Mac. Nil when
  /// none is connected.
  let backing: HarnessConnection?
  /// The window whose list is shown: the backing, else (nothing connected) the first window
  /// that has listed folders, else the first, so the rows last listed stay on screen.
  let reader: HarnessConnection
  /// The rows last listed on an earlier run (`StoredScratchRows`), shown until the reader lists.
  var stored: StoredScratchRows?

  static let title = "Scratch"

  /// Whether New Scratch Agent can be made now.
  var canMakeNew: Bool { backing != nil }

  /// Said (not as an error) while no window of the Mac is connected: why the rows are as last
  /// listed and why New Scratch Agent is off.
  var line: String? {
    if backing == nil {
      return "No window of \(macName) is connected: scratch agents are shown as last listed, and a new one waits for a connection."
    }
    return showsStored ? "Scratch agents are shown as last listed: \(macName) hasn't listed them yet." : nil
  }

  /// Whether the rows on screen are the stored ones (074814): rows from an earlier run, shown
  /// until the reader lists. They are no session of the reader's, so nothing acts on them.
  var showsStored: Bool { stored != nil && reader.folders.items == nil }

  /// The scratch microspaces' locations, as the reader last listed them.
  var locations: Set<String> {
    Set((reader.folders.items ?? []).filter(\.scratch).map(\.location))
  }

  /// The agent sessions running in the scratch microspaces (the reader's own).
  var agents: [HarnessSessionInfo] {
    let here = locations
    return reader.agentSessions.filter { here.contains($0.location) }
  }

  /// What the reader lists now, to remember; nil until it has listed.
  var capture: StoredScratchRows? {
    StoredScratchRows.capture(
      folders: reader.folders.items, inactive: reader.inactiveConversations,
      live: agents.compactMap { info in
        let summary = reader.summary(info.session)
        return summary?.conversation.map { (stamp: $0, location: info.location, title: summary?.title) }
      })
  }

  /// What in the scratch microspaces waits on the user, for the switcher card's count: agent
  /// sessions needing him, as the reader serves them; mail marks don't count (145024), so
  /// the card agrees with the dot. 0 while the reader is not connected, since it may be stale.
  var attentionCount: Int {
    guard reader.status.isOnline else { return 0 }
    return agents.filter { reader.summary($0.session)?.needsAttention == true }.count
  }

  /// The card's second line: its agents, else why the Mac is not connected.
  var summaryLine: String {
    guard reader.status.isOnline else { return reader.status.explanation }
    let count = agents.count
    return count == 1 ? "1 active agent" : "\(count) active agents"
  }

  /// A virtual window id for `mac` (a `HarnessConnection.macID`): a hash of it, so the same
  /// Mac has the same id on every launch.
  nonisolated static func windowID(mac: String) -> UUID {
    let hash = Array(SHA256.hash(data: Data(("au.fjcp.fx-isoscope.scratch:" + mac).utf8)))
    return UUID(
      uuid: (
        hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
        hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
      ))
  }

  /// Which window of a Mac backs its Scratch entry, given whether each (in pairing order) is
  /// connected: the first that is. Nil when none is.
  nonisolated static func backingIndex(online: [Bool]) -> Int? {
    online.firstIndex(of: true)
  }

  /// Which window's list the entry shows: the backing, else the first that has listed folders
  /// (`listed`), else the first. Nil only with no window.
  nonisolated static func readerIndex(online: [Bool], listed: [Bool]) -> Int? {
    if let backing = backingIndex(online: online) { return backing }
    if let index = listed.firstIndex(of: true) { return index }
    return online.isEmpty ? nil : 0
  }
}
