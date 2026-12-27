import Foundation
import Testing

@testable import FXIsoscope

/// The level screens on a window's stack (item 145158, "Open levels have a life cycle"): which
/// levels Back pops, so their `nav-close` goes, and which stay open.
struct LevelStackTests {
  private static let window = UUID()

  private static func level(_ path: String, key: String? = nil) -> HarnessLevelRef {
    HarnessLevelRef(
      pairingID: window, location: "scopes/a", key: key, path: path,
      title: path.isEmpty ? "a" : String(path.split(separator: "/").last ?? ""))
  }

  @Test func backPopsTheLevelsDeeperThanTheStackDeepestFirst() {
    var stack = LevelStack()
    #expect(stack.appeared(Self.level(""), at: 1).isEmpty)
    #expect(stack.appeared(Self.level("docs", key: "k1"), at: 2).isEmpty)
    #expect(stack.appeared(Self.level("docs/notes", key: "k2"), at: 3).isEmpty)
    #expect(stack.popped(to: 3).isEmpty, "an agent pushed on top pops nothing")
    #expect(stack.popped(to: 2).map(\.path) == ["docs/notes"])
    #expect(stack.popped(to: 0).map(\.path) == ["docs", ""])
    #expect(stack.byDepth.isEmpty)
  }

  /// A swipe back shows the screen below before the stack's count goes down: it is on the
  /// stack already, so nothing above it is taken for popped until the swipe ends.
  @Test func aLevelShowingAgainIsLeftWhereItIs() {
    var stack = LevelStack()
    _ = stack.appeared(Self.level(""), at: 1)
    _ = stack.appeared(Self.level("docs", key: "k1"), at: 2)
    #expect(stack.appeared(Self.level(""), at: 2).isEmpty)
    #expect(stack.byDepth[2]?.path == "docs")
  }

  /// A deep link's folders carry no key; the same folder pushed from its row does.
  @Test func aLevelIsTheSameWithOrWithoutItsKey() {
    var stack = LevelStack()
    _ = stack.stacked(Self.level("docs"), at: 1)
    #expect(stack.holds(Self.level("docs", key: "k1")))
    #expect(!stack.holds(Self.level("docs", key: "k1").with(window: UUID())))
  }

  /// A deep link built over a stack: what stood at its depths and deeper has gone, but a level
  /// it stacks again stays open.
  @Test func aDeepLinkReplacesTheLevelsItStacksOver() {
    var stack = LevelStack()
    _ = stack.appeared(Self.level(""), at: 1)
    _ = stack.appeared(Self.level("src", key: "k1"), at: 2)
    _ = stack.appeared(Self.level("src/app", key: "k2"), at: 3)
    #expect(stack.stacked(Self.level(""), at: 1).map(\.path) == ["src/app", "src"])
    #expect(stack.stacked(Self.level("docs"), at: 2).isEmpty)
    #expect(stack.byDepth.mapValues(\.path) == [1: "", 2: "docs"])
  }

  /// Two agents' screens of one microspace share its location and empty path (070313): the
  /// agent tells them apart, and neither is the microspace's own level.
  @Test func twoAgentScreensAreNotTheSameLevel() {
    let first = HarnessLevelRef.agent(
      "s1", title: "engineer", pairingID: Self.window, location: "scopes/a")
    let second = HarnessLevelRef.agent(
      "s2", title: "reviewer", pairingID: Self.window, location: "scopes/a")
    #expect(first.isSame(as: first))
    #expect(!first.isSame(as: second))
    #expect(!first.isSame(as: Self.level("")))
    var stack = LevelStack()
    _ = stack.appeared(Self.level(""), at: 1)
    _ = stack.appeared(first, at: 2)
    #expect(stack.appeared(second, at: 2).map(\.title) == ["engineer"])
  }

  /// A level pushed after a pop the stack hasn't counted yet: the one it replaces closes.
  @Test func aNewLevelAtATakenDepthReplacesWhatWasThere() {
    var stack = LevelStack()
    _ = stack.appeared(Self.level(""), at: 1)
    _ = stack.appeared(Self.level("docs", key: "k1"), at: 2)
    #expect(stack.appeared(Self.level("src", key: "k2"), at: 2).map(\.path) == ["docs"])
  }
}

extension HarnessLevelRef {
  fileprivate func with(window: UUID) -> HarnessLevelRef {
    var level = self
    level.pairingID = window
    return level
  }
}
