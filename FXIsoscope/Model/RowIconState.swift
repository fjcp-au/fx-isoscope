import MacroHarness
import MacsSharedCore

/// What a row's icon stands for (agent and worker states design, 1 Dec 2026, isos-1 and
/// isos-2): an agent's Level 3 state (`AgentStatus`), or a shell's (`WorkerStatus`: only
/// shells are workers). `look` gives scopekit's `RowIconLook` for it: an agent is a
/// sparkle, a shell a cog. A plain value, so it is tested without drawing it; `StateIcon` draws it, and looks again while a
/// Holding-after-turn agent's tool call runs.
enum RowIconState: Equatable {
  /// An agent's row, a file's agent included. `sessionRuns` false is an off row (no session
  /// here), which draws Held as an outline.
  case agent(AgentStatus, sessionRuns: Bool = true)
  /// A shell's row under its agent. Unsandboxed is a kind of shell, not a state, so it puts
  /// no badge on the cog: the row shows the yellow triangle after the shell's name instead
  /// (`ShellLabelView.dangerMark(_:)`, item 101631).
  case shell(WorkerStatus, unsandboxed: Bool)

  /// Scopekit's look: `inToolCall` matters only to Holding after turn.
  func look(inToolCall: Bool = false) -> RowIconLook {
    switch self {
    case let .agent(status, sessionRuns):
      status.look(sessionRuns: sessionRuns, inToolCall: inToolCall)
    case .shell(let status, _):
      status.look
    }
  }

  /// Whether an open tool call changes the look: Holding after turn's (ticks in a tool call,
  /// pulses otherwise).
  var ticksOnToolCalls: Bool {
    if case .agent(.stopsAfterTurn, _) = self { return true }
    return false
  }

  /// A shell's cog, which turns at half speed (`SpinnerPhysics.shellSpeed`,
  /// item 043152).
  var isShell: Bool {
    switch self {
    case .shell: true
    case .agent: false
    }
  }

  /// An agent's row from its session's summary: maha's `status`, else the fallback from
  /// today's fields (`agentStatus`); no summary yet is Starting.
  static func agentRow(_ summary: HarnessSessionSummary?) -> RowIconState {
    .agent(summary?.agentStatus ?? .starting)
  }

  /// A shell's row: its `status`, else the fallback from `busy`; `unsandboxed` when it is the
  /// unsandboxed one.
  static func shellRow(_ shell: HarnessShell) -> RowIconState {
    .shell(shell.workerStatus, unsandboxed: !shell.sandboxed)
  }

  /// An off row, from the listing (isos-2): the conversation's `status`, else the fallback
  /// from what the phone knows of it (elsewhere, a stop and its mail), the same state the
  /// row's words read (`HarnessRowText.inactiveState`).
  static func inactiveRow(_ conversation: HarnessConversation) -> RowIconState {
    .agent(HarnessRowText.inactiveState(conversation), sessionRuns: false)
  }
}

extension AgentStatus {
  /// The state a row's status word stands for, for an icon that has only the word (the
  /// window's most urgent, a file row built from a status alone).
  init(kind: SessionStatusKind) {
    switch kind {
    case .approval: self = .needsApproval
    case .waiting: self = .hasQuestion
    case .limited: self = .pausedForCredit
    case .working: self = .waitingOnAI
    case .starting: self = .starting
    case .held: self = .pausedByPacer
    case .idle: self = .idle
    case .stopped: self = .stopped
    case .paused: self = .asleep
    case .unknown: self = .unknown
    case .failed, .exited, .elsewhere, .inactive: self = AgentStatus(noSession: kind)
    }
  }
}
