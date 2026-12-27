import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// A session row's state icon: the Mac's own symbol for each status (scopekit's `glyph`,
/// 10.0.0), so a row reads the same on both screens, and the raised hand only ever means
/// "needs approval".
struct SessionRowTests {
  @Test func eachStatusWearsTheMacsSymbol() {
    let expected: [SessionStatusKind: String] = [
      .starting: "circle.dotted", .working: "gearshape", .waiting: "questionmark.circle.fill",
      .approval: "hand.raised.fill", .paused: "moon.zzz.fill", .idle: "circle.fill",
      .exited: "xmark.circle", .failed: "exclamationmark.triangle.fill", .unknown: "circle",
      .elsewhere: "lock.circle", .inactive: "circle", .limited: "hourglass",
      .held: "clock", .stopped: "stop.circle",
    ]
    for kind in SessionStatusKind.allCases {
      #expect(kind.glyph == expected[kind], "\(kind)")
    }
  }

  @Test func inTheStatusColumnIdlesSolidDotIsARingWithTheDotInside() {
    #expect(StateIcon.shown("circle.fill", inColumn: true) == "circle.inset.filled", "the +'s diameter, not heavy")
    #expect(StateIcon.shown("circle.fill", inColumn: false) == "circle.fill", "the switcher's card keeps it")
    for kind in SessionStatusKind.allCases where kind != .idle {
      #expect(StateIcon.shown(kind.glyph, inColumn: true) == kind.glyph, "\(kind)")
    }
  }

  /// Every agent state draws scopekit's sparkle in its look (agent and worker states design),
  /// and every shell a cog.
  @Test func agentsDrawTheSparkleAndShellsTheCog() {
    for status in AgentStatus.allCases {
      #expect(RowIconState.agent(status).look() == status.look(), "\(status)")
      #expect(RowIconState.agent(status).look().shape == .sparkle, "\(status)")
    }
    for status in WorkerStatus.allCases {
      #expect(RowIconState.shell(status, unsandboxed: false).look() == status.look, "\(status)")
      #expect(RowIconState.shell(status, unsandboxed: false).look().shape == .cog, "\(status)")
    }
    #expect(RowIconState.agent(.waitingOnAI).look().motion == .pulse)
    #expect(RowIconState.agent(.waitingOnWorker).look().motion == .tick)
    #expect(RowIconState.agent(.inactive).look().fill == .outline)
    #expect(RowIconState.agent(.stopped, sessionRuns: false).look().fill == .outline, "an off row")
    #expect(RowIconState.agent(.stopped).look().fill == .solid)
  }

  /// The rule for the looks (item 112312): starting and shutting down pulse in blue, a hold
  /// is a still pause disc, and a shell's cog pulses as it starts instead of spinning.
  @Test func startingAndStoppingPulseInBlue() {
    for status in [AgentStatus.starting, .restarting, .exiting] {
      let look = RowIconState.agent(status).look()
      #expect(look.motion == .pulse, "\(status)")
      #expect(look.tone == .idle && look.fill == .solid, "\(status)")
    }
    #expect(RowIconState.agent(.exiting).look().badge?.symbol == "xmark")
    #expect(RowIconState.agent(.stopped).look().badge?.symbol == "pause")
    #expect(RowIconState.agent(.stopped).look().motion == .still, "Held is still")
    #expect(RowIconState.agent(.stopped, sessionRuns: false).look().badge?.symbol == "pause")
    #expect(RowIconState.agent(.pausedByPacer).look().badge?.symbol == "tortoise.fill")
    #expect(RowIconState.agent(.pausedByPacer).look().badge?.style == .bare, "a turtle, no disc")
    #expect(RowIconState.agent(.asleep).look().badge?.symbol == "moon.fill")
    #expect(RowIconState.agent(.asleep).look().badge?.style == .disc, "the moon on the filled disc")
    for status in [WorkerStatus.starting, .stopping] {
      let look = RowIconState.shell(status, unsandboxed: false).look()
      #expect(look.motion == .pulse, "\(status)")
      #expect(look.tone == .idle && look.fill == .solid, "\(status)")
    }
    #expect(RowIconState.shell(.stopping, unsandboxed: false).look().badge?.symbol == "stop")
  }

