import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Inactive conversations on the harness path (fx-macroharness 0.11.0's `conversations`):
/// reading the reply, the conversations no session runs, when the list is asked for
/// again, resuming one, an older harness, and the list's view (Sessions, Microspaces, Conversations) per window.
@MainActor
struct HarnessConversationsTests {
  nonisolated private static let tabs =
    #"{"location":"ms","id":"2026-11-05-100000+1100-tabs","stamp":"2026-11-05-100000+1100","short":"tabs","slug":"tabs","last_active":1793833200,"active_elsewhere":false,"session":"s1"}"#
  nonisolated private static let held =
    #"{"location":"ms","id":"2026-11-03-100000+1100-held","stamp":"2026-11-03-100000+1100","short":"held","slug":"held","last_active":1793660400,"active_elsewhere":true}"#
  nonisolated private static let plain =
    #"{"location":"ms","id":"2026-11-01-100000+1100","stamp":"2026-11-01-100000+1100","short":"100000","active_elsewhere":false}"#
  nonisolated private static let other =
    #"{"location":"other/ms","id":"2026-11-02-090000+1100-docs","stamp":"2026-11-02-090000+1100","short":"docs","slug":"docs","last_active":1793570000,"active_elsewhere":false}"#

  nonisolated private static func listed(_ req: String, _ items: [String]) -> String {
    #"{"type":"conversations","req":"\#(req)","items":[\#(items.joined(separator: ","))]}"#
  }

  nonisolated private static func sessions(_ req: String) -> String {
    #"{"type":"sessions","req":"\#(req)","sessions":[]}"#
  }

  /// A harness whose stream opens and stays open, answering `conversations` with `reply`.
  private func online(
    _ fake: FakeHarness, conversations reply: @escaping @Sendable (String) -> String
  ) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      switch type {
      case "conversations": return .init(status: 200, lines: [reply(req)])
      case "start":
        let location = object["location"] as? String ?? ""
        return .init(
          status: 200,
          lines: [
            #"{"type":"started","req":"\#(req)","session":"s7","kind":"agent","location":"\#(location)"}"#
          ])
      default: return .init(status: 200, lines: [Self.sessions(req)])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  private func asked(_ fake: FakeHarness) -> Int {
    fake.seen.filter { FakeHarness.request($0.body).type == "conversations" }.count
  }

  // MARK: The reply

  @Test func theListCarriesEveryField() async {
    let orphan =
      #"{"location":"ms","id":"2026-11-04-100000+1100","stamp":"2026-11-04-100000+1100","short":"file","active_elsewhere":false,"about":{"kind":"file","path":"notes.md","orphaned":true}}"#
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.tabs, Self.plain, orphan]) }
    #expect(await eventually { harness.conversations.items?.count == 3 })
    #expect(
      harness.conversations.items == [
        HarnessConversation(
          location: "ms", id: "2026-11-05-100000+1100-tabs", stamp: "2026-11-05-100000+1100",
          short: "tabs", slug: "tabs", lastActive: Date(timeIntervalSince1970: 1_793_833_200),
          activeElsewhere: false, session: "s1"),
        HarnessConversation(
          location: "ms", id: "2026-11-01-100000+1100", stamp: "2026-11-01-100000+1100",
          short: "100000"),
        HarnessConversation(
          location: "ms", id: "2026-11-04-100000+1100", stamp: "2026-11-04-100000+1100",
          short: "file", about: .init(kind: "file", path: "notes.md", orphaned: true)),
      ])
    harness.suspend()
  }

  /// A copy shares its original's stamp (scopekit 7.16.0's `copy`): its row keys by its own
  /// id, and a stamp finds the original, never the copy.
  @Test func aCopyNeverStandsForItsOriginal() {
    let stamp = "2026-11-05-100000+1100"
    let original = HarnessConversation(
      location: "ms", id: stamp + "-tabs", stamp: stamp, short: "tabs")
    let copy = HarnessConversation(
      location: "ms", id: stamp + "-tabs-2", stamp: stamp, short: "tabs", copy: true)
    #expect(original.rowKey == stamp, "a rename keeps the row")
    #expect(copy.rowKey != original.rowKey)
    #expect([copy, original].first { $0.isAgent(stamp: stamp) } == original)
    #expect(!copy.isAgent(stamp: stamp))
  }

  @Test func theRequestAsksForEveryMicrospaceAndTheResumePayload() async throws {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(await eventually { harness.conversations.items != nil })
    let request = try #require(
      fake.seen.map { FakeHarness.request($0.body) }.first { $0.type == "conversations" })
    #expect(request.object["location"] == nil, "every microspace's")
    #expect(
      HarnessConnection.resumePayload("2026-11-05-100000+1100-tabs")
        == #"{"conversation":"2026-11-05-100000+1100-tabs"}"#)
    harness.suspend()
  }

  // MARK: The connection

  @Test func theInactiveOnesAreThoseNoSessionRuns() async {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.tabs, Self.held, Self.plain, Self.other]) }
    #expect(await eventually { harness.conversations.items != nil })
    #expect(
      harness.inactiveConversations.map(\.short) == ["held", "100000", "docs"],
      "tabs has a session; the rest in the harness's order")
    // A session the list hasn't caught up with yet: its summary names the conversation.
    harness.handle(
      .message(
        .sessionStarted(
          session: "s4", kind: HarnessKinds.agent, location: "other/ms",
          summary: HarnessSessionSummary(conversation: "2026-11-02-090000+1100"))))
    #expect(harness.inactiveConversations.map(\.short) == ["held", "100000"])
    harness.suspend()
  }

  @Test func theListIsAskedForWhenTheStreamOpens() async {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(await eventually { harness.conversations.items?.count == 1 })
    #expect(asked(fake) == 1)
    harness.suspend()
  }

  @Test func anErrorKeepsTheLastList() async {
    let fake = FakeHarness()
    let harness = await online(fake) {
      #"{"type":"error","req":"\#($0)","message":"busy"}"#
    }
    #expect(await eventually { asked(fake) == 1 })
    try? await Task.sleep(for: .milliseconds(100))
    #expect(harness.conversations.items == nil)
    #expect(harness.inactiveConversations.isEmpty)
    harness.suspend()
  }

  @Test func aSessionEndingOrChangingConversationAsksAgain() async {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(await eventually { harness.conversations.items != nil })
    let before = asked(fake)

    harness.handle(.message(.sessionEnded(session: "s1", reason: .exited, code: 0)))
    #expect(await eventually { asked(fake) == before + 1 }, "session-ended")

    // The registry keeps a summary only for a session it holds, so s2 starts first.
    harness.handle(
      .message(.sessionStarted(session: "s2", kind: "agent", location: "ms", summary: nil)))

    harness.handle(
      .message(
        .sessionUpdated(session: "s2", summary: HarnessSessionSummary(conversation: "A"))))
    #expect(await eventually { asked(fake) == before + 2 }, "a conversation named")
    harness.handle(
      .message(
        .sessionUpdated(
          session: "s2", summary: HarnessSessionSummary(state: "working", conversation: "A"))))
    try? await Task.sleep(for: .milliseconds(100))
    #expect(asked(fake) == before + 2, "the same conversation: no change")
    harness.handle(
      .message(
        .sessionUpdated(session: "s2", summary: HarnessSessionSummary(conversation: "B"))))
    #expect(await eventually { asked(fake) == before + 3 }, "another conversation")
    harness.suspend()
  }

  /// An off row's state follows its mail (Held, or Held with mail; isos-2, agent
  /// states design), so mail waiting or cleared asks again.
  @Test func mailWaitingOrClearedAsksAgain() async {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(await eventually { harness.conversations.items != nil })
    let before = asked(fake)
    harness.handle(
      .message(.mailWaiting(microspace: "ms", conversation: "C1", count: 1, reason: .heldElsewhere)))
    #expect(await eventually { asked(fake) == before + 1 }, "mail-waiting")
    harness.handle(.message(.mailCleared(microspace: "ms", conversation: "C1")))
    #expect(await eventually { asked(fake) == before + 2 }, "mail-cleared")
    harness.suspend()
  }

  @Test func resumingStartsAnAgentOnTheConversation() async throws {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.other]) }
    #expect(await eventually { harness.conversations.items != nil })
    let conversation = try #require(harness.inactiveConversations.first)
    #expect(await harness.resume(conversation) == .success("s7"))
    let start = try #require(
      fake.seen.map { FakeHarness.request($0.body) }.first { $0.type == "start" })
    #expect(start.object["kind"] as? String == "agent")
    #expect(start.object["location"] as? String == "other/ms")
    #expect(
      (start.object["payload"] as? [String: Any])?["conversation"] as? String
        == "2026-11-02-090000+1100-docs")
    #expect(harness.watches["s7"] != nil, "the phone watches it from its first line")
    harness.suspend()
  }

  // MARK: Carry On for an inactive agent (item 110258)

  @Test func carryOnIsRefusedWhileTheMacIsNotConnected() async throws {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    #expect(harness.status != .online)
    #expect(
      await harness.setStopAfterTurn(false, location: "ms", stamp: "2026-11-01-100000+1100")
        == EmergencyStatus.notSent)
    #expect(fake.seen.isEmpty, "nothing goes to the Mac")
  }

  @Test func carryOnWithNoAddressIsRefused() async throws {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(
      await harness.setStopAfterTurn(false, location: "ms", stamp: nil) == EmergencyStatus.noAddress,
      "no stamp to name the agent by")
    #expect(
      await harness.setStopAfterTurn(false, location: "ms", stamp: "2026-11-01-100000+1100")
        == EmergencyStatus.noAddress,
      "no mover, so no mail code for the microspace")
    harness.suspend()
  }

  @Test func aRefusedCarryOnLeavesTheListAlone() async throws {
    let fake = FakeHarness()
    let harness = await online(fake) { Self.listed($0, [Self.plain]) }
    #expect(await eventually { harness.conversations.items != nil })
    let conversation = try #require(harness.inactiveConversations.first)
    let before = asked(fake)
    #expect(await harness.carryOn(conversation) == EmergencyStatus.noAddress)
    try await Task.sleep(for: .milliseconds(300))
    #expect(asked(fake) == before, "a refusal asks for no list")
    let sent = fake.seen.map { FakeHarness.request($0.body).type }
    #expect(!sent.contains("carry-on"), "nothing is sent")
    harness.suspend()
  }

  // MARK: The list's filter, per window

  @Test func theFilterIsAllFilesByDefaultAndRememberedPerWindow() {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let tokens = MemoryTokens()
    let session = FakeHarness().session
    func launch() -> AppState {
      AppState(
        defaults: defaults, tokens: tokens,
        harnessSession: session, probe: { _ in .harness }, demo: nil)
    }
    let state = launch()
    let first = state.pairHarness(PairingLink(string: "http://a.test:8123/?t=x")!)
    let second = state.pairHarness(PairingLink(string: "http://b.test:8123/?t=y")!)
    #expect(state.filter(window: first.id) == .allFiles, "All Files by default")
    #expect(!state.showsHidden(window: first.id), "no hidden files by default")
    state.setFilter(.active, window: first.id)
    state.setShowsHidden(true, window: first.id)
    #expect(state.filter(window: first.id) == .active)
    #expect(state.filter(window: second.id) == .allFiles, "each window its own")
    #expect(!state.showsHidden(window: second.id), "each window its own toggle")
    for harness in state.harnesses { harness.suspend() }

    let again = launch()
    #expect(again.filter(window: first.id) == .active, "remembered across launches")
    #expect(again.showsHidden(window: first.id), "Show Hidden Files too")
    again.forget(again.harness(first.id)!)
    let saved = defaults.dictionary(forKey: AppState.filtersKey) ?? [:]
    let hidden = defaults.stringArray(forKey: AppState.hiddenShownKey) ?? []
    #expect(
      saved[AppState.viewKey(window: first.id)] == nil
        && !hidden.contains(AppState.viewKey(window: first.id)),
      "forgetting the window forgets its choices")
    for harness in again.harnesses { harness.suspend() }
  }

  /// Selected left the phone's filter (070313): a window saved at Selected reads as Active,
  /// after a relaunch too.
  @Test func aWindowSavedAtSelectedShowsActive() {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let tokens = MemoryTokens()
    let session = FakeHarness().session
    func launch() -> AppState {
      AppState(
        defaults: defaults, tokens: tokens,
        harnessSession: session, probe: { _ in .harness }, demo: nil)
    }
    let state = launch()
    let window = state.pairHarness(PairingLink(string: "http://a.test:8123/?t=x")!)
    state.setFilter(.selected, window: window.id)
    #expect(state.filter(window: window.id) == .active)
    for harness in state.harnesses { harness.suspend() }

    let again = launch()
    #expect(again.filter(window: window.id) == .active, "after a relaunch too")
    for harness in again.harnesses { harness.suspend() }
  }

  /// Each old level maps as the harmonise design lists (isos-4): Inactive to All Agents,
  /// Hidden to All Files with Show Hidden Files on.
  @Test func eachOldLevelMapsToTheMacsFilters() {
    let expected: [(SidebarViewMode, AgentFilter, Bool)] = [
      (.selected, .selected, false), (.sessions, .active, false), (.agents, .all, false),
      (.microspaces, .allFiles, false), (.conversations, .allFiles, true),
    ]
    for (level, filter, showsHidden) in expected {
      let moved = AppState.migrated(level)
      #expect(moved.filter == filter && moved.showsHidden == showsHidden, "\(level.title)")
    }
  }

  /// The first launch with the filters moves each paired window's old level over once (one
  /// with none saved was on Hidden, the old default), then drops the old levels.
  @Test func theOldLevelsMoveOverOnce() {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (inactive, files, active, unsaved) = (UUID(), UUID(), UUID(), UUID())
    func key(_ window: UUID) -> String { AppState.viewKey(window: window) }
    defaults.set(
      [key(inactive): "agents", key(files): "microspaces", key(active): "sessions"],
      forKey: AppState.oldViewModesKey)
    let windows = [inactive, files, active, unsaved]
    let (filters, hidden) = AppState.loadFilters(defaults, windows: windows)
    #expect(filters[key(inactive)] == .all)
    #expect(filters[key(files)] == nil, "All Files, the default, isn't saved")
    #expect(filters[key(active)] == .active)
    #expect(filters[key(unsaved)] == nil)
    #expect(hidden == [key(unsaved)], "only the window on Hidden shows hidden files")
    #expect(defaults.object(forKey: AppState.oldViewModesKey) == nil, "the old levels are dropped")

    defaults.set([key(files): "conversations"], forKey: AppState.oldViewModesKey)
    let (again, hiddenAgain) = AppState.loadFilters(defaults, windows: windows)
    #expect(again == filters && hiddenAgain == hidden, "moved once: the saved filters win")
  }

  // MARK: The window's list in each view

  private static let running = HarnessSessionInfo(
    session: "s1", kind: HarnessKinds.agent, location: "busy", watchers: 0)
  private static let heldHere = HarnessConversation(
    location: "busy", id: "x-held", stamp: "x", short: "held", activeElsewhere: true)
  private static let idle = HarnessConversation(location: "quiet", id: "y", stamp: "y", short: "idle")
  private static let mailed = HarnessMailKey(microspace: "post", conversation: nil)

  private func listing(_ view: AgentFilter, folders: [HarnessMicrospace] = [], anonymous: Bool = false)
    -> HarnessScreen.Listing
  {
    HarnessScreen.listing(
      sessions: [Self.running], mail: [Self.mailed: HarnessMailWaiting(count: 1, reason: .stopped)],
      inactive: [Self.heldHere, Self.idle], folders: folders, anonymous: anonymous, view: view)
  }

  @Test func allListsEveryConversation() {
    let all = listing(.allFiles)
    #expect(all.groups.map(\.location) == ["busy", "post", "quiet"])
    #expect(all.groups.flatMap(\.inactive).map(\.short) == ["held", "idle"])
    #expect(all.hidden == 0)
  }

  /// All Agents lists every inactive conversation, as All Files does; only Active leaves
  /// them out.
  @Test func allAgentsListsEveryInactiveConversation() {
    let microspaces = listing(.all)
    #expect(microspaces.groups.map(\.location) == ["busy", "post", "quiet"])
    #expect(microspaces.groups.flatMap(\.inactive).map(\.short) == ["held", "idle"])
    #expect(microspaces.hidden == 0)
  }

  @Test func sessionsDropsTheMicrospacesWithNothingListed() {
    let active = listing(.active)
    #expect(active.groups.map(\.location) == ["busy", "post"], "sessions and mail are always listed")
    #expect(active.groups.first?.sessions.map(\.session) == ["s1"])
    #expect(active.hidden == 1)
  }

  @Test func sessionsHidesAPausedSessionUnlessItHasMailOrAsks() {
    func agent(_ id: String, _ state: String, mail: Int? = nil) -> HarnessSessionInfo {
      HarnessSessionInfo(
        session: id, kind: HarnessKinds.agent, location: "busy", watchers: 0,
        summary: HarnessSessionSummary(state: state, mail: mail))
    }
    let paused = HarnessSessionInfo(
      session: "s9", kind: HarnessKinds.terminal, location: "shell", watchers: 0)
    let sessions = [
      agent("s1", "paused"), agent("s2", "paused", mail: 1), agent("s3", "idle"),
      agent("s4", "waiting"), paused,
    ]
    func listed(_ view: AgentFilter, _ sessions: [HarnessSessionInfo]) -> [String] {
      HarnessScreen.listing(
        sessions: sessions, mail: [:], inactive: [], folders: [], anonymous: false, view: view
      ).groups.flatMap(\.sessions).map(\.session)
    }
    #expect(listed(.active, sessions) == ["s2", "s3", "s4"], "a terminal has no row")
    // The Mac's filters (harmonise isos-5): All Agents and All Files list an asleep agent too.
    #expect(listed(.all, sessions) == ["s1", "s2", "s3", "s4"])
    #expect(listed(.allFiles, sessions) == ["s1", "s2", "s3", "s4"])
    #expect(
      HarnessScreen.listing(
        sessions: [agent("s1", "paused")], mail: [:], inactive: [], folders: [],
        anonymous: false, view: .active
      ).groups.isEmpty, "its microspace goes with it")
  }

  @Test func activeDropsAnIdleMicrospaceAndAnEmptyPlainFolderButTheOtherTabsKeepTheMicrospace() {
    let plain = HarnessMicrospace(location: "/Users/me/empty", name: "empty", plain: true)
    let microspace = HarnessMicrospace(location: "/Users/me/ms", name: "ms")
    func listed(_ folder: HarnessMicrospace, _ view: AgentFilter) -> [String] {
      HarnessScreen.listing(
        sessions: [], mail: [:], inactive: [], folders: [folder], anonymous: true, view: view
      ).groups.map(\.location)
    }
    #expect(listed(plain, .allFiles) == ["/Users/me/empty"], "it holds its files")
    #expect(listed(plain, .active).isEmpty)
    #expect(listed(plain, .all).isEmpty)
    #expect(listed(microspace, .active).isEmpty, "Active drops an idle microspace (scok 6.2.0)")
    #expect(listed(microspace, .selected).isEmpty, "Selected lists only what holds the selected agent")
    #expect(listed(microspace, .attention).isEmpty, "Attention lists only agents that need you")
    for view in AgentFilter.allCases where ![.active, .selected, .attention].contains(view) {
      #expect(listed(microspace, view) == ["/Users/me/ms"], "a microspace is in every other tab: \(view)")
    }
  }

  // MARK: The Selected tab (backlog 042437)

  /// Selected lists the selected agent alone, under its microspace: no other agent, file,
  /// mail, inactive conversation or hidden count.
  @Test func selectedListsTheSelectedAgentAlone() {
    let other = HarnessSessionInfo(session: "s2", kind: HarnessKinds.agent, location: "quiet", watchers: 0)
    let sibling = HarnessSessionInfo(session: "s3", kind: HarnessKinds.agent, location: "busy", watchers: 0)
    let viewer = HarnessSessionInfo(
      session: "v1", kind: HarnessKinds.viewer, location: "busy/docs", watchers: 0,
      summary: HarnessSessionSummary(state: "ok", path: "docs/a.md", microspace: "busy"))
    let listing = HarnessScreen.listing(
      sessions: [Self.running, other, sibling, viewer],
      mail: [Self.mailed: HarnessMailWaiting(count: 1, reason: .stopped)],
      inactive: [Self.heldHere, Self.idle],
      folders: [HarnessMicrospace(location: "busy", name: "busy")], anonymous: false,
      view: .selected, selected: "s1")
    #expect(listing.groups.map(\.location) == ["busy"])
    #expect(listing.groups.flatMap(\.sessions).map(\.session) == ["s1"])
    #expect(listing.groups.allSatisfy { $0.viewers.isEmpty && $0.mail.isEmpty && $0.inactive.isEmpty })
    #expect(listing.hidden == 0, "no Show Inactive line under Selected")
  }

  @Test func selectedWithNothingSelectedListsNothing() {
    #expect(listing(.selected).groups.isEmpty)
    #expect(listing(.selected).hidden == 0)
  }

  /// Active keeps the selected agent asleep, as the Mac's (scopekit's `isKept`); the others
  /// still drop.
  @Test func activeKeepsTheSelectedAgentAsleep() {
    func asleep(_ id: String) -> HarnessSessionInfo {
      HarnessSessionInfo(
        session: id, kind: HarnessKinds.agent, location: "busy", watchers: 0,
        summary: HarnessSessionSummary(state: "paused"))
    }
    let listing = HarnessScreen.listing(
      sessions: [asleep("s1"), asleep("s2")], mail: [:], inactive: [], folders: [],
      anonymous: false, view: .active, selected: "s2")
    #expect(listing.groups.flatMap(\.sessions).map(\.session) == ["s2"])
  }

  // MARK: All Agents

  private static let agentsFolders = [
    HarnessMicrospace(location: "scopes/a", name: "a"),
    HarnessMicrospace(location: "scopes/idle", name: "idle"),
  ]

  /// A viewer or editor on `scopes/a`'s docs.
  private func fileSession(_ session: String, kind: String = HarnessKinds.viewer)
    -> HarnessSessionInfo
  {
    HarnessSessionInfo(
      session: session, kind: kind, location: "scopes/a/docs", watchers: 0,
      summary: HarnessSessionSummary(state: "ok", path: "docs/\(session).md", microspace: "scopes/a"))
  }

  private func agentsListing(_ sessions: [HarnessSessionInfo], view: AgentFilter = .all)
    -> HarnessScreen.Listing
  {
    HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: [Self.idle], folders: Self.agentsFolders,
      anonymous: false, view: view)
  }

  /// A file's view is no agent: All Agents lists none (an attached agent has its own row; item
  /// 084222), and nor does Active (item 155950: it listed every open file).
  @Test(arguments: [AgentFilter.all, .active])
  func agentsListsNoFilesView(view: AgentFilter) {
    let sessions = [
      fileSession("v1"), fileSession("v2"),
      fileSession("e1", kind: HarnessKinds.editor), fileSession("e2", kind: HarnessKinds.editor),
    ]
    let agents = agentsListing(sessions, view: view).groups.first { $0.location == "scopes/a" }
    #expect(agents?.viewers.isEmpty ?? true, "a viewer has no row")
    #expect(agents?.files.isEmpty ?? true, "nor does an editor")
    let all = agentsListing(sessions, view: .allFiles).groups.first { $0.location == "scopes/a" }
    #expect(all?.viewers.map(\.id) == ["v1", "v2"], "All Files keeps them")
    #expect(all?.files.map(\.id) == ["e1", "e2"])
  }

  /// Below All Files a selected file's view is still listed (`AgentFilter.listsFile`).
  @Test func aSelectedFilesViewIsListedInEveryFilter() {
    for view in AgentFilter.allCases {
      let listing = HarnessScreen.listing(
        sessions: [fileSession("v1"), fileSession("v2")], mail: [:], inactive: [],
        folders: Self.agentsFolders, anonymous: false, view: view, selected: "v1")
      let views = listing.groups.flatMap(\.viewers).map(\.id)
      #expect(views == (view == .allFiles ? ["v1", "v2"] : ["v1"]), "\(view.title)")
    }
  }

  @Test func allAgentsListsEverySavedConversationAndAsleepAgentButNoShell() {
    let paused = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "scopes/a", watchers: 0,
      summary: HarnessSessionSummary(state: "paused"))
    let shell = HarnessSessionInfo(
      session: "s2", kind: HarnessKinds.terminal, location: "scopes/a", watchers: 0)
    let agents = agentsListing([paused, shell])
    #expect(
      agents.groups.flatMap(\.sessions).map(\.session) == ["s1"], "the asleep agent, no shell")
    #expect(agents.groups.flatMap(\.inactive).map(\.short) == ["idle"], "saved conversations")
    #expect(
      agentsListing([paused, shell], view: .active).groups.flatMap(\.sessions).isEmpty,
      "Active hides the paused one")
  }

  @Test func agentsListsEveryMicrospaceAndWhatHoldsOne() {
    let tools = [HarnessMicrospace(location: "tools/deep/x", name: "x")]
    let stray = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "elsewhere", watchers: 0)
    let listed = HarnessScreen.listing(
      sessions: [stray], mail: [:], inactive: [], folders: tools, anonymous: false, view: .all)
    #expect(listed.groups.map(\.location) == ["elsewhere", "tools/deep/x"])
    #expect(HarnessScreen.holds("tools", "tools/deep/x"))
    #expect(HarnessScreen.holds(".", "tools/deep/x"))
    #expect(!HarnessScreen.holds("tools", "tools"))
    #expect(!HarnessScreen.holds("tools", "toolsmith/x"), "a path prefix is not a folder")
    #expect(HarnessScreen.holds("/Users/me", "/Users/me/ms"))
    #expect(!HarnessScreen.holds(".", "/Users/me/ms"))
  }

  @Test func onlyAllFilesShowsTheFileTree() {
    #expect(AgentFilter.allCases.filter(\.showsFileTree) == [.allFiles])
  }

  @Test func theRowsWords() {
    let held = HarnessConversation(
      location: "ms", id: "x-held", stamp: "x", short: "held", activeElsewhere: true)
    let idle = HarnessConversation(location: "ms", id: "y", stamp: "y", short: "idle")
    #expect(HarnessRowText.inactiveDetail(held) == "Active in another app")
    #expect(HarnessRowText.inactiveDetail(idle) == "Inactive")
    #expect(HarnessRowText.activeElsewhere(held).hasPrefix("held is active in another app"))
    #expect(HarnessRowText.inactiveHidden(1) == "1 inactive agent hidden")
    #expect(HarnessRowText.inactiveHidden(3) == "3 inactive agents hidden")
  }
}
