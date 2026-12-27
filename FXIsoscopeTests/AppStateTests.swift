import Foundation
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The app's state: pairing (the probe decides), forgetting, persistence, and each
/// window's list view. No Keychain, no network, no real defaults: tokens live in memory,
/// defaults in a throwaway suite, and every harness is a `FakeHarness`.
@MainActor
struct AppStateTests {
  let defaults: UserDefaults
  let tokens = MemoryTokens()
  private let link = PairingLink(string: "http://mac.local:8123/?t=secret")!

  init() {
    defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
  }

  private func makeState(
    probe: HTTPHarnessTransport.ProbeResult = .harness, probed: Locked<Int>? = nil
  ) -> AppState {
    AppState(
      defaults: defaults, tokens: tokens, harnessSession: FakeHarness().session,
      probe: { _ in
        probed?.withLock { $0 += 1 }
        return probe
      }, demo: nil)
  }

  // MARK: Pairing

  @Test func aHarnessIsPairedAndSurvivesARelaunch() async throws {
    let probed = Locked(0)
    let state = makeState(probed: probed)
    guard case .harness(let harness) = await state.pair(link) else {
      Issue.record("expected a harness pairing")
      return
    }
    harness.suspend()
    #expect(probed.current == 1)
    #expect(state.harnesses.map(\.id) == [harness.id])
    #expect(tokens.saved[harness.id] == "secret")
    let stored = try #require(defaults.data(forKey: "pairings"))
    #expect(!String(decoding: stored, as: UTF8.self).contains("secret"), "no token in defaults")
    let again = makeState()
    #expect(again.harnesses.map(\.pairing) == [harness.pairing])
  }

  @Test func aRefusedTokenPairsNothing() async {
    let state = makeState(probe: .unauthorized)
    guard case .refused(let words) = await state.pair(link) else {
      Issue.record("expected a refusal")
      return
    }
    #expect(words.contains("refused"))
    #expect(state.harnesses.isEmpty)
  }

  @Test func anythingButAHarnessPairsNothing() async {
    let state = makeState(probe: .notHarness)
    guard case .refused(let words) = await state.pair(link) else {
      Issue.record("expected a refusal")
      return
    }
    #expect(words.contains("No shared window"))
    #expect(state.harnesses.isEmpty)
    #expect(tokens.saved.isEmpty)
  }