  /// Holding after turn ticks once its tool call has run a second (item 140832); a shorter
  /// call, or none, leaves it pulsing, and no other state, nor a shell, looks at the call.
  @Test func stopsAfterTurnTicksOnceItsToolCallHasRunASecond() {
    let stopping = RowIconState.agent(.stopsAfterTurn)
    #expect(StateIcon.look(stopping, toolSince: 100, now: 101).motion == .tick)
    #expect(StateIcon.look(stopping, toolSince: 100, now: 100.5).motion == .pulse, "under a second")
    #expect(StateIcon.look(stopping, toolSince: nil, now: 101).motion == .pulse, "no call open")
    #expect(StateIcon.look(.agent(.waitingOnAI), toolSince: 100, now: 200).motion == .pulse)
    #expect(StateIcon.look(.agent(.idle), toolSince: 100, now: 200) == AgentStatus.idle.look())
    let shell = RowIconState.shell(.running, unsandboxed: false)
    #expect(StateIcon.look(shell, toolSince: 100, now: 200) == WorkerStatus.running.look)
    #expect(StateIcon.look(.agent(.restarting), toolSince: 100, now: 200).motion == .pulse)
  }

  /// A shell's cog turns at half an agent's top speed (item 043152).
  @Test func aShellsCogTurnsAtHalfSpeed() {
    #expect(StateIcon.topSpeed(.shell(.running, unsandboxed: false)) == SpinnerPhysics.shellSpeed)
    #expect(StateIcon.topSpeed(.agent(.waitingOnAI)) == SpinnerPhysics.fullSpeed)
    #expect(SpinnerPhysics.shellSpeed == 0.5)
  }

