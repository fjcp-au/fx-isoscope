import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Viewer sessions through the harness (fx-macroharness's `docs/protocol.md`, "Viewer
/// sessions"): where their rows go, what opening and leaving one sends, and that only the
/// human's close sends `stop`.
@MainActor
struct HarnessViewerTests {
  static let hello =
    #"{"type":"hello","protocol":1,"version":"0.20.0","kinds":["agent","terminal","viewer"],"root":"/Users/me/fx-agents","client":1}"#

  private static func viewer(_ session: String, location: String, path: String, state: String = "ok")
    -> (id: String, json: String)
  {
    let microspace = "scopes/fx-isoscope"
    return (
      session,
      #"{"session":"\#(session)","kind":"viewer","location":"\#(location)","watchers":0,"summary":{"path":"\#(path)","microspace":"\#(microspace)","state":"\#(state)"}}"#
    )
  }

  /// What a `start` of a viewer is answered with.
  enum StartAnswer: Sendable {
    case started(String)
    case attached(String)
    case error(String)
  }

  /// `fake` answers as a harness with these viewers open.
  private func runs(
    _ fake: FakeHarness, _ sessions: [(id: String, json: String)], start: StartAnswer = .error("no")
  ) {
    let list = sessions.map(\.json).joined(separator: ",")
    let ids = Set(sessions.map(\.id))
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      func line(_ text: String) -> FakeHarness.Response { .init(status: 200, lines: [text]) }
      switch type {
      case "list":
        return line(#"{"type":"sessions","req":"\#(req)","sessions":[\#(list)]}"#)
      case "attach" where ids.contains(session):
        return line(
          #"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"viewer","location":"scopes/fx-isoscope/docs"}"#
        )
      case "attach":
        return line(
          #"{"type":"error","req":"\#(req)","session":"\#(session)","message":"no session \#(session)"}"#
        )
      case "detach":
        return line(#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#)
      case "input":
        return .init(status: 204)
      case "stop":
        return line(#"{"type":"stopped","req":"\#(req)","session":"\#(session)"}"#)
      case "start":
        switch start {
        case .started(let id):
          return line(
            #"{"type":"started","req":"\#(req)","session":"\#(id)","kind":"viewer","location":"scopes/fx-isoscope/docs","pid":77}"#
          )
        case .attached(let id):
          return line(
            #"{"type":"attached","req":"\#(req)","session":"\#(id)","kind":"viewer","location":"scopes/fx-isoscope/docs"}"#
          )
        case .error(let message):
          return line(#"{"type":"error","req":"\#(req)","message":"\#(message)"}"#)
        }
      default:
        return line(#"{"type":"error","req":"\#(req)","message":"no"}"#)
      }
    }
  }

  private func online(_ fake: FakeHarness, hello: String = HarnessViewerTests.hello, listing count: Int)
    async -> HarnessConnection
  {
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(4, resumed: false), hello], stayOpen: true)
    ]
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.sessions.count == count })
    return harness
  }

  /// The requests of a type the fake saw, as their objects.
  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  /// The viewer frames sent up as `input` for a session, by their `type`.
  private func inputs(_ fake: FakeHarness, _ session: String) -> [String] {
    requests(fake, "input").filter { $0["session"] as? String == session }.compactMap { object in
      // The payload goes up as an object or as its text, whichever the client sends.
      if let payload = object["payload"] as? [String: Any] { return payload["type"] as? String }
      guard let text = object["payload"] as? String,
        let payload = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
      else { return nil }
      return payload["type"] as? String
    }
  }

  private static let markdown =
    #"{"type":"viewer-content","seq":1,"path":"docs/notes.md","media_type":"text/markdown","size":7,"sha256":"aa","modified":"2026-11-10T08:00:00Z","chunk":0,"chunks":1,"data":"IyBIZWxsbw=="}"#

  private func give(_ watch: HarnessViewerWatch, _ lines: String...) {
    for line in lines { watch.receive(.event(session: watch.session, payload: line)) }
  }

  // MARK: Where the rows go

  @Test func aViewerIsListedInItsMicrospaceNotItsFilesFolder() {
    func info(_ session: String, _ location: String) -> HarnessSessionInfo {
      HarnessSessionInfo(session: session, kind: HarnessKinds.viewer, location: location, watchers: 0)
    }
    func summary(_ path: String, _ microspace: String, _ state: String = "ok") -> HarnessSessionSummary {
      HarnessSessionSummary(object: ["path": path, "microspace": microspace, "state": state])
    }
    let agent = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "scopes/fx-isoscope", watchers: 0)
    let sessions = [
      agent, info("s2", "scopes/fx-isoscope/docs"), info("s3", "scopes/fx-isoscope/docs/img"),
      info("s4", "scopes/fx-isoscope"), info("s5", "tools/fx-pbl"), info("s6", "tools/fx-pbl"),
    ]
    let summaries = [
      "s2": summary("docs/technical-design.md", "scopes/fx-isoscope"),
      "s3": summary("docs/img/Layout.svg", "scopes/fx-isoscope", "missing"),
      "s4": summary("README.md", "scopes/fx-isoscope"),
      "s5": summary("notes.pdf", "tools/fx-pbl"),
      // s6 has no summary yet: nothing says which microspace it is.
    ]
    func listing(_ view: AgentFilter) -> HarnessScreen.Listing {
      HarnessScreen.listing(
        sessions: sessions, summaries: summaries, mail: [:], inactive: [], folders: [],
        anonymous: false, view: view)
    }
    let all = listing(.allFiles)
    #expect(
      all.groups.map(\.location) == ["scopes/fx-isoscope", "tools/fx-pbl"],
      "no section for a file's folder")
    let isoscope = all.groups[0]
    #expect(isoscope.sessions == [agent])
    #expect(
      isoscope.viewers.map(\.name) == ["Layout.svg", "README.md", "technical-design.md"],
      "by name, whatever the case")
    #expect(isoscope.viewers.map(\.folder) == ["docs/img", nil, "docs"])
    #expect(isoscope.viewers.map(\.missing) == [true, false, false])
    #expect(all.groups[1].viewers.map(\.id) == ["s5"], "one not yet summarised waits")
    // A viewer has no agent: Active lists none, nor a microspace holding only one (item
    // 155950: Active listed every open file).
    let active = listing(.active)
    #expect(active.groups.map(\.location) == ["scopes/fx-isoscope"], "fx-pbl holds only a viewer")
    #expect(active.groups.first?.sessions == [agent])
    #expect(active.groups.allSatisfy { $0.viewers.isEmpty }, "no viewer in Active")

    #expect(HarnessViewerRow.label(isoscope.viewers[1]) == "README.md, viewer")
    #expect(HarnessViewerRow.label(isoscope.viewers[0]) == "Layout.svg, viewer, file missing")
  }

  @Test func theListsSummariesPlaceTheViewers() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    #expect(harness.viewerSessions.map(\.session) == ["s7"])
    let listing = HarnessScreen.listing(
      sessions: harness.sessions, summaries: harness.summaries, mail: [:], inactive: [],
      folders: [], anonymous: false, view: .allFiles)
    #expect(listing.groups.map(\.location) == ["scopes/fx-isoscope"])
    #expect(listing.groups.first?.viewers.map(\.path) == ["docs/notes.md"])
    harness.suspend()
  }

  // MARK: Opening one

  @Test func openingARowAttachesAndAsksForTheFile() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached && inputs(fake, "s7") == ["viewer-refresh"] })
    #expect(watch.document.state == nil, "nothing came with the attach")

    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    #expect(watch.document.state == .ok)
    #expect(watch.document.file?.format == .markdown)
    #expect(watch.document.file?.name == "notes.md")
    #expect(watch.document.file.map { String(decoding: $0.data, as: UTF8.self) } == "# Hello")

    // A second screen on it (the iPad's other pane) shares the watch.
    #expect(harness.watchViewer("s7") === watch)
    harness.unwatchViewer("s7")
    #expect(harness.viewers["s7"] === watch)
    #expect(requests(fake, "detach").isEmpty)
    harness.suspend()
  }

  @Test func aNewReadingReplacesTheFile() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached })
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    #expect(watch.document.file?.seq == 1)
    give(
      watch,
      #"{"type":"viewer-content","seq":2,"path":"docs/notes.md","media_type":"text/markdown","size":5,"sha256":"bb","modified":"2026-11-10T08:01:00Z","chunk":0,"chunks":1,"data":"IyBCeWU="}"#
    )
    #expect(watch.document.file?.seq == 2)
    #expect(watch.document.file.map { String(decoding: $0.data, as: UTF8.self) } == "# Bye")

    give(
      watch,
      #"{"type":"viewer-state","state":"refused","detail":{"message":"the sandbox rules refuse this file","rule":"deny read ~/.ssh/**"}}"#
    )
    #expect(watch.document.state == .refused)
    #expect(watch.document.detail.rule == "deny read ~/.ssh/**")
    harness.suspend()
  }

  // MARK: Leaving one

  @Test func leavingTheScreenDetachesAndNeverStops() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached })
    harness.unwatchViewer("s7")
    #expect(harness.viewers.isEmpty)
    #expect(
      await eventually { requests(fake, "detach").map { $0["session"] as? String } == ["s7"] })
    #expect(harness.sessions.map(\.session) == ["s7"], "still open, still listed")

    // Backgrounding with one on screen doesn't close it either.
    let again = harness.watchViewer("s7")
    #expect(await eventually { again.isAttached })
    harness.suspend()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(requests(fake, "stop").isEmpty, "only the human closes a viewer")
  }

  @Test func closingItSendsStopAndItsEndDropsTheRow() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    #expect(await harness.stop("s7") == nil)
    #expect(requests(fake, "stop").map { $0["session"] as? String } == ["s7"])
    harness.handle(.message(.sessionEnded(session: "s7", reason: .stopped, code: nil)))
    #expect(harness.sessions.isEmpty)
    harness.suspend()
  }

  @Test func aViewerAnAgentOpenedIsListedAndNotWatched() async {
    let fake = FakeHarness()
    runs(fake, [])
    let harness = await online(fake, listing: 0)
    let line =
      #"{"type":"session-started","session":"s8","kind":"viewer","location":"scopes/fx-isoscope/docs","summary":{"path":"docs/notes.md","microspace":"scopes/fx-isoscope","state":"ok"}}"#
    if let message = HarnessMessage(line: line) { harness.handle(.message(message)) }
    #expect(harness.viewerSessions.map(\.session) == ["s8"])
    #expect(harness.summaries["s8"]?.microspace == "scopes/fx-isoscope")
    #expect(harness.viewers.isEmpty, "it doesn't take the screen")
    try? await Task.sleep(for: .milliseconds(100))
    #expect(requests(fake, "attach").isEmpty)
    harness.suspend()
  }

  @Test func aViewerClosedElsewhereTellsItsScreen() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached })
    harness.handle(.message(.sessionEnded(session: "s7", reason: .stopped, code: nil)))
    #expect(watch.hasEnded)
    #expect(harness.viewers["s7"] === watch, "kept while its screen shows it")
    harness.unwatchViewer("s7")
    #expect(harness.viewers.isEmpty)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(requests(fake, "detach").isEmpty, "the harness let it go already")
    harness.suspend()
  }

  // MARK: Opening a file

  @Test func openingAFileStartsAViewerAndWaitsForTheFileToCome() async throws {
    let fake = FakeHarness()
    runs(fake, [], start: .started("s9"))
    let harness = await online(fake, listing: 0)
    let result = await harness.openViewer(location: ".", path: "scopes/fx-isoscope/docs/notes.md")
    #expect(try result.get() == "s9")
    let start = try #require(requests(fake, "start").first)
    #expect(start["kind"] as? String == "viewer")
    #expect(start["location"] as? String == ".")
    let payload =
      (start["payload"] as? [String: Any])
      ?? (start["payload"] as? String).flatMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      }
    #expect(payload?["path"] as? String == "scopes/fx-isoscope/docs/notes.md")
    #expect(harness.sessions.map(\.session) == ["s9"])

    let watch = try #require(harness.viewers["s9"])
    #expect(watch.isAttached)
    // Its starter is sent the file unasked.
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    try await Task.sleep(for: .milliseconds(1300))
    #expect(inputs(fake, "s9").isEmpty, "it came, so it isn't asked for")
    #expect(harness.watchViewer("s9") === watch, "its screen takes the same watch")
    harness.suspend()
  }

  @Test func aStarterAsksWhenNothingComes() async throws {
    let fake = FakeHarness()
    runs(fake, [], start: .started("s9"))
    let harness = await online(fake, listing: 0)
    _ = await harness.openViewer(location: ".", path: "a.md")
    #expect(inputs(fake, "s9").isEmpty)
    #expect(await eventually { inputs(fake, "s9") == ["viewer-refresh"] })
    harness.suspend()
  }

  @Test func openingAFileThatIsOpenJoinsItsViewer() async throws {
    let fake = FakeHarness()
    runs(
      fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")],
      start: .attached("s7"))
    let harness = await online(fake, listing: 1)
    let result = await harness.openViewer(location: ".", path: "scopes/fx-isoscope/docs/notes.md")
    #expect(try result.get() == "s7")
    #expect(harness.sessions.count == 1, "not listed twice")
    let watch = try #require(harness.viewers["s7"])
    #expect(await eventually { inputs(fake, "s7") == ["viewer-refresh"] }, "a joiner asks at once")
    #expect(requests(fake, "attach").isEmpty, "the start attached it")

    // On screen already: the same watch, and what it shows stays.
    _ = harness.watchViewer("s7")
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    let again = await harness.openViewer(location: ".", path: "scopes/fx-isoscope/docs/notes.md")
    #expect(try again.get() == "s7")
    #expect(harness.viewers["s7"] === watch)
    #expect(watch.document.file?.seq == 1)
    harness.suspend()
  }

  @Test func aRefusedOpenSaysWhy() async {
    let fake = FakeHarness()
    runs(fake, [], start: .error("no microspace holds scopes/nowhere/a.md"))
    let harness = await online(fake, listing: 0)
    let result = await harness.openViewer(location: ".", path: "scopes/nowhere/a.md")
    #expect(
      result == .failure(.init(message: "no microspace holds scopes/nowhere/a.md")))
    #expect(harness.viewers.isEmpty)
    harness.suspend()
  }

  // MARK: A relaunched harness

  @Test func aViewersIdThatNamesAnotherFileStartsOver() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let old = harness.watchViewer("s7")
    #expect(await eventually { old.isAttached })
    give(old, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)

    // FXMacroscope relaunched: `s7` is another file's viewer now.
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/other.md")])
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { harness.viewers["s7"].map { $0 !== old && $0.isAttached } == true })
    #expect(harness.viewers["s7"]?.document.file == nil, "not the old file")
    harness.suspend()
  }

  @Test func aViewerTheNewHarnessDoesntHaveSaysItHasGone() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached })
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)

    runs(fake, [])
    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { watch.problem != nil && harness.sessions.isEmpty })
    #expect(watch.problem == "Couldn't watch this viewer: no session s7.")
    #expect(watch.document.file?.seq == 1, "the screen keeps what it shows")
    harness.suspend()
  }

  @Test func theSameViewerAfterANewClientIsAttachedAndAskedAgain() async {
    let fake = FakeHarness()
    runs(fake, [Self.viewer("s7", location: "scopes/fx-isoscope/docs", path: "docs/notes.md")])
    let harness = await online(fake, listing: 1)
    let watch = harness.watchViewer("s7")
    #expect(await eventually { watch.isAttached && inputs(fake, "s7").count == 1 })
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)

    harness.handle(.stream(.opened(client: 1, resumed: false)))
    #expect(await eventually { inputs(fake, "s7").count == 2 })
    #expect(harness.viewers["s7"] === watch, "confirmed: the same watch")
    #expect(watch.isAttached)
    #expect(watch.document.file?.seq == 1, "what it showed stays until the answer comes")
    harness.suspend()
  }

  @Test func aRefusedLinkRequestLeavesTheViewerShowing() async {
    let watch = HarnessViewerWatch(session: "s1") { _, refused in refused("no such input") }
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    let answer = await watch.document.wikiLink("z/AAA.md")
    #expect(answer == .unanswered)
    #expect(watch.document.failure == nil)
    #expect(watch.document.file?.seq == 1)
  }

  @Test func aRefusedRefreshStillFailsTheDocumentWithTheHarnessWords() async {
    let watch = HarnessViewerWatch(session: "s1") { _, refused in refused("no such input") }
    give(watch, #"{"type":"viewer-state","state":"ok"}"#, Self.markdown)
    watch.document.refresh()
    #expect(
      await eventually {
        watch.document.failure == "fx-macroharness refused the viewer's request: no such input"
      })
  }
}
