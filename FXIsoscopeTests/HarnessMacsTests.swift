import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The root screen and the switcher on the harness path: the Mac a `hello` names
/// (fx-macroharness 0.10.0's `host`), kept with the pairing; shared windows grouped by Mac;
/// a window's status (the most urgent of its sessions) and its second line; the switcher's
/// title.
@MainActor
struct HarnessMacsTests {
  private static let air = HarnessHost(id: "0f0b15e1328d58df", name: "home-mac")

  private static func hello(host: String? = nil) -> String {
    let host = host.map { #","host":\#($0)"# } ?? ""
    return #"{"type":"hello","protocol":1,"version":"0.10.0","kinds":["agent"],"root":"/Users/me/fx-agents","client":1\#(host)}"#
  }

  private func window(
    _ url: String, host: HarnessHost? = nil, fake: FakeHarness = FakeHarness()
  ) -> HarnessConnection {
    let pairing = Pairing(
      id: UUID(), baseURL: URL(string: url)!, addedAt: .now, host: host)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  /// A window to `fake`, online, with no sessions until the test starts some.
  private func online(_ fake: FakeHarness) -> HarnessConnection {
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let harness = window(fake.baseURL.absoluteString, fake: fake)
    harness.handle(.stream(.opened(client: 3, resumed: false)))
    return harness
  }

  private func started(_ harness: HarnessConnection, _ session: String, state: String?) {
    let summary = state.map { HarnessSessionSummary(state: $0) }
    harness.handle(
      .message(.sessionStarted(session: session, kind: HarnessKinds.agent, location: "ms", summary: summary)))
  }

  // MARK: The host

  @Test func theMacIsKeptWithThePairingAndSavedOnce() {
    let harness = window("http://mac.local:8123/")
    var saved: [Pairing] = []
    harness.hostChanged = { saved.append($0) }
    harness.handle(.host(Self.air))
    #expect(harness.pairing.host == Self.air)
    #expect(saved.map(\.host) == [Self.air])
    harness.handle(.host(Self.air))
    #expect(saved.count == 1, "the same Mac again saves nothing")
  }

  @Test func theMacSurvivesARelaunch() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200,
        lines: [
          FakeHarness.clientLine(1, resumed: false),
          Self.hello(host: #"{"id":"0f0b15e1328d58df","name":"home-mac"}"#),
        ],
        stayOpen: true)
    ]
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let tokens = MemoryTokens()
    func launch() -> AppState {
      AppState(
        defaults: defaults, tokens: tokens, 
        harnessSession: fake.session, probe: { _ in .harness }, demo: nil)
    }
    let state = launch()
    let harness = state.pairHarness(PairingLink(string: fake.baseURL.absoluteString + "?t=tok")!)
    #expect(await eventually { harness.pairing.host == Self.air })
    harness.suspend()
    let again = launch()
    #expect(again.harnesses.first?.pairing.host == Self.air)
    #expect(again.harnessMacs.map(\.name) == ["home-mac"])
  }

  @Test func aPairingSavedBeforeHostsStillLoads() throws {
    let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","baseURL":"http://mac.local:8123/","addedAt":0,"kind":"harness"}"#
    let pairing = try JSONDecoder().decode(Pairing.self, from: Data(old.utf8))
    #expect(pairing.host == nil)
    #expect(pairing.kind == .harness)
  }

  // MARK: Grouping

  @Test func windowsGroupByTheMacTheHarnessNames() {
    let lan = window("http://home-mac.local:8123/", host: Self.air)
    let tailscale = window("http://100.64.0.7:8124/", host: Self.air)
    let mini = window("http://home-mini.local:8123/", host: HarnessHost(id: "aa11", name: "home-mini"))
    let groups = HarnessMacGroup.groups([lan, mini, tailscale])
    #expect(groups.map(\.name) == ["home-mac", "home-mini"], "Macs by name")
    #expect(Set(groups[0].windows.map(\.id)) == [lan.id, tailscale.id], "the LAN and Tailscale links are one Mac")
  }

