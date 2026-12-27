import Foundation
import Testing

@testable import FXIsoscope

/// FXNanovisor's status as the phone reads it (protocol version 2's examples; the Rust
/// prototype's version 1, with no `nanovisor.name`, no longer decodes), and what the Mac's menu offers in each state (arch backlog
/// 20261108062739).
struct NanovisorStatusTests {
  private func decode(_ json: String) throws -> NanovisorStatus {
    try JSONDecoder().decode(NanovisorStatus.self, from: Data(json.utf8))
  }

  /// The protocol's own example, with no action yet.
  static let running = #"""
    {
      "nanovisor": {"name": "FXNanovisor", "version": "0.2.0", "pid": 4242},
      "app": {"running": true, "pid": 4243, "version": "1.30.14"},
      "action": null
    }
    """#

  static let notRunning =
    #"{"nanovisor":{"name":"FXNanovisor","version":"0.2.0","pid":4242},"app":{"running":false,"pid":null},"action":null}"#

  /// The Rust prototype's (version 1): no name, and the heartbeat's fields.
  static let prototype = #"""
    {
      "nanovisor": {"version": "0.1.0", "pid": 4242},
      "app": {"running": true, "pid": 4243, "version": "1.30.8", "responsive": false},
      "reported": {"version": "1.30.8", "windows": [{"root": "/tmp"}], "age_seconds": 3},
      "action": null
    }
    """#

  static func with(action: String, running: Bool = true) -> String {
    #"{"nanovisor":{"name":"FXNanovisor","version":"0.2.0","pid":1},"app":{"running":\#(running)},"action":\#(action)}"#
  }

  @Test func theProtocolsExampleDecodes() throws {
    let status = try decode(Self.running)
    #expect(status.nanovisor == .init(name: "FXNanovisor", version: "0.2.0", pid: 4242))
    #expect(status.nanovisorWords == "FXNanovisor 0.2.0")
    #expect(status.app == .init(running: true, pid: 4243, version: "1.30.14"))
    #expect(status.action == nil)
    #expect(!status.isActing)
  }

  @Test func notRunningDecodesWithNoVersion() throws {
    let status = try decode(Self.notRunning)
    #expect(!status.app.running)
    #expect(status.app.pid == nil)
    #expect(status.app.version == nil)
  }

  static func app(_ fields: String) -> String {
    #"{"nanovisor":{"name":"FXNanovisor","version":"1.2.0","pid":1},"app":{\#(fields)},"action":null}"#
  }

  @Test func installedDecodesWhenGivenAndIsNilWhenNot() throws {
    let with = try decode(Self.app(#""running":true,"version":"1.30.14","installed":"1.30.14""#))
    #expect(with.app.installed == "1.30.14")
    #expect(with.relaunchNote == nil, "the same version: nothing waits")
    #expect(try decode(Self.running).app.installed == nil, "an older FXNanovisor")
    #expect(try decode(Self.running).relaunchNote == nil)
    #expect(try decode(Self.running).words == "FXMacroscope 1.30.14 is running")
  }

  @Test func aNewerInstallMeansARelaunchIsWaiting() throws {
    let status = try decode(Self.app(#""running":true,"version":"1.127.0","installed":"1.128.0""#))
    #expect(status.relaunchNote == "relaunch for 1.128.0")
    #expect(status.words == "FXMacroscope 1.127.0 is running · relaunch for 1.128.0")
  }

  @Test func anUnknownRunningVersionSaysSoAndNotesTheInstall() throws {
    let status = try decode(Self.app(#""running":true,"installed":"1.128.0""#))
    #expect(status.app.version == nil)
    #expect(status.words == "FXMacroscope is running, version unknown · relaunch for 1.128.0")
  }

  @Test func nothingWaitsWhenItIsntRunningOrTheInstallIsUnreadable() throws {
    let stopped = try decode(Self.app(#""running":false,"installed":"1.128.0""#))
    #expect(stopped.relaunchNote == nil)
    #expect(stopped.words == "FXMacroscope isn't running")
    let unreadable = try decode(Self.app(#""running":true,"version":"1.127.0""#))
    #expect(unreadable.relaunchNote == nil)
  }

  @Test func theRustPrototypesStatusIsNoLongerRead() {
    #expect(throws: (any Error).self) { try decode(Self.prototype) }
  }

  @Test func anActionUnderWayAndDone() throws {
    let stopping = try decode(
      Self.with(action: #"{"kind":"restart","detail":{"state":"stopping","deadline":1762600000}}"#))
    #expect(stopping.action?.kind == "restart")
    #expect(stopping.action?.detail?.state == "stopping")
    #expect(stopping.action?.detail?.deadline == 1_762_600_000)
    #expect(stopping.isActing)

    let done = try decode(
      Self.with(action: #"{"kind":"restart","detail":{"state":"done","detail":"stopped, then started"}}"#))
    #expect(done.action?.detail?.detail == "stopped, then started")
    #expect(!done.isActing)
  }

  @Test func aDetailThatIsntTextStillDecodes() throws {
    let status = try decode(
      Self.with(action: #"{"kind":"stop","detail":{"state":"stopping","detail":{"signal":"quit"}}}"#))
    #expect(status.action?.detail?.state == "stopping")
    #expect(status.action?.detail?.detail == nil)
  }

  @Test func theMenuOffersWhatMakesSense() throws {
    #expect(try decode(Self.running).commands == [.stop, .restart])
    #expect(try decode(Self.notRunning).commands == [.start])
    let acting = try decode(Self.with(action: #"{"kind":"restart","detail":{"state":"restarting"}}"#))
    #expect(acting.commands.isEmpty, "FXNanovisor would refuse with 409")
    let done = try decode(Self.with(action: #"{"kind":"stop","detail":{"state":"done","detail":"killed"}}"#, running: false))
    #expect(done.commands == [.start], "a finished action blocks nothing")
    #expect(NanovisorCommand.allCases.map(\.path) == ["v1/app/start", "v1/app/stop", "v1/app/restart"])
  }

  @Test func whatTheMacsSectionSays() throws {
    #expect(try decode(Self.running).words == "FXMacroscope 1.30.14 is running")
    #expect(try decode(Self.running).tone == .running)
    #expect(try decode(Self.notRunning).words == "FXMacroscope isn't running")
    #expect(try decode(Self.notRunning).tone == .stopped)
    let restarting = try decode(Self.with(action: #"{"kind":"restart","detail":{"state":"starting"}}"#))
    #expect(restarting.words == "Restarting FXMacroscope…", "the whole restart, either half")
    #expect(restarting.tone == .acting)
  }

  @Test func onlyStartIsHarmless() {
    #expect(NanovisorCommand.start.isDestructive == false)
    #expect(NanovisorCommand.stop.isDestructive)
    #expect(NanovisorCommand.restart.isDestructive)
  }
}

/// The nanovisor over HTTP, against `FakeHarness` answering for it on the same host.
@MainActor
struct NanovisorClientTests {
  private func client(_ fake: FakeHarness, token: String = "tok") -> NanovisorClient {
    NanovisorClient(harnessURL: fake.baseURL, token: token, session: fake.session)!
  }

  @Test func itsTheWindowsHostOnTheNanovisorsPort() {
    let client = NanovisorClient(
      harnessURL: URL(string: "http://home-mac.tail.ts.net:8123/?t=x")!, token: "tok")
    #expect(client?.baseURL.absoluteString == "http://home-mac.tail.ts.net:8765/")
  }

  @Test func itAlsoAsksTheMacsLocalName() {
    #expect(NanovisorClient.localName("home-mac.example.ts.net") == "home-mac.local")
    #expect(NanovisorClient.localName("home-mac.local") == nil, "already")
    #expect(NanovisorClient.localName("192.168.1.101") == nil, "an IP address")
    #expect(NanovisorClient.localName("fe80::1") == nil)
    #expect(NanovisorClient.localName("home-mac") == nil, "a single label")
    let clients = NanovisorClient.clients(
      harnessURL: URL(string: "http://home-mac.tail.ts.net:8123/")!, token: "tok")
    #expect(clients.map(\.host) == ["home-mac.tail.ts.net", "home-mac.local"])
  }

  @Test func statusCarriesTheToken() async throws {
    let fake = FakeHarness()
    fake.other = { seen in
      seen.path == "/v1/status"
        ? FakeHarness.Response(status: 200, lines: [NanovisorStatusTests.notRunning]) : nil
    }
    let result = await client(fake).status()
    #expect(try result.get().app.running == false)
    #expect(fake.seen.last?.authorization == "Bearer tok")
  }

  @Test func refusalsAndABusyNanovisorAreSaid() async {
    let fake = FakeHarness()
    fake.other = { seen in
      switch seen.path {
      case "/v1/status": FakeHarness.Response(status: 401, lines: [#"{"error":"a request needs the token"}"#])
      case "/v1/app/restart": FakeHarness.Response(status: 409, lines: [#"{"error":"a stop is under way"}"#])
      default: nil
      }
    }
    #expect(await client(fake).status() == .failure(.unauthorized))
    let restart = await client(fake).perform(.restart)
    #expect(Self.failure(restart) == .busy("a stop is under way"))
    #expect(fake.seen.last?.method == "POST")
  }

  private static func failure(_ result: Result<Void, NanovisorClient.Failure>) -> NanovisorClient.Failure? {
    if case .failure(let failure) = result { return failure }
    return nil
  }
}

/// One Mac's FXNanovisor, live: absent says why quietly, and an action is followed until it's done,
/// then the Mac's windows are told to reconnect.
@MainActor
struct MacNanovisorTests {
  @Test func noNanovisorIsAbsentNotAnError() async {
    let fake = FakeHarness()  // answers 404 to the nanovisor's paths
    let nanovisor = MacNanovisor()
    nanovisor.clients = [NanovisorClient(harnessURL: fake.baseURL, token: "tok", session: fake.session)!]
    await nanovisor.refresh()
    #expect(nanovisor.reach == .absent)
    #expect(nanovisor.status == nil)
    #expect(nanovisor.absentWords == "FXNanovisor answered 404")
    #expect(nanovisor.misses.map(\.host) == [fake.host])
  }

  @Test func whyNoneWasFoundIsSaid() async {
    let refusing = FakeHarness()
    refusing.other = { _ in FakeHarness.Response(status: 401, lines: [#"{"error":"no"}"#]) }
    let garbled = FakeHarness()
    garbled.other = { _ in FakeHarness.Response(status: 200, lines: [#"{"app":{}}"#]) }
    let nanovisor = MacNanovisor()
    nanovisor.clients = [
      NanovisorClient(harnessURL: garbled.baseURL, token: "tok", session: garbled.session)!,
      NanovisorClient(harnessURL: refusing.baseURL, token: "tok", session: refusing.session)!,
    ]
    await nanovisor.refresh()
    #expect(nanovisor.absentWords == "FXNanovisor refused the token", "a refusal first")
    #expect(nanovisor.misses.count == 2)
    if case .unreadable = nanovisor.misses.first?.failure {} else {
      Issue.record("an answer it can't read is said as such")
    }

    nanovisor.clients = []
    await nanovisor.refresh()
    #expect(nanovisor.absentWords == "No window link to find FXNanovisor by")
  }

  @Test func nothingAnsweringIsSaidSo() async {
    let nanovisor = MacNanovisor()
    // A host no fake answers: the fake's session fails it as unfound, with no network
    // (the real loopback was answered by something on the test Mac once).
    let session = FakeHarness().session
    nanovisor.clients = [
      NanovisorClient(harnessURL: URL(string: "http://nowhere.test:8123/")!, token: "tok", session: session)!
    ]
    await nanovisor.refresh()
    #expect(nanovisor.absentWords == "No FXNanovisor answered")
    if case .unreachable = nanovisor.misses.first?.failure {} else {
      Issue.record("no answer is unreachable")
    }
  }

  @Test func aRestartIsFollowedUntilDoneThenTheWindowsReconnect() async {
    let fake = FakeHarness()
    let statuses = Locked([
      NanovisorStatusTests.running,
      NanovisorStatusTests.with(action: #"{"kind":"restart","detail":{"state":"stopping"}}"#),
      NanovisorStatusTests.with(action: #"{"kind":"restart","detail":{"state":"starting"}}"#, running: false),
      NanovisorStatusTests.with(action: #"{"kind":"restart","detail":{"state":"done","detail":"stopped, then started"}}"#),
    ])
    fake.other = { seen in
      switch seen.path {
      case "/v1/status":
        let next = statuses.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        return FakeHarness.Response(status: 200, lines: [next])
      case "/v1/app/restart":
        return FakeHarness.Response(status: 202, lines: [#"{"ok":true,"action":"restart"}"#])
      default:
        return nil
      }
    }
    let nanovisor = MacNanovisor()
    nanovisor.followEvery = .milliseconds(20)
    nanovisor.clients = [NanovisorClient(harnessURL: fake.baseURL, token: "tok", session: fake.session)!]
    var reconnected = 0
    nanovisor.actionDone = { reconnected += 1 }
    await nanovisor.refresh()
    #expect(nanovisor.reach == .found)
    #expect(nanovisor.status?.commands.contains(.restart) == true)

    #expect(await nanovisor.perform(.restart) == nil)
    #expect(nanovisor.isActing, "said at once, before the next status")
    #expect(await eventually { reconnected == 1 })
    #expect(!nanovisor.isActing)
    #expect(nanovisor.status?.action?.detail?.detail == "stopped, then started")
    #expect(fake.seen.contains { $0.method == "POST" && $0.path == "/v1/app/restart" })
  }
}