  /// An agent's row takes maha's `status` from its summary, else the fallback from its
  /// state, limit, pending stop, tool call and the hub's restart or stop.
  @MainActor
  @Test func anAgentsRowIconReadsItsSummary() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    func icon(_ summary: HarnessSessionSummary?) -> RowIconState? {
      HarnessAgentRow(info: info, summary: summary).sidebarRow.icon
    }
    #expect(icon(HarnessSessionSummary(state: "idle", status: .asleep)) == .agent(.asleep), "status wins")
    #expect(icon(HarnessSessionSummary(state: "idle", status: .unknown)) == .agent(.unknown))
    let window = LimitStatus(kind: .window, resetsAt: Date().addingTimeInterval(3600))
    #expect(icon(HarnessSessionSummary(state: "limited", limit: window)) == .agent(.pausedTillReset))
    #expect(icon(HarnessSessionSummary(state: "limited")) == .agent(.pausedForCredit))
    let stopping = icon(HarnessSessionSummary(state: "working", stop: AgentStop(state: .pending)))
    #expect(stopping == .agent(.stopsAfterTurn))
    #expect(stopping?.look().badge?.symbol == "pause")
    #expect(icon(HarnessSessionSummary(state: "working")) == .agent(.waitingOnAI))
    #expect(icon(HarnessSessionSummary(state: "working", tool: true)) == .agent(.waitingOnWorker))
    #expect(icon(HarnessSessionSummary(state: "idle", agentEnding: "restarting")) == .agent(.restarting))
    #expect(icon(HarnessSessionSummary(state: "idle", agentEnding: "stopped")) == .agent(.exiting))
    #expect(icon(nil) == .agent(.starting), "no summary yet")
  }

  /// An inactive row is the Mac's ghost row (isos-3, item 184507): grey italic name, no
  /// fade of the whole row; its sparkle leads, outlined as an off row (Held too), from
  /// the listing's `status`, else the fallback.
  @MainActor
  @Test func eachInactiveStateHasTheMacsLook() {
    func conversation(
      stop: AgentStop? = nil, elsewhere: Bool = false, status: AgentStatus? = nil, mail: Int? = nil
    ) -> HarnessConversation {
      HarnessConversation(
        location: "ms", id: "2026-11-29-101010+1100-tabs", stamp: "2026-11-29-101010+1100",
        short: "tabs", activeElsewhere: elsewhere, stop: stop, status: status, mail: mail)
    }
    let inactive = HarnessInactiveRow(conversation: conversation()).sidebarRow
    #expect(inactive.quiet)
    #expect(inactive.leadingIcon == .agent(.inactive, sessionRuns: false))
    #expect(inactive.leadingIcon.look().fill == .outline)
    #expect(inactive.iconOpacity == 1)

    let elsewhere = HarnessInactiveRow(conversation: conversation(elsewhere: true)).sidebarRow
    #expect(elsewhere.quiet)
    #expect(elsewhere.leadingIcon == .agent(.activeElsewhere, sessionRuns: false))
    #expect(elsewhere.leadingIcon.look().fill == .outline)
    #expect(elsewhere.iconOpacity == 1)

    let stopped = HarnessInactiveRow(conversation: conversation(stop: AgentStop(state: .stopped)))
      .sidebarRow
    #expect(stopped.quiet)
    #expect(stopped.leadingIcon == .agent(.stopped, sessionRuns: false))
    #expect(stopped.leadingIcon.look().fill == .outline)
    #expect(stopped.iconOpacity == 1, "an outline is faint enough")

    let pending = HarnessInactiveRow(conversation: conversation(stop: AgentStop(state: .pending)))
    #expect(pending.sidebarRow.leadingIcon == .agent(.stopped, sessionRuns: false), "as its words")
    let mail = HarnessInactiveRow(
      conversation: conversation(stop: AgentStop(state: .stopped), mail: 2))
    #expect(mail.sidebarRow.leadingIcon == .agent(.stoppedHasMail, sessionRuns: false))
    #expect(mail.sidebarRow.leadingIcon.look().tone == .idle, "scopekit 30: held with mail is idle, not red")
    let listed = HarnessInactiveRow(conversation: conversation(status: .failed))
    #expect(listed.sidebarRow.leadingIcon == .agent(.failed, sessionRuns: false), "status wins")

    // An active agent that is stopped is not faded: only the inactive row is quiet.
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let active = HarnessAgentRow(
      info: info, summary: HarnessSessionSummary(state: "idle", stop: AgentStop(state: .stopped))
    ).sidebarRow
    #expect(!active.quiet)
    #expect(active.leadingIcon == .agent(.stopped))
    #expect(active.iconOpacity == 1)
  }

  /// An off row says the state the listing gives it, in its note and spoken label, the same
  /// state its icon draws: Failed wins over a stop (isos-2, review F1).
  @MainActor
  @Test func anOffRowSaysItsListedState() {
    func row(stop: AgentStop? = nil, status: AgentStatus? = nil, mail: Int? = nil)
      -> HarnessSidebarRow
    {
      HarnessInactiveRow(
        conversation: HarnessConversation(
          location: "ms", id: "2026-11-29-101010+1100-tabs", stamp: "2026-11-29-101010+1100",
          short: "tabs", activeElsewhere: false, stop: stop, status: status, mail: mail)
      ).sidebarRow
    }
    let failed = row(stop: AgentStop(state: .stopped), status: .failed)
    #expect(failed.note == "Failed")
    #expect(failed.label == "tabs, Failed")
    #expect(failed.status == .failed)
    #expect(failed.leadingIcon == .agent(.failed, sessionRuns: false))

    let exited = row(status: .exited)
    #expect(exited.note == "Exited")
    #expect(exited.label == "tabs, Exited")

    let mail = row(status: .stoppedHasMail)
    #expect(mail.note == "Held (has mail)")
    #expect(mail.label == "tabs, Held (has mail)")
    #expect(mail.status == .stopped)

    let fallback = row(stop: AgentStop(state: .stopped), mail: 1)
    #expect(fallback.note == "Held (has mail)", "the fallback says it too")

    let inactive = row()
    #expect(inactive.note == nil)
    #expect(inactive.label == "tabs, Inactive")
  }

  /// A shell's cog spins on its own worker's ticks; a shell with no worker id (an older maha)
  /// has no kick, so it never turns on its agent's output (review F2).
  @MainActor
  @Test func aShellWithNoWorkerHasNoKick() {
    let fake = FakeHarness()
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now), token: "tok",
      session: fake.session)
    let old = HarnessShell(name: "1", sandboxed: true, busy: true)
    #expect(CogKick.shell(old, harness: harness, session: "s1") == nil)
    let new = HarnessShell(name: "1", sandboxed: true, busy: true, worker: "w1")
    #expect(CogKick.shell(new, harness: harness, session: "s1")?.worker == "w1")
  }

  /// A status word alone (the window's icon, a bare row) maps to its agent state.
  @Test func aStatusWordMapsToItsAgentState() {
    #expect(AgentStatus(kind: .working) == .waitingOnAI)
    #expect(AgentStatus(kind: .approval) == .needsApproval)
    #expect(AgentStatus(kind: .waiting) == .hasQuestion)
    #expect(AgentStatus(kind: .held) == .pausedByPacer)
    #expect(AgentStatus(kind: .paused) == .asleep)
    #expect(AgentStatus(kind: .elsewhere) == .activeElsewhere)
    #expect(AgentStatus(kind: .failed) == .failed)
    #expect(AgentStatus(kind: .exited) == .exited)
    #expect(AgentStatus(kind: .inactive) == .inactive)
  }

  /// A shell's cog: maha's `status`, else Running while busy and Idle otherwise; the
  /// unsandboxed shell's cog is the same as a sandboxed one's: its triangle follows the name
  /// (item 101631), and a state's own badge shows as on any cog.
  @Test func aShellsCogFollowsItsStatus() {
    func shell(sandboxed: Bool = true, busy: Bool = false, status: WorkerStatus? = nil)
      -> HarnessShell
    {
      HarnessShell(
        name: sandboxed ? "1" : HarnessShell.unsandboxedName, sandboxed: sandboxed, busy: busy,
        status: status)
    }
    #expect(RowIconState.shellRow(shell()) == .shell(.idle, unsandboxed: false))
    #expect(RowIconState.shellRow(shell(busy: true)) == .shell(.running, unsandboxed: false))
    #expect(RowIconState.shellRow(shell(status: .queued)) == .shell(.queued, unsandboxed: false))
    #expect(RowIconState.shellRow(shell(busy: true)).look() == WorkerStatus.running.look)
    let bang = RowIconState.shellRow(shell(sandboxed: false)).look()
    #expect(bang.badge == nil, "no triangle on the corner")
    #expect(bang == WorkerStatus.idle.look)
    let asking = RowIconState.shellRow(shell(sandboxed: false, status: .needsApproval)).look()
    #expect(asking.badge?.symbol == "hand.raised.fill", "a state's own badge wins")
  }

  /// The transcript's working line draws Waiting on AI's sparkle, and Tool running's,
  /// ticking, on a tool call.
  @Test func theWorkingLineDrawsTheSparkle() {
    #expect(HarnessAgentScreen.workingIcon(look: .working) == AgentStatus.waitingOnAI.look())
    #expect(HarnessAgentScreen.workingIcon(look: .tool) == AgentStatus.waitingOnWorker.look())
    #expect(HarnessAgentScreen.workingIcon(look: .tool).motion == .tick)
    #expect(HarnessAgentScreen.workingIcon(look: .working).shape == .sparkle)
  }

  @Test func onlyApprovalRaisesTheHand() {
    let hands = SessionStatusKind.allCases.filter { $0.glyph.hasPrefix("hand.raised") }
    #expect(hands == [.approval])
  }

  /// The asleep design: the shown word is "asleep" (the wire keeps `paused`).
  @Test func anAsleepRowSaysAsleep() {
    #expect(SessionStatusKind.paused.words == "asleep")
    #expect(SessionStatusKind.paused.glyph == "moon.zzz.fill")
  }

  @Test func aLimitedRowIsOrangeWithTheHourglassAndSaysSo() {
    #expect(SessionStatusKind.limited.tone == SessionStatusKind.approval.tone, "the attention tone")
    #expect(SessionStatusKind.limited.glyph == SessionStatusKind.limited.symbol)
    #expect(SessionStatusKind.limited.words == "limited")
    #expect(SessionStatusKind.mostUrgent([.idle, .limited, .working]) == .limited, "carried up")
  }

  /// A limited agent's words (isos-5): until its window's reset, out of credit, or plain
  /// "Limited" from a harness that sent the state alone; none when not limited.
  @Test func aLimitedAgentsWordsSayWhyAndUntilWhen() {
    let utc = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_795_000_000)  // 11:06:40 UTC
    let window = HarnessSessionSummary(
      state: "limited", limit: LimitStatus(kind: .window, resetsAt: now.addingTimeInterval(3600)))
    #expect(HarnessRowText.limitWords(window, status: .limited, now: now, timeZone: utc) == "Limited · until 12:06")
    let credit = HarnessSessionSummary(state: "limited", limit: LimitStatus(kind: .credit))
    #expect(HarnessRowText.limitWords(credit, status: .limited) == "Limited · out of credit")
    #expect(HarnessRowText.limitWords(HarnessSessionSummary(state: "limited"), status: .limited) == "Limited")
    #expect(HarnessRowText.limitWords(credit, status: .working) == nil, "not limited: no words")
  }

  /// The account the limit was hit on, in brackets after "Limited" (item 121617, isos-1).
  @Test func aLimitedAgentsWordsNameTheAccount() {
    let utc = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_795_000_000)  // 11:06:40 UTC
    let window = HarnessSessionSummary(
      state: "limited",
      limit: LimitStatus(kind: .window, resetsAt: now.addingTimeInterval(3600), account: "anthropic2"))
    #expect(
      HarnessRowText.limitWords(window, status: .limited, now: now, timeZone: utc)
        == "Limited (anthropic2) · until 12:06")
    let credit = HarnessSessionSummary(
      state: "limited", limit: LimitStatus(kind: .credit, account: "work"))
    #expect(HarnessRowText.limitWords(credit, status: .limited) == "Limited (work) · out of credit")
  }

  /// The account named `default` reads `anthropic1` in the Limited words, as on the Mac
  /// (scopekit 20.3.0's `LimitStatus.words`).
  @Test func aLimitedAgentsWordsSayAnthropic1ForDefault() {
    let credit = HarnessSessionSummary(
      state: "limited", limit: LimitStatus(kind: .credit, account: "default"))
    #expect(HarnessRowText.limitWords(credit, status: .limited) == "Limited (anthropic1) · out of credit")
  }

  @MainActor
  @Test func aLimitedAgentsRowSaysItsLimit() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let credit = HarnessSessionSummary(state: "limited", limit: LimitStatus(kind: .credit))
    let row = HarnessAgentRow(info: info, summary: credit).sidebarRow
    #expect(row.status == .limited)
    #expect(row.limit == "Limited · out of credit")
    #expect(row.label.contains("Limited · out of credit"), "the label: \(row.label)")
    let idle = HarnessAgentRow(info: info, summary: HarnessSessionSummary(state: "idle")).sidebarRow
    #expect(idle.limit == nil)
  }

  // MARK: Working in (item 102545)

  /// The agent's row stays at home; where it works shows as a small line under its name,
  /// in the Mac's Working In words: `./` below its home, `$/` elsewhere, nothing at home.
  @MainActor
  @Test func anAgentsRowSaysWhereItWorksFromItsHome() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    func row(_ state: String, package: String? = nil, home: String?, cwd: String?) -> HarnessSidebarRow {
      var summary = HarnessSessionSummary(state: state, title: "release")  // the name is the package's (153922)
      summary.package = package
      summary.home = home
      summary.cwd = cwd
      return HarnessAgentRow(info: info, summary: summary).sidebarRow
    }
    #expect(row("working", home: "tools", cwd: "tools/src/views").workingIn == "./src/views/")
    #expect(row("working", home: ".", cwd: "docs/plans").workingIn == "./docs/plans/", "home at the root")
    #expect(row("working", home: "tools", cwd: "docs/plans").workingIn == "$/docs/plans/")
    #expect(row("idle", home: "tools", cwd: ".").workingIn == "$/", "the root, at rest too")
    #expect(row("working", home: "tools", cwd: "tools").workingIn == nil, "at home: no line")
    #expect(row("working", package: "docs/notes.md.agent", home: "tools", cwd: "docs").workingIn == nil,
      "the package's folder is its home")
    #expect(row("working", home: nil, cwd: "docs").workingIn == nil, "an older harness: the tree says it")
  }

  /// A screen reader hears the same words, after the name (the package folder's, 153922);
  /// nothing at home.
  @MainActor
  @Test func aScreenReaderHearsWhereTheAgentWorks() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    func label(package: String, cwd: String?) -> String {
      var summary = HarnessSessionSummary(state: "idle")
      summary.package = package
      summary.cwd = cwd
      return HarnessAgentRow(info: info, summary: summary).sidebarRow.label
    }
    #expect(
      label(package: "tools/release.agent", cwd: "docs/plans").hasPrefix(
        "release, working in $/docs/plans/, "))
    #expect(!label(package: "docs/release.agent", cwd: "docs").contains("working in"))
    #expect(
      !label(package: "docs/release.agent", cwd: "docs").contains("docs/"), "at home: nothing to say")
  }

  /// A long path is cut in the middle to fit, keeping its start and its last folder: the
  /// row tries the whole words, then each shorter cut, longest first.
  @Test func aLongWorkingInIsCutInTheMiddle() {
    #expect(
      HarnessRowText.workingInCuts("$/docs/designs/old/plans/")
        == ["$/docs/designs/old/plans/", "$/docs/designs/…/plans/", "$/docs/…/plans/", "$/…/plans/"])
    #expect(HarnessRowText.workingInCuts("$/docs/plans/") == ["$/docs/plans/", "$/…/plans/"])
    #expect(HarnessRowText.workingInCuts("./views/") == ["./views/"], "one folder: nothing to cut")
    #expect(HarnessRowText.workingInCuts("$/") == ["$/"])
  }
}
