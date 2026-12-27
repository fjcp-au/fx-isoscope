import MacsSharedCore

/// The stop items of an agent's menus, its row's long-press menu and its screen's, as the
/// Mac's (fx-agents-arch `docs/2026-11-29-agent-states-design.md`): Stop After This Turn,
/// Carry On to lift a stop, and Stop Now (today's Stop: it ends a folder agent at once,
/// mid-turn included). A plain value, so the choice is tested without drawing it.
enum AgentStopItem: Equatable, Hashable, Sendable {
  /// `stop-after-turn`: the agent ends its turn, then waits until it is carried on.
  case stopAfterTurn
  /// Today's Stop (`stop-agent`, or the hub's `stop`), asking first; it clears any mark.
  case stopNow
  /// `carry-on`: lifts the stop, whether it is still waiting for the turn or has taken.
  case carryOn

  var title: String {
    switch self {
    case .stopAfterTurn: "Stop After This Turn"
    case .stopNow: "Stop Now"
    case .carryOn: "Carry On"
    }
  }

  var systemImage: String {
    switch self {
    case .stopAfterTurn: "stop.circle"
    case .stopNow: "stop.fill"
    case .carryOn: "play.circle"
    }
  }

  /// What the menus show, from whether the hub takes the stop (`canStopAgents`: its hello
  /// lists `agent-stop`, maha 1.163.0): an older hub's Stop Now alone, else all three, as
  /// the Mac's (harmonise isos-7): no item changes with the agent's state, the one that
  /// doesn't apply is greyed (`applies(to:)`).
  static func items(canStopAgents: Bool) -> [AgentStopItem] {
    canStopAgents ? [.stopAfterTurn, .carryOn, .stopNow] : [.stopNow]
  }

  /// Whether the item applies to a running agent with this `stop`, live rather than greyed:
  /// - Stop After This Turn: no stop on it yet;
  /// - Carry On: a stop waiting for the turn to end (`pending`), or one that has taken;
  /// - Stop Now: anything but a stop that has taken (Carry On or Restart it then).
  func applies(to stop: AgentStop?) -> Bool {
    switch (self, stop?.state) {
    case (.stopAfterTurn, .other), (.stopAfterTurn, nil): true
    case (.stopAfterTurn, _): false
    case (.carryOn, _): HarnessRowText.isStopped(stop)
    case (.stopNow, .stopped): false
    case (.stopNow, _): true
    }
  }

  /// Whether the item applies to an inactive agent with this listed `stop` (fx-agents-arch
  /// `docs/2026-11-29-inactive-agent-stop-design.md`, item 110258): Carry On alone, when
  /// the stop is pending or has taken. Stop After This Turn stays on running agents only,
  /// and Stop Now has nothing to end.
  func appliesWhileInactive(to stop: AgentStop?) -> Bool {
    self == .carryOn && HarnessRowText.isStopped(stop)
  }
}
