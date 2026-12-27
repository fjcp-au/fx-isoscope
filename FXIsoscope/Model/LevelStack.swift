import Foundation

/// The level screens on a window's stack, by depth (145158, "Open levels have a life cycle"):
/// what closes their levels (`nav-close`) as Back pops them. The stack's count going down
/// pops the levels deeper than it; the screens going from view don't count, since a push to
/// a deeper screen, or the start of a swipe back, does that too.
struct LevelStack: Equatable {
  /// Each level screen by its depth: 1 is the first screen above the window's own.
  private(set) var byDepth: [Int: HarnessLevelRef] = [:]

  /// Whether `level` is on the stack, at any depth.
  func holds(_ level: HarnessLevelRef) -> Bool {
    byDepth.values.contains { $0.isSame(as: level) }
  }

  /// `level` is put on the stack at `depth` (a deep link builds it so): what was at that depth
  /// or deeper has gone, and comes back, deepest first, to be closed.
  mutating func stacked(_ level: HarnessLevelRef, at depth: Int) -> [HarnessLevelRef] {
    let gone = removed(deeperThan: depth - 1)
    byDepth[depth] = level
    return gone.filter { !holds($0) }
  }

  /// A level screen shows with the stack `depth` deep: pushed, it is recorded there. One the
  /// stack holds already is left alone: it shows again as Back reaches it, or as a swipe back
  /// starts, before the stack's count has gone down.
  mutating func appeared(_ level: HarnessLevelRef, at depth: Int) -> [HarnessLevelRef] {
    holds(level) ? [] : stacked(level, at: depth)
  }

  /// The stack is `count` screens deep now: the levels deeper than it were popped, and come
  /// back deepest first, to be closed.
  mutating func popped(to count: Int) -> [HarnessLevelRef] {
    removed(deeperThan: count).filter { !holds($0) }
  }

  private mutating func removed(deeperThan depth: Int) -> [HarnessLevelRef] {
    let depths = byDepth.keys.filter { $0 > depth }.sorted(by: >)
    let gone = depths.compactMap { byDepth[$0] }
    for each in depths { byDepth[each] = nil }
    return gone
  }
}

extension HarnessLevelRef {
  /// The same level of the same window: a folder pushed from its row carries its key, one a
  /// deep link stacked doesn't, so the key isn't compared. An agent's screen is its own.
  func isSame(as other: HarnessLevelRef) -> Bool {
    pairingID == other.pairingID && location == other.location && path == other.path
      && agent == other.agent
  }
}
