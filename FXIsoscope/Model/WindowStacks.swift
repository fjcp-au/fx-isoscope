import Foundation

/// Where the user was in each shared window: the navigation stack he left it with. Switching
/// windows keeps the one left and gives back the one returned to, so a window comes back
/// where he was in it (its last session, if he was in one), not at its root (arch backlog
/// 20261108103830). Only for this run of the app; generic so it tests without SwiftUI.
struct WindowStacks<Stack> {
  private var saved: [UUID: Stack] = [:]

  /// Leaving window `old` with `leaving` on screen for window `new`: keeps `leaving` for
  /// `old`, and returns what was kept for `new`, or `empty` for a window not seen yet.
  mutating func switching(from old: UUID?, leaving: Stack, to new: UUID?, empty: Stack) -> Stack {
    if let old { saved[old] = leaving }
    guard let new else { return empty }
    return saved[new] ?? empty
  }

  /// Forgets the stacks of windows that are gone.
  mutating func keep(only windows: Set<UUID>) {
    saved = saved.filter { windows.contains($0.key) }
  }

  /// What's kept for `window`, if anything.
  func stack(for window: UUID) -> Stack? { saved[window] }
}