  @Test func aWindowNotYetReachedGroupsByItsLinksHost() {
    let first = window("http://home-mini.local:8123/")
    let second = window("http://HOME-Mini.local:8124/")
    let other = window("http://studio.local:8123/")
    let groups = HarnessMacGroup.groups([first, other, second])
    #expect(groups.map(\.name) == ["home-mini", "studio"])
    #expect(groups[0].windows.count == 2, "one Mac, whatever the port or the case")
    #expect(first.macID != window("http://x.test/", host: HarnessHost(id: "home-mini.local", name: "m")).macID,
      "a host id can't collide with a link's host")
  }

  // MARK: A window's row

  @Test func aWindowsSecondLineCountsItsAgents() async {
    let fake = FakeHarness()
    let harness = online(fake)
    #expect(harness.windowSummary == "0 active agents")
    started(harness, "s1", state: "working")
    started(harness, "s2", state: "idle")
    started(harness, "s3", state: "approval")
    #expect(harness.windowSummary == "3 active agents")
    #expect(harness.attentionCount == 1)
    harness.suspend()
    #expect(harness.windowSummary == harness.status.explanation)
  }

  /// Roll-up looks isos-1 (014302): the card shows the macrospace's roll-up, as its heading
  /// does. An agent limited by its five-hour window isn't Waiting on you; the old window
  /// status read it as Paused for credit, red.
  @Test func aFiveHourWindowDoesntTurnTheCardRed() async {
    // A real stream and list (as PushTests' `online`): the card is Unknown until listed.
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
        status: 200,
        lines: [
          #"{"type":"sessions","req":"\#(req)","sessions":[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"limited","conversation":"C1","limit":{"kind":"window"}}}]}"#
        ])
    }
    let state = AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      harnessSession: fake.session, probe: { _ in .harness }, demo: nil)
    let harness = state.pairHarness(PairingLink(string: fake.baseURL.absoluteString + "?t=tok")!)
    #expect(await eventually { harness.status.isOnline && harness.listedSinceOpen })
    #expect(harness.sessions.map(\.session) == ["s1"])
    let card = HarnessWindowIcon.state(of: harness)
    #expect(card != nil)
    #expect(card?.waitingOnYou == false, "a five-hour window waits on the clock, not on the user")
    #expect(card == HarnessScreen.macrospaceState(of: harness), "the card is the heading's roll-up")
    harness.suspend()
    #expect(HarnessWindowIcon.state(of: harness) == nil, "offline keeps wifi.slash")
  }

  // MARK: The current window

  @Test func theCurrentWindowIsTheOneChosenAndSurvivesARelaunch() {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let tokens = MemoryTokens()
    let session = FakeHarness().session
    func launch() -> AppState {
      AppState(
        defaults: defaults, tokens: tokens, 
        harnessSession: session, probe: { _ in .harness }, demo: nil)
    }
    let state = launch()
    #expect(state.currentWindow == nil, "none yet: the root offers to add one")
    let first = state.pairHarness(PairingLink(string: "http://a.test:8123/?t=x")!)
    let second = state.pairHarness(PairingLink(string: "http://b.test:8123/?t=y")!)
    #expect(state.currentWindow === second, "a window just added becomes the current one")
    state.chosenWindow = first.id  // picked in the switcher
    #expect(state.currentWindow === first)
    for harness in state.harnesses { harness.suspend() }

    let again = launch()
    #expect(again.currentWindow?.id == first.id, "remembered across launches")
    again.forget(again.currentWindow!)
    #expect(again.chosenWindow == nil)
    #expect(again.currentWindow?.id == second.id, "forgotten: the switcher's first instead")
    for harness in again.harnesses { harness.suspend() }
  }

  @Test func withoutAChoiceTheRootShowsTheSwitchersFirstWindow() {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let state = AppState(
      defaults: defaults, tokens: MemoryTokens(), 
      harnessSession: FakeHarness().session, probe: { _ in .harness }, demo: nil)
    let zed = state.pairHarness(PairingLink(string: "http://zed.test:8123/?t=x")!)
    let alpha = state.pairHarness(PairingLink(string: "http://alpha.test:8123/?t=y")!)
    state.chosenWindow = UUID()  // a window since forgotten elsewhere
    #expect(state.currentWindow === alpha, "Macs by name: alpha's window comes first")
    zed.suspend()
    alpha.suspend()
  }

  @Test func theSwitchersTitleCountsWindows() {
    #expect(WindowSwitcher.title(count: 1) == "1 Shared Window")
    #expect(WindowSwitcher.title(count: 3) == "3 Shared Windows")
  }
}
