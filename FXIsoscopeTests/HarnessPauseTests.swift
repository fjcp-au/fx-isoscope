import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Pausing from the phone, now the harness's (fx-macroharness 1.5.0, "Pausing"; the Mac's
/// FXMacroscope 1.42.0): an agent's Pause is one `pause` request, and the harness sends
/// MICA's blank Enters; a terminal's Pause and Resume are its `label`, a label only. Both
/// come from any client, watching or not. Pause Inactive Sessions sends one of each per
/// inactive session.
@MainActor
struct HarnessPauseTests {
  final class Sent: @unchecked Sendable {
    var payloads: [String] = []
    var requests: [HarnessRequest] = []
  }

  /// A watch whose `pause` the harness answers with `answer` (a refusal's words, or nil).
  private func watch(
    refusing refusal: String? = nil
  ) -> (HarnessAgentWatch, Sent) {
    let sent = Sent()
    let calls = HarnessSessionCalls(
      queue: { _, _ in .success("q1") },
      unqueue: { _, _ in .success(()) },
      pause: { session in
        sent.requests.append(.pause(session: session))
        return refusal.map { .failure(HarnessCallFailure(message: $0)) } ?? .success(())
      })
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { payload, _ in
      sent.payloads.append(payload)
    }
    watch.attached()
    return (watch, sent)
  }

  private func feed(_ watch: HarnessAgentWatch, _ lines: [String]) {
    for line in lines { watch.receive(.event(session: "s1", payload: line)) }
  }

  private static let prompt =
    #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#
  private static func title(_ activity: String) -> String {
    #"{"type":"title","activity":"\#(activity)"}"#
  }
  private static let idleAtPrompt = [title("idle"), prompt]

  // MARK: The watch (the agent screen's Pause Session)

  @Test func aPauseIsOneRequestAndNoInput() async {
    let (watch, sent) = watch()
    feed(watch, Self.idleAtPrompt)
    #expect(watch.canPause)
    #expect(watch.pause())
    #expect(watch.isPausing && !watch.canPause, "asked: no second one")
    #expect(await eventually { !watch.pauseAsked })
    #expect(sent.requests == [.pause(session: "s1")])
    #expect(sent.payloads.isEmpty, "the harness sends the blank Enters, not the phone")
  }

  @Test func theSummarySaysWhileThePauseGoes() async {
    let (watch, _) = watch()
    feed(watch, Self.idleAtPrompt)
    watch.pause()
    #expect(await eventually { !watch.pauseAsked })
    watch.summaryChanged(HarnessSessionSummary(state: "idle", pausing: true))
    #expect(watch.isPausing && !watch.canPause)
    feed(watch, [Self.title("away"), Self.prompt])
    watch.summaryChanged(HarnessSessionSummary(state: "paused"))
    #expect(!watch.isPausing)
    #expect(!watch.canPause, "paused already")
  }

  @Test func aRefusalSaysWhy() async {
    let (watch, _) = watch(refusing: "MICA is working")
    feed(watch, Self.idleAtPrompt)
    #expect(watch.pause())
    #expect(await eventually { !watch.pauseAsked })
    #expect(watch.transcript.plainText.contains("Couldn't put it to sleep: MICA is working."))
    #expect(watch.canPause, "free to ask again")
  }

  @Test func onlyAnIdleSessionAtItsPromptWithNothingQueuedPauses() {
    let (watch, sent) = watch()
    #expect(!watch.canPause, "no prompt yet")
    feed(watch, [Self.title("working")])
    #expect(!watch.pause())
    feed(watch, Self.idleAtPrompt)
    #expect(watch.canPause)
    watch.summaryChanged(
      HarnessSessionSummary(
        state: "idle", queued: [HarnessQueuedLine(id: "q1", source: "watcher", text: "next")]))
    #expect(!watch.canPause, "something queued for its next prompt")
    watch.summaryChanged(HarnessSessionSummary(state: "idle", pausing: true))
    #expect(!watch.canPause, "another client's pause is going")
    watch.summaryChanged(HarnessSessionSummary(state: "idle"))
    #expect(watch.canPause)
    watch.ended(nil)
    #expect(!watch.canPause, "ended")
    #expect(sent.requests.isEmpty)
  }

