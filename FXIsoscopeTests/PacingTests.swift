import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The pace to the quota on the phone (isos-1 of fx-agents-arch
/// `docs/2026-11-28-pace-to-quota-design.md`, and of `docs/2026-11-29-pacer-entity-design.md`):
/// the pacer's state kept per window, the Pacer row and screen (scopekit's `PacerPane`), the
/// Pace menu, and the held row.
@MainActor
struct PacingTests {
  private static let now = Date(timeIntervalSince1970: 1_795_000_000)

  private static func pacing(
    speed: PaceSpeed? = .onCourse, policy: PacePolicy? = .finish, override: PaceOverride? = nil,
    target: Double? = 0.9
  ) -> Pacing {
    Pacing(
      policy: policy, override: override, speed: speed, slots: 6, inUse: 4, reason: .window,
      limitingWindow: "five_hour",
      windows: [
        PaceWindow(
          name: "five_hour", target: target, projected: 0.88,
          resetsAt: now.addingTimeInterval(3600), slots: 6),
        PaceWindow(name: "seven_day", target: 0.9, resetsAt: now.addingTimeInterval(2 * 86400)),
      ],
      observedAt: now)
  }

  private static let limits = MicaUsageLimits(
    source: MicaUsageLimits.claudeSubscription, observedAt: now,
    windows: [
      .init(name: "five_hour", utilization: 0.62, resetsAt: now.addingTimeInterval(3600)),
      .init(name: "seven_day", utilization: 0.4, resetsAt: now.addingTimeInterval(2 * 86400)),
    ])

  private func harness() -> HarnessConnection {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  @Test func theWindowKeepsThePacersLastState() {
    let harness = harness()
    #expect(harness.pacing == nil, "nothing until a pacing event")
    harness.handle(.message(.pacing(Self.pacing())))
    harness.handle(.message(.pacing(Self.pacing(speed: .stopped))))
    #expect(harness.pacing?.speed == .stopped, "the last value")
  }

  private static func pane(
    _ pacing: Pacing?, limits: [MicaUsageLimits] = [limits], held: [String] = []
  ) -> PacerPane {
    PacerRow.pane(
      pacing: pacing, limits: limits, spends: [:], accounts: nil, held: held, now: now,
      timeZone: TimeZone(identifier: "Australia/Sydney")!)
  }

  /// Every harness paces (scopekit 23.0.0): before the first `pacing` event the row reads a
  /// dash, greyed, with no menu and no figures yet.
  @Test func theRowReadsADashBeforeTheFirstEvent() {
    let waiting = Self.pane(nil)
    #expect(waiting.rowText == "Pacer · \(PacerPane.none)")
    #expect(waiting.isGreyed && !waiting.menuEnabled)
    #expect(waiting.sections.isEmpty)
    #expect(waiting.emptyText == "No figures yet")
  }

  @Test func theRowShowsTheSpeedAndOrangeOnlyForStopped() {
    let live = Self.pane(Self.pacing())
    #expect(live.rowText.hasPrefix("Pacer · On course"), "\(live.rowText)")
    #expect(!live.isGreyed && live.menuEnabled && !live.isStopped)
    #expect(live.emptyText == nil)
    #expect(live.sections.contains(.windows))
    #expect(Self.pane(Self.pacing(speed: .stopped)).isStopped)
  }

  @Test func stoppedWinsOverOff() {
    let off = Self.pane(Self.pacing(policy: .off))
    #expect(off.rowText == "Pacer · Off")
    #expect(!off.isGreyed, "Off is a choice, not missing figures")
    let stopped = Self.pane(Self.pacing(speed: .stopped, policy: .off))
    #expect(stopped.isStopped)
    #expect(stopped.rowText != "Pacer · Off", "\(stopped.rowText)")
  }

  /// Navigation states: the gauge's look is scopekit's Pacer table: Starting before the first
  /// figures, a blue outline when off, red for a stop for credit, green while holding back,
  /// blue otherwise.
  @Test func theRowsGaugeFollowsThePacersState() {
    let outline = NavLook(tone: .ended, filled: false)
    #expect(PacerRowView.state(nil) == .starting, "before the first figures")
    #expect(PacerRowView.state(Self.pacing(policy: .off)).look == outline, "off")
    #expect(PacerRowView.state(Self.pacing()).look == NavLook(tone: .idle, filled: true))
    #expect(PacerRowView.state(Self.pacing(speed: .slowing)).look == NavLook(tone: .working, filled: true))
    #expect(PacerRowView.state(Self.pacing(speed: .stopped)).name == "Holding back")
    var credit = Self.pacing(speed: .stopped)
    credit.reason = .credit
    #expect(PacerRowView.state(credit).look == NavLook(tone: .needsYou, filled: true))
  }

  /// The pacer reads Claude's subscription: another source's figures are no figures to it.
  @Test func thePaneUsesTheSubscriptionsFiguresOnly() {
    var api = Self.limits
    api.source = "api"
    #expect(Self.pane(Self.pacing(), limits: [api]) == Self.pane(Self.pacing(), limits: []))
    #expect(Self.pane(Self.pacing(), limits: [api, Self.limits]) == Self.pane(Self.pacing()))
  }

  @Test func theHeldAgentsAreInTheSlotsSection() {
    let pane = Self.pane(Self.pacing(), held: ["reviewer"])
    #expect(pane.heldAgents == ["reviewer"])
    #expect(pane.sections.first == .slots)
  }

  // MARK: The account switch (isos-12, item 213420)

  /// The pacer's latest switch is the first note under the headline, in scopekit's words
  /// (`default` reads `anthropic1`), as the Mac's.
  @Test func theReasonLineShowsTheAccountSwitch() {
    var switched = Self.pacing(override: PaceOverride(policy: .maximum, by: "user"))
    switched.accountSwitch = PaceAccountSwitch(from: "default", to: "anthropic2", why: .spent)
    let harness = harness()
    harness.handle(.message(.pacing(switched)))
    #expect(harness.pacing?.accountSwitch == switched.accountSwitch, "the window keeps it")
    let pane = Self.pane(harness.pacing)
    #expect(pane.switchNote == "On anthropic2: anthropic1 spent")
    #expect(PacerScreen.notesUnder(pane) == [pane.switchNote, pane.overrideNote].compactMap { $0 })
    #expect(PacerScreen.notesUnder(pane).first == pane.switchNote)
  }

  @Test func noSwitchYetLeavesTheOverrideAlone() {
    let pane = Self.pane(Self.pacing(override: PaceOverride(policy: .maximum, by: "user")))
    #expect(pane.switchNote == nil)
    #expect(PacerScreen.notesUnder(pane) == [pane.overrideNote].compactMap { $0 })
    #expect(PacerScreen.notesUnder(Self.pane(Self.pacing())).isEmpty, "no switch, no override")
  }

  @Test func theMenuLeavesOutTheChosenPolicysOverride() {
    let menu = PaceMenu(Self.pacing())
    let groups = PaceMenuItems.overrideGroups(menu, policy: .finish)
    #expect(groups.map(\.choice) == [.economy, .maximum, .off])
    #expect(menu.back == nil, "no Back without an override")
    let overridden = PaceMenu(Self.pacing(override: PaceOverride(policy: .maximum, by: "user")))
    #expect(overridden.back?.change == .back)
  }

  @Test func aHeldAgentsRowSaysWaitingForASlotInTheNeutralTone() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let held = HarnessSessionSummary(state: "idle", paceHold: .pace)
    let row = HarnessAgentRow(info: info, summary: held).sidebarRow
    #expect(row.status == .held, "scki 10's held state")
    #expect(row.note == "Waiting for a slot")
    #expect(row.limit == nil)
    #expect(row.label.contains("Waiting for a slot"), "the label: \(row.label)")
    #expect(HarnessRowText.noteWords(held, status: .working) == nil, "only while held")
    let idle = HarnessAgentRow(info: info, summary: HarnessSessionSummary(state: "idle")).sidebarRow
    #expect(idle.note == nil)
  }

  /// A window-limited row past its reset, whose try the pacer holds, waits for a slot, not
  /// the limit (item 180610, held-isos; scopekit 20.1.0). maha sends `held` on a limited row
  /// for a window limit only, so a credit limit keeps its words.
  @Test func aHeldLimitedRowSaysWaitingForASlotWithNoLimitWords() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let window = LimitStatus(kind: .window, resetsAt: Date().addingTimeInterval(-60))
    let both = HarnessSessionSummary(state: "limited", limit: window, paceHold: .pace)
    let row = HarnessAgentRow(info: info, summary: both).sidebarRow
    #expect(row.status == .held)
    #expect(row.note == "Waiting for a slot")
    #expect(row.limit == nil)
    #expect(HarnessRowText.limitWords(both, status: row.status) == nil)
    #expect(row.label.contains("Waiting for a slot"), "the label: \(row.label)")
    #expect(!row.label.contains("Limited"), "the label: \(row.label)")
    let credit = HarnessSessionSummary(state: "limited", limit: LimitStatus(kind: .credit))
    let creditRow = HarnessAgentRow(info: info, summary: credit).sidebarRow
    #expect(creditRow.limit != nil, "no hold: the limit's words")
    #expect(creditRow.note == nil)
  }

  @Test func anEndingRowsWordsWinOverTheHold() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let both = HarnessSessionSummary(state: "idle", agentEnding: "restarting", paceHold: .pace)
    let row = HarnessAgentRow(info: info, summary: both).sidebarRow
    #expect(row.note == nil)
    let words = HarnessConnection.AgentEnding(both)?.words
    #expect(words != nil)
    #expect(row.label.contains(words ?? "-"), "the label: \(row.label)")
    #expect(!row.label.contains("Waiting for a slot"), "the label: \(row.label)")
  }

  @Test func theMenuSendsNothingBeforeTheHarnessHasAPacer() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    let sets = { fake.seen.filter { FakeHarness.request($0.body).type == "pacing-set" }.count }
    harness.setPacing(.policy(.economy))
    try? await Task.sleep(for: .milliseconds(200))
    #expect(sets() == 0, "no pacing yet")
    harness.handle(.message(.pacing(Self.pacing())))
    harness.setPacing(.policy(.economy))
    #expect(await eventually { sets() == 1 })
    harness.handle(.stream(.opened(client: 4, resumed: true)))
    #expect(harness.pacing != nil, "a resumed client keeps it")
    harness.handle(.stream(.opened(client: 5, resumed: false)))
    #expect(harness.pacing == nil, "a new client's harness replays its own")
    harness.suspend()
  }
}
