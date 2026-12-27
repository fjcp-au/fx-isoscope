import Foundation

/// Which pane each file session's screen showed last (Conversation, File or Working), so a
/// window switched back to comes back on the same tab of a file agent (arch backlog
/// 20261121225620). The viewer and editor screens are rebuilt when their window's stack
/// is swapped back in, and their own `@State` starts over; this outlives them, for this run
/// of the app only (as `WindowStacks`). Panes are kept by name, so it tests without SwiftUI.
struct FilePaneMemory {
  private var panes: [Key: String] = [:]

  private struct Key: Hashable {
    var pairingID: UUID
    var session: String
  }

  /// The pane last shown for `session` on `pairingID`, if any.
  func pane(pairingID: UUID, session: String) -> String? {
    panes[Key(pairingID: pairingID, session: session)]
  }

  /// Keeps `pane` as the one shown for `session` on `pairingID`.
  mutating func remember(_ pane: String, pairingID: UUID, session: String) {
    panes[Key(pairingID: pairingID, session: session)] = pane
  }

  /// Forgets the panes of windows that are gone.
  mutating func keep(only windows: Set<UUID>) {
    panes = panes.filter { windows.contains($0.key.pairingID) }
  }
}