  @Test func theRefusalWords() {
    #expect(HarnessAgentWatch.pauseRefusal(.success(())) == nil)
    #expect(
      HarnessAgentWatch.pauseRefusal(.failure(HarnessCallFailure(message: "not idle")))
        == "not idle")
    #expect(
      HarnessRowText.couldNot("put it to sleep", "MICA is working")
        == "The harness wouldn’t put it to sleep: MICA is working.")
    #expect(HarnessRowText.couldNot("wake it", "gone.") == "The harness wouldn’t wake it: gone.")
  }

  // MARK: The connection (rows, the terminal screen, Pause Inactive Sessions)

  /// A harness online, answering `pause` (refused for `refusing`) and `label` as 1.5.0 does.
  private func online(_ fake: FakeHarness, refusing: Set<String> = []) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "pause" where refusing.contains(session):
        return .init(
          status: 200,
          lines: [
            #"{"type":"error","req":"\#(req)","session":"\#(session)","message":"MICA is working"}"#
          ])
      case "pause":
        return .init(
          status: 200, lines: [#"{"type":"pausing","req":"\#(req)","session":"\#(session)"}"#])
      case "queue":
        return .init(
          status: 200,
          lines: [#"{"type":"queued","req":"\#(req)","session":"\#(session)","id":"q1"}"#])
      case "label":
        let paused = object["paused"] as? Bool ?? false
        return .init(
          status: 200,
          lines: [
            #"{"type":"labelled","req":"\#(req)","session":"\#(session)","paused":\#(paused)}"#
          ])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    try? await Task.sleep(for: .milliseconds(100))  // the first list is in
    return harness
  }

  private func say(_ harness: HarnessConnection, _ line: String) {
    guard let message = HarnessMessage(line: line) else {
      Issue.record("not a message: \(line)")
      return
    }
    harness.handle(.message(message))
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  private func start(
    _ harness: HarnessConnection, _ session: String, kind: String, location: String = "ms",
    summary: String
  ) {
    say(
      harness,
      #"{"type":"session-started","session":"\#(session)","kind":"\#(kind)","location":"\#(location)","summary":\#(summary)}"#
    )
  }

  @Test func aRowPausesAnAgentWithOneRequestAndNoAttach() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(harness, "s1", kind: "agent", summary: #"{"state":"working"}"#)
    #expect(!harness.canPause("s1"), "working")
    say(harness, #"{"type":"session-updated","session":"s1","summary":{"state":"idle","pausing":true}}"#)
    #expect(!harness.canPause("s1"), "a pause is going")
    say(harness, #"{"type":"session-updated","session":"s1","summary":{"state":"idle"}}"#)
    #expect(harness.canPause("s1"))
    #expect(!harness.canResume("s1"), "an agent resumes when sent something")

    #expect(await harness.pause("s1") == nil)
    #expect(requests(fake, "pause").map { $0["session"] as? String } == ["s1"])
    #expect(requests(fake, "attach").isEmpty && requests(fake, "input").isEmpty)
    harness.suspend()
  }

  /// The asleep design: an agent kept awake can't be put to sleep (greyed, and refused
  /// without asking the harness), and unticking Keep Awake
  /// sends `/stay-awake-off` (scopekit 10.2.0's name) on the harness's queue when no watch is attached.
  @Test func anAgentKeptAwakeIsNeverPutToSleep() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(
      harness, "s1", kind: "agent",
      summary: #"{"state":"idle","stay_awake":true,"can_stay_awake":true}"#)
    start(harness, "s2", kind: "agent", summary: #"{"state":"idle","can_stay_awake":true}"#)
    #expect(harness.staysAwake("s1") && harness.canStayAwake("s1"))
    #expect(!harness.canPause("s1") && harness.canPause("s2"))
    #expect(await harness.pause("s1") == HarnessConnection.staysAwakeNote)
    #expect(requests(fake, "pause").isEmpty)

    #expect(await harness.setStayAwake("s1", on: false) == nil)
    #expect(requests(fake, "queue").map { $0["text"] as? String } == ["/stay-awake-off"])
    harness.suspend()
  }

  /// Keep Awake sends only a change: setting it to what it is sends nothing.
  @Test func keepAwakeSendsOnlyAChange() {
    var sent: [Bool] = []
    KeepAwakeItem.pick(true, current: true) { sent.append($0) }
    KeepAwakeItem.pick(false, current: false) { sent.append($0) }
    #expect(sent.isEmpty)
    KeepAwakeItem.pick(true, current: false) { sent.append($0) }
    KeepAwakeItem.pick(false, current: true) { sent.append($0) }
    #expect(sent == [true, false])
  }

  @Test func noKeepAwakeWhereMICADoesntOfferIt() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(harness, "s1", kind: "agent", summary: #"{"state":"idle"}"#)
    start(harness, "t1", kind: "terminal", summary: #"{"paused":false}"#)
    #expect(!harness.canStayAwake("s1") && !harness.canStayAwake("t1"))
    #expect(await harness.setStayAwake("s1", on: true) == HarnessConnection.stayAwakeNote)
    #expect(requests(fake, "queue").isEmpty)
    harness.suspend()
  }

  @Test func aRefusedPauseComesBack() async {
    let fake = FakeHarness()
    let harness = await online(fake, refusing: ["s1"])
    start(harness, "s1", kind: "agent", summary: #"{"state":"idle"}"#)
    #expect(await harness.pause("s1") == "MICA is working")
    #expect(harness.canPause("s1"), "nothing asked any more")
    harness.suspend()
  }

  @Test func aTerminalPausesAndResumesByItsLabel() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(harness, "s2", kind: "terminal", summary: #"{"rows":24,"cols":80}"#)
    #expect(!harness.canPause("s2"), "a harness before 1.5.0 keeps no label")
    say(
      harness,
      #"{"type":"session-updated","session":"s2","summary":{"rows":24,"cols":80,"paused":false,"running":false}}"#
    )
    #expect(harness.canPause("s2") && !harness.canResume("s2"))

    #expect(await harness.pause("s2") == nil)
    let label = requests(fake, "label").first
    #expect(label?["session"] as? String == "s2" && label?["paused"] as? Bool == true)
    #expect(harness.summary("s2")?.paused == true, "the reply shows at once, ahead of the summary")
    #expect(HarnessRowText.terminalStatus(harness.summary("s2")) == .paused)
    #expect(!harness.canPause("s2") && harness.canResume("s2"))

    #expect(await harness.resume("s2") == nil)
    #expect(requests(fake, "label").last?["paused"] as? Bool == false)
    #expect(harness.summary("s2")?.paused == false)
    #expect(requests(fake, "pause").isEmpty, "a terminal's pause is its label")
    harness.suspend()
  }

  /// Show Idle Agents (154511): an agent counts as idle once it has rested the linger; a
  /// working agent and a terminal never do.
  @Test func anIdleAgentCountsAsIdleAfterTheLinger() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    var clock = Date(timeIntervalSince1970: 1_000_000)
    harness.now = { clock }
    start(harness, "s1", kind: "agent", summary: #"{"state":"idle"}"#)
    start(harness, "s2", kind: "agent", summary: #"{"state":"working"}"#)
    start(harness, "s3", kind: "terminal", summary: #"{"paused":false,"running":false}"#)
    let started = clock
    #expect(harness.idleSessions().isEmpty, "the linger holds it in Active")
    #expect(harness.nextIdleLingerEnd() == started.addingTimeInterval(AgentFilter.idleLinger))
    clock += AgentFilter.idleLinger - 1
    #expect(harness.idleSessions().isEmpty, "still inside the linger")
    clock += 2
    #expect(harness.idleSessions() == ["s1"])
    #expect(harness.nextIdleLingerEnd() == nil)
    harness.suspend()
  }

  /// The listing's wiring (154511): Active drops an idle agent unless `showsIdle`, lists a
  /// working one either way; All Agents lists both.
  @Test func theListingHidesIdleAgentsInActiveUnlessShown() {
    func listed(_ view: AgentFilter, showsIdle: Bool, idle: Set<HarnessSessionID>) -> [String] {
      let agents = ["s1": "idle", "s2": "working"].sorted { $0.key < $1.key }.map {
        HarnessSessionInfo(
          session: $0.key, kind: HarnessKinds.agent, location: "tools/a", watchers: 0,
          summary: HarnessSessionSummary(state: $0.value))
      }
      return HarnessScreen.listing(
        sessions: agents, mail: [:], inactive: [],
        folders: [HarnessMicrospace(location: "tools/a", name: "a")],
        anonymous: false, view: view, showsIdle: showsIdle, idle: idle
      ).groups.flatMap(\.sessions).map(\.session).sorted()
    }
    #expect(listed(.active, showsIdle: false, idle: ["s1"]) == ["s2"])
    #expect(listed(.active, showsIdle: true, idle: ["s1"]) == ["s1", "s2"])
    #expect(listed(.active, showsIdle: false, idle: []) == ["s1", "s2"], "inside the linger")
    #expect(listed(.all, showsIdle: false, idle: ["s1"]) == ["s1", "s2"])
  }

  /// The row's `isIdle` reaches the filter: Active hides an idle agent unless it shows idle
  /// agents, and lists a working one either way.
  @Test func activeHidesAnIdleAgentUnlessShowingIdle() {
    let idle = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1, summary: nil)
    let row = HarnessScreen.conversation(running: idle, [:], isIdle: true)
    #expect(row.isIdle)
    #expect(!AgentFilter.active.lists(row))
    #expect(AgentFilter.active.lists(row, showsIdle: true))
    #expect(AgentFilter.all.lists(row))
  }

  // MARK: The list

  @Test func aTerminalHasNoRowOfItsOwn() {
    let paused = HarnessSessionInfo(
      session: "s2", kind: "terminal", location: "ms", watchers: 1,
      summary: HarnessSessionSummary(paused: true, running: false))
    let quiet = HarnessSessionInfo(
      session: "s3", kind: "terminal", location: "ms", watchers: 1,
      summary: HarnessSessionSummary(paused: false, running: false))
    func listed(_ view: AgentFilter) -> [String] {
      HarnessScreen.listing(
        sessions: [paused, quiet], mail: [:], inactive: [], folders: [], anonymous: false,
        view: view
      ).groups.flatMap(\.sessions).map(\.session)
    }
    for view in AgentFilter.allCases {
      #expect(listed(view).isEmpty, "\(view.title)")
    }
  }

  @Test func aTerminalRowReadsItsLabelAndItsCommand() {
    #expect(HarnessRowText.terminalStatus(nil) == .idle)
    #expect(HarnessRowText.terminalStatus(HarnessSessionSummary(rows: 24)) == .idle, "older harness")
    #expect(HarnessRowText.terminalStatus(HarnessSessionSummary(paused: false, running: true)) == .working)
    #expect(HarnessRowText.terminalStatus(HarnessSessionSummary(paused: true, running: true)) == .paused)
    #expect(
      HarnessSessionSummary.statusDiffers(
        HarnessSessionSummary(paused: false), HarnessSessionSummary(paused: true)))
  }
}
