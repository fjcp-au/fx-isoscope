import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The Microspace and Macrospace roll-ups (fx-agents-arch's navigation states design, isos-3):
/// a microspace's icon takes the highest state of its agents and their shells; the
/// macrospace's, of everything in it, its Macromail and Resuming too; Unknown while the phone
/// has no status. (Once item 125130's green active icon, hence the name.)
@MainActor
struct MicrospaceActiveTests {
  private static let microspaces = [
    HarnessMicrospace(location: "scopes/a", name: "a"),
    HarnessMicrospace(location: "scopes/b", name: "b"),
  ]

  private func session(
    _ id: String, kind: String = HarnessKinds.agent, at location: String = "scopes/a",
    _ summary: HarnessSessionSummary?
  ) -> HarnessSessionInfo {
    HarnessSessionInfo(session: id, kind: kind, location: location, watchers: 0, summary: summary)
  }

  private func states(
    _ sessions: [HarnessSessionInfo], inactive: [HarnessConversation] = [],
    view: AgentFilter = .allFiles
  ) -> [String: StateLevel2] {
    let listing = HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: inactive, folders: Self.microspaces,
      anonymous: false, view: view)
    return Dictionary(uniqueKeysWithValues: listing.groups.map { ($0.location, $0.state.level2) })
  }

  @Test func aRunningAgentThatNeedsYouListsUnderNeedsAttention() {
    let asking = session("s1", HarnessSessionSummary(status: .needsApproval))
    let idle = session("s2", HarnessSessionSummary(status: .idle))
    let askingRow = HarnessScreen.conversation(running: asking, [:])
    let idleRow = HarnessScreen.conversation(running: idle, [:])
    #expect(askingRow.waitingOnYou)
    #expect(!idleRow.waitingOnYou)
    #expect(AgentFilter.attention.lists(askingRow))
    #expect(!AgentFilter.attention.lists(idleRow))
  }

  @Test func aMicrospaceWithNoAgentsIsOff() {
    #expect(states([]) == ["scopes/a": .off, "scopes/b": .off])
  }

  @Test func theHighestStateUnderItWins() {
    let found = states([
      session("s1", HarnessSessionSummary(status: .idle)),
      session("s2", HarnessSessionSummary(status: .needsApproval)),
      session("s3", at: "scopes/b", HarnessSessionSummary(status: .waitingOnAI)),
    ])
    #expect(found == ["scopes/a": .waitingOnYou, "scopes/b": .working])
  }

  @Test func aBusyShellMakesAnIdleAgentsMicrospaceWorking() {
    let busy = HarnessShell(name: "1", sandboxed: true, busy: true)
    let found = states([session("s1", HarnessSessionSummary(shells: [busy], status: .idle))])
    #expect(found["scopes/a"] == .working)
  }

  @Test func anIdleShellPutsInNothing() {
    // Only shells are workers (wk-isos-1; scopekit 13 dropped the summary's other workers):
    // an idle agent with an idle shell leaves its microspace idle.
    let summary = HarnessSessionSummary(
      shells: [HarnessShell(name: "1", sandboxed: true, busy: false)], status: .idle)
    let levels = HarnessScreen.rollUpLevels(session("s1", summary), summary: summary)
    #expect(levels.count == 2, "the agent and its shell")
    #expect(!levels.contains { $0.1 })
    #expect(states([session("s1", summary)])["scopes/a"] != .waitingOnYou)
  }

  @Test func anAgentWithNoSummaryYetIsStarting() {
    let levels = HarnessScreen.rollUpLevels(session("s1", nil), summary: nil)
    #expect(levels.map { $0.0 } == [AgentStatus.starting.level2(sessionRuns: true)])
  }

  @Test func aRunningOrIdleTerminalCountsAsWorking() {
    let running = session(
      "t1", kind: HarnessKinds.terminal, HarnessSessionSummary(paused: false, running: true))
    let idle = session(
      "t2", kind: HarnessKinds.terminal, at: "scopes/b",
      HarnessSessionSummary(paused: false, running: false))
    #expect(states([running, idle]) == ["scopes/a": .working, "scopes/b": .working])
  }

  @Test func aPausedOrUnheardTerminalPutsInNothing() {
    let paused = session(
      "t1", kind: HarnessKinds.terminal, HarnessSessionSummary(paused: true, running: false))
    let unheard = session("t2", kind: HarnessKinds.terminal, nil)
    #expect(HarnessScreen.rollUpLevels(paused, summary: paused.summary).isEmpty)
    #expect(HarnessScreen.rollUpLevels(unheard, summary: nil).isEmpty)
    #expect(states([paused, unheard])["scopes/a"] == .off)
  }

  /// A file's view puts in nothing: its attached agent counts as an agent session of its
  /// own (item 084222).
  @Test func aFilesViewPutsInNothing() {
    let view = HarnessSessionSummary(state: "ok", path: "docs/a.md", microspace: "scopes/b")
    let found = states([session("v1", kind: HarnessKinds.viewer, at: "scopes/b/docs", view)])
    #expect(found["scopes/b"] ?? .off == .off)
  }

  @Test func theRollUpCountsWhatTheViewHides() {
    let found = states([session("s1", HarnessSessionSummary(status: .waitingOnAI))], view: .all)
    #expect(found["scopes/a"] == .working)
  }

  @Test func theMacrospaceCountsItsMacromailAndResuming() {
    let off = HarnessScreen.macrospaceState(
      sessions: [], summaries: [:], inactive: [], macromail: nil, resuming: nil)
    #expect(off.level2 == .off)
    let resting = HarnessScreen.macrospaceState(
      sessions: [session("s1", HarnessSessionSummary(status: .idle))], summaries: [:],
      inactive: [], macromail: NavState("Watching", .resting), resuming: nil)
    #expect(resting.level2 == .resting)
    let waiting = HarnessScreen.macrospaceState(
      sessions: [session("s1", HarnessSessionSummary(status: .idle))], summaries: [:],
      inactive: [], macromail: NavState("Failed", .off, waitingOnYou: true), resuming: nil)
    #expect(waiting.level2 == .waitingOnYou)
    let working = HarnessScreen.macrospaceState(
      sessions: [], summaries: [:], inactive: [], macromail: nil,
      resuming: NavState("Resuming", .working))
    #expect(working.level2 == .working)
  }

  @Test func theRollUpIsFilledAndTintedAsItsState() {
    let state = HarnessScreen.macrospaceState(
      sessions: [session("s1", HarnessSessionSummary(status: .waitingOnAI))], summaries: [:],
      inactive: [], macromail: nil, resuming: nil)
    #expect(state.look == NavLook(tone: .working, filled: true))
    #expect(state.words == "Working")
  }

  /// A macrospace whose only agent is starting is Resting, not pulsing: scopekit's roll-up
  /// counts Waking as Resting (item 112312); only the agent's own row pulses.
  @Test func aStartingRollUpRestsWithoutPulsing() {
    let state = HarnessScreen.macrospaceState(
      sessions: [session("s1", nil)], summaries: [:], inactive: [], macromail: nil, resuming: nil)
    #expect(state.level2 == .resting)
    #expect(!state.look.pulses)
    let resting = HarnessScreen.macrospaceState(
      sessions: [session("s1", HarnessSessionSummary(status: .idle))], summaries: [:],
      inactive: [], macromail: nil, resuming: nil)
    #expect(!resting.look.pulses)
  }

  @Test func withNoStatusItIsUnknownNotOff() {
    let off = NavRollUp.highest(levels: [])
    let unknown = NavRollUp.unlisted(listed: false, connectingSince: nil, failed: true)
    #expect(HarnessScreen.shown(off, unlisted: nil).level2 == .off)
    #expect(HarnessScreen.shown(off, unlisted: unknown).level2 == .unknown)
    #expect(HarnessScreen.macrospaceShown(off, rows: [], unlisted: nil).level2 == .off)
    #expect(HarnessScreen.macrospaceShown(off, rows: [], unlisted: unknown).level2 == .unknown)
  }

  /// A window to a fake harness whose stream has just opened: `list` is asked, and its reply
  /// isn't in yet (it comes only when the test awaits).
  private func justOpened() -> HarnessConnection {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now, host: nil)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.handle(.stream(.opened(client: 3, resumed: false)))
    return harness
  }

  /// A window paired through `AppState` to a fake harness with a real stream, whose `list`
  /// replies with `sessions` (as HarnessMacsTests' five-hour test): handling `.opened` alone
  /// never lists.
  private func listing(_ sessions: String = "") -> HarnessConnection {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      guard type == "list" else {
        return .init(status: 400, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
      return .init(
        status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[\#(sessions)]}"#])
    }
    let state = AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      harnessSession: fake.session, probe: { _ in .harness }, demo: nil)
    return state.pairHarness(PairingLink(string: fake.baseURL.absoluteString + "?t=tok")!)
  }

  /// Roll-up looks isos-2 (074106): connected 10 s and not yet listed, a microspace's and the
  /// macrospace's headings are Starting, blue, filled and pulsing (they were Unknown, a red
  /// outline, at once); 31 s in, Unknown.
  @Test func anUnlistedHarnessIsStartingAndPulsesThenUnknown() throws {
    let harness = justOpened()
    #expect(!harness.listedSinceOpen)
    let opened = try #require(harness.connectingSince)
    let off = NavRollUp.highest(levels: [])
    let early = harness.unlisted(now: opened.addingTimeInterval(10))
    let late = harness.unlisted(now: opened.addingTimeInterval(31))
    let shown = [
      HarnessScreen.shown(off, unlisted: early),
      HarnessScreen.macrospaceShown(off, rows: [], unlisted: early),
    ]
    for state in shown {
      #expect(state == .starting)
      #expect(state.look.tone == .idle && state.look.filled)
      #expect(HeadingIconView.pulses(state.look), "the heading pulses")
    }
    #expect(HarnessScreen.shown(off, unlisted: late).level2 == .unknown)
    #expect(HarnessScreen.macrospaceShown(off, rows: [], unlisted: late).level2 == .unknown)
  }

  /// Reopened and not yet listed, the sessions held from the last stream don't count (the
  /// registry keeps them until the first `list`): the macrospace is Starting, as each of its
  /// microspaces is, not Working (isos/reviewer, as the Mac's `macrospaceNavState`).
  @Test func aReopenedStreamsOldSessionsDontBeatStarting() async {
    let harness = listing(
      #"{"session":"s1","kind":"agent","location":"scopes/a","watchers":1,"summary":{"state":"working","conversation":"C1"}}"#
    )
    #expect(await eventually { harness.status.isOnline && harness.listedSinceOpen })
    #expect(harness.sessions.map(\.session) == ["s1"])
    harness.handle(.stream(.opened(client: 4, resumed: false)))
    #expect(!harness.listedSinceOpen)
    #expect(HarnessScreen.macrospaceState(of: harness).level2 == .working, "the old session")
    #expect(HarnessScreen.macrospaceShown(of: harness) == .starting)
  }

  /// The macrospace's own rows still beat its Starting (item 103339's review): a Working
  /// Mailer, or a Resuming row waiting on the user; a microspace shows Starting whatever it held.
  @Test func aWorkingMailerBeatsTheMacrospacesStarting() {
    let off = NavRollUp.highest(levels: [])
    let mailer = NavState("Delivering", .working)
    #expect(HarnessScreen.macrospaceShown(off, rows: [mailer], unlisted: .starting).level2 == .working)
    let waiting = NavState("Waiting", .waitingOnYou)
    #expect(HarnessScreen.macrospaceShown(off, rows: [waiting], unlisted: .starting).waitingOnYou)
    let resting = NavState("Idle", .resting)
    #expect(HarnessScreen.macrospaceShown(off, rows: [resting], unlisted: .starting) == .starting)
    let working = NavRollUp.highest(levels: [(.working, false)])
    #expect(HarnessScreen.shown(working, unlisted: .starting) == .starting)
  }

  /// Once listed, the roll-up is its own; a suspended window is Unknown at once.
  @Test func listedItIsItsOwnAndDownItIsUnknown() async {
    let harness = listing()
    #expect(await eventually { harness.status.isOnline && harness.listedSinceOpen })
    #expect(harness.unlisted() == nil)
    harness.suspend()
    #expect(harness.unlisted()?.level2 == .unknown)
  }

  @Test func onlyAPulsingLookPulses() {
    #expect(!HeadingIconView.pulses(nil))
    #expect(!HeadingIconView.pulses(NavRollUp.highest(levels: [(.resting, false)]).look))
    #expect(HeadingIconView.pulses(NavState.starting.look))
  }

  @Test func onlyTheMacrospacesRootHeadingIsTheMacrospace() {
    let root = HarnessLocation.heading(HarnessScreen.root, folder: nil, macrospace: "fx-agents")
    let microspace = HarnessLocation.heading("scopes/a", folder: nil, macrospace: "fx-agents")
    #expect(HarnessScreen.isMacrospace(root))
    #expect(!HarnessScreen.isMacrospace(microspace))
  }
}