  @Test func rePairingTheSameAddressReplacesItsToken() throws {
    let state = makeState()
    let first = state.pairHarness(link)
    let again = state.pairHarness(try #require(PairingLink(string: "http://mac.local:8123/?t=rotated")))
    first.suspend()
    again.suspend()
    #expect(again.id == first.id)
    #expect(state.harnesses.count == 1)
    #expect(tokens.saved[first.id] == "rotated")
  }

  @Test func aDifferentAddressIsASecondWindow() throws {
    let state = makeState()
    state.pairHarness(link)
    state.pairHarness(try #require(PairingLink(string: "http://mac.local:8124/?t=x")))
    for harness in state.harnesses { harness.suspend() }
    #expect(state.harnesses.count == 2)
  }

  @Test func aPairingWhoseTokenIsGoneIsDropped() {
    let harness = makeState().pairHarness(link)
    harness.suspend()
    tokens.delete(for: harness.id)
    #expect(makeState().harnesses.isEmpty)
  }

  @Test func forgettingAWindowDropsItsTokenChoiceAndView() {
    let state = makeState()
    let harness = state.pairHarness(link)
    state.setFilter(.all, window: harness.id)  // Active never folds
    state.setShowsHidden(true, window: harness.id)
    state.setFolded(true, "scopes/a", window: harness.id)
    #expect(state.folded.count == 1)
    state.forget(harness)
    #expect(state.folded.isEmpty, "its folded microspaces go too")
    #expect(state.harnesses.isEmpty)
    #expect(tokens.saved[harness.id] == nil)
    #expect(state.chosenWindow == nil)
    #expect(state.filters.isEmpty && state.hiddenShown.isEmpty)
    let relaunched = makeState()
    #expect(relaunched.harnesses.isEmpty, "gone after a relaunch too")
    #expect(relaunched.filters.isEmpty && relaunched.hiddenShown.isEmpty)
  }

  /// Show Idle Agents (154511): off by default, per window, saved, and gone with the window.
  @Test func showIdleAgentsIsOffByDefaultAndSaved() {
    let state = makeState()
    let harness = state.pairHarness(link)
    #expect(!state.showsIdle(window: harness.id))
    state.setShowsIdle(true, window: harness.id)
    #expect(state.showsIdle(window: harness.id))
    let relaunched = makeState()
    #expect(relaunched.showsIdle(window: harness.id), "kept across a launch")
    relaunched.setShowsIdle(false, window: harness.id)
    #expect(!makeState().showsIdle(window: harness.id))
    state.setShowsIdle(true, window: harness.id)
    state.forget(harness)
    #expect(state.idleShown.isEmpty)
    #expect(makeState().idleShown.isEmpty)
    for window in relaunched.harnesses + state.harnesses { window.suspend() }
  }

  @Test func corruptSavedPairingsLoadAsNone() {
    defaults.set(Data("not json".utf8), forKey: "pairings")
    #expect(makeState().harnesses.isEmpty)
  }

  @Test func pairingsFromThePublishPathAreDropped() throws {
    let id = UUID()
    let harnessID = UUID()
    let saved = #"""
      [{"id":"\#(id.uuidString)","baseURL":"http:\/\/mac.local:8787\/","addedAt":0},
       {"id":"\#(UUID().uuidString)","baseURL":"http:\/\/mac.local:8787\/","addedAt":0,"kind":"publish"},
       {"id":"\#(harnessID.uuidString)","baseURL":"http:\/\/mac.local:8123\/","addedAt":0,"kind":"harness"}]
      """#
    defaults.set(Data(saved.utf8), forKey: "pairings")
    tokens.save("a", for: id)
    tokens.save("b", for: harnessID)
    let state = makeState()
    for harness in state.harnesses { harness.suspend() }
    #expect(state.harnesses.map(\.id) == [harnessID], "only the harness's pairing is kept")
  }

  @Test func theDemoNeverSaves() {
    let demo = AppState(defaults: defaults, tokens: tokens, demo: .standard)
    #expect(!demo.harnesses.isEmpty)
    let window = demo.harnesses[0]
    demo.setFilter(.all, window: window.id)  // Active never folds
    #expect(demo.filter(window: window.id) == .all)
    demo.setShowsHidden(true, window: window.id)
    #expect(demo.showsHidden(window: window.id))
    demo.setFolded(true, "scopes/a", window: window.id)
    #expect(demo.isFolded("scopes/a", window: window.id))
    demo.setShowsServices(false)
    #expect(!demo.showsServices)
    demo.forget(window)
    for harness in demo.harnesses { harness.suspend() }
    #expect(tokens.saved.isEmpty)
    #expect(defaults.data(forKey: "pairings") == nil)
    #expect(defaults.object(forKey: AppState.filtersKey) == nil)
    #expect(defaults.object(forKey: AppState.hiddenShownKey) == nil)
    #expect(defaults.object(forKey: AppState.foldedKey) == nil)
    #expect(defaults.object(forKey: AppState.showsServicesKey) == nil)
  }

  /// Show Services (the sidebar rows design): on by default, the phone's one setting for
  /// every window, kept across a relaunch.
  @Test func showServicesIsOnUntilTurnedOffAndKeptAcrossARelaunch() {
    let state = makeState()
    #expect(state.showsServices, "on by default")
    state.setShowsServices(false)
    #expect(!state.showsServices)
    #expect(!makeState().showsServices, "kept across a relaunch")
    state.setShowsServices(true)
    #expect(makeState().showsServices)
  }

  /// A demo launch shows the services, whatever the device saved.
  @Test func theDemoShowsServicesWhateverIsSaved() {
    defaults.set(false, forKey: AppState.showsServicesKey)
    let demo = AppState(defaults: defaults, tokens: tokens, demo: .standard)
    #expect(demo.showsServices)
    for harness in demo.harnesses { harness.suspend() }
  }

  @Test func theDemoResetLinkPicksItsScenario() {
    func scenario(_ link: String) -> DemoScenario? { DemoScenario(resetURL: URL(string: link)!) }
    #expect(scenario("fxisoscope-demo://reset?scenario=streaming") == .streaming)
    #expect(scenario("fxisoscope-demo://reset?scenario=nonsense") == .standard)
    #expect(scenario("fxisoscope-demo://reset") == .standard)
    #expect(scenario("https://reset?scenario=streaming") == nil)
    #expect(scenario("fxisoscope-demo://other?scenario=streaming") == nil)
    #expect(DemoScenario(environment: ["FX_DEMO": "unpaired"]) == .unpaired)
    #expect(DemoScenario(environment: ["FX_DEMO": ""]) == nil)
  }

  /// The UI tests' quicker demo (no animations, quicker output) only with the demo on.
  @Test func theUITestModeNeedsTheDemo() {
    #expect(DemoScenario.isUITesting(["FX_DEMO": "1", "FX_UI_TEST": "1"]))
    #expect(!DemoScenario.isUITesting(["FX_UI_TEST": "1"]))
    #expect(!DemoScenario.isUITesting(["FX_DEMO": "1"]))
    #expect(DemoScenario.streamingInterval(uiTesting: true) == 0.5)
    #expect(DemoScenario.streamingInterval(uiTesting: false) == 1.5)
  }

  // MARK: The list's filter (Active agents, All agents, All files)

  @Test func theFilterIsAllFilesUntilPickedAndKeptAcrossARelaunch() {
    let state = makeState()
    let work = UUID()
    let home = UUID()
    #expect(state.filter(window: work) == .allFiles, "everything by default")
    state.setFilter(.active, window: work)
    #expect(state.filter(window: work) == .active)
    #expect(state.filter(window: home) == .allFiles, "per window")
    #expect(makeState().filter(window: work) == .active)
    for filter in AgentFilter.phoneFilters {
      state.setFilter(filter, window: work)
      #expect(makeState().filter(window: work) == filter, "\(filter.title) is remembered")
    }
    #expect(state.filters.isEmpty, "All Files, the default, isn't saved")
    state.setShowsHidden(true, window: work)
    #expect(makeState().showsHidden(window: work), "Show Hidden Files is remembered")
    #expect(!makeState().showsHidden(window: home), "per window")
    state.setShowsHidden(false, window: work)
    #expect(!makeState().showsHidden(window: work))
  }

  @Test func aFoldedMicrospaceIsRememberedPerWindowAcrossARelaunch() {
    let state = makeState()
    let work = UUID()
    let home = UUID()
    #expect(!state.isFolded("scopes/a", window: work), "unfolded by default")
    state.setFolded(true, "scopes/a", window: work)
    #expect(state.isFolded("scopes/a", window: work))
    #expect(!state.isFolded("scopes/b", window: work), "per microspace")
    #expect(!state.isFolded("scopes/a", window: home), "per window")
    #expect(makeState().isFolded("scopes/a", window: work))
    state.setFolded(false, "scopes/a", window: work)
    #expect(!makeState().isFolded("scopes/a", window: work))
  }

  /// Folds saved before the tree (harmonise isos-3) are dropped once: an old fold doesn't
  /// hide a row.
  @Test func anOldFoldDoesntHideARow() {
    let work = UUID()
    defaults.set(
      [AppState.foldKey("scopes", window: work), AppState.foldKey("scopes / a", window: work)],
      forKey: AppState.oldFoldedKey)
    let state = makeState()
    #expect(!state.isFolded("scopes", window: work), "a microspace holding another opens")
    #expect(!state.isFolded("scopes / a", window: work))
    #expect(defaults.object(forKey: AppState.oldFoldedKey) == nil, "dropped, once")
    state.setFolded(true, "scopes", window: work)
    #expect(makeState().isFolded("scopes", window: work), "a new fold is kept")
  }

  @Test func activeShowsEveryMicrospaceOpenWhateverIsSaved() {
    let state = makeState()
    let work = UUID()
    state.setFolded(true, "scopes/a", window: work)
    for view in [AgentFilter.all, .allFiles] {
      state.setFilter(view, window: work)
      #expect(state.isFolded("scopes/a", window: work), "\(view) folds it")
      #expect(AppState.canFold(in: view))
    }
    state.setFilter(.active, window: work)
    #expect(!state.isFolded("scopes/a", window: work), "Active shows its sessions")
    #expect(!state.canFold(window: work))
    #expect(!AppState.canFold(in: .active))
    #expect(!AppState.canFold(in: .attention), "Needs attention is open, like Active")
    #expect(!AppState.canFold(in: .selected), "Selected's one row stays in sight")
    #expect(makeState().filter(window: work) == .active)
    #expect(!makeState().isFolded("scopes/a", window: work), "after a relaunch too")
    state.setFilter(.allFiles, window: work)
    #expect(state.isFolded("scopes/a", window: work), "the saved fold is back outside Active")
  }

  @Test func activeCannotFoldOrUnfoldAndWritesNothing() {
    let state = makeState()
    let work = UUID()
    state.setFilter(.active, window: work)
    state.setFolded(true, "scopes/a", window: work)
    #expect(state.folded.isEmpty, "folding in Active does nothing")
    #expect(!state.isFolded("scopes/a", window: work))
    #expect(defaults.object(forKey: AppState.foldedKey) == nil, "and writes nothing")
    state.setFilter(.all, window: work)
    state.setFolded(true, "scopes/b", window: work)
    let saved = defaults.stringArray(forKey: AppState.foldedKey)
    #expect(saved == [AppState.foldKey("scopes/b", window: work)])
    state.setFilter(.active, window: work)
    state.setFolded(false, "scopes/b", window: work)
    state.setFolded(true, "scopes/c", window: work)
    #expect(defaults.stringArray(forKey: AppState.foldedKey) == saved, "Active leaves it as it was")
    #expect(state.folded == [AppState.foldKey("scopes/b", window: work)])
  }

  @Test func anUnknownSavedFilterIsAllFiles() {
    let window = UUID()
    defaults.set([AppState.viewKey(window: window): "someday"], forKey: AppState.filtersKey)
    #expect(makeState().filter(window: window) == .allFiles)
  }
}
