import Foundation
import MacroHarness
import MacsShared
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Restart on the harness path: stop, wait for `session-ended`, then a fresh session in its
/// place (an agent resuming the same conversation, a terminal a new shell), and the Mac's
/// question before restarting a live session.
@MainActor
struct HarnessRestartTests {
  nonisolated private static let stamp = "2026-11-05-100000+1100-tabs"

  /// A harness that answers `stop` with `stopped` and `start` with `started` `s9`.
  private func online(_ fake: FakeHarness) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "stop":
        return .init(
          status: 200, lines: [#"{"type":"stopped","req":"\#(req)","session":"\#(session)"}"#])
      case "start":
        let kind = object["kind"] as? String ?? ""
        let location = object["location"] as? String ?? ""
        return .init(
          status: 200,
          lines: [
            #"{"type":"started","req":"\#(req)","session":"s9","kind":"\#(kind)","location":"\#(location)"}"#
          ])
      case "attach":
        return .init(
          status: 200,
          lines: [
            #"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#
          ])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.restartWait = .seconds(2)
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

  private func started(_ harness: HarnessConnection, kind: String = "agent", conversation: String? = stamp) {
    let summary = conversation.map { #","summary":{"state":"idle","conversation":"\#($0)","title":"tabs"}"# } ?? ""
    say(
      harness,
      #"{"type":"session-started","session":"s1","kind":"\#(kind)","location":"ms"\#(summary)}"#)
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func anAgentStopsThenResumesItsConversationOnceEnded() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness)
    let target = try #require(harness.restartTarget("s1"))
    #expect(target.conversation == Self.stamp)
    let restart = Task { await harness.restart(target) }
    #expect(await eventually { !requests(fake, "stop").isEmpty })
    say(harness, #"{"type":"session-ending","session":"s1","reason":"stopped"}"#)
    try await Task.sleep(for: .milliseconds(200))
    #expect(requests(fake, "start").isEmpty, "nothing starts while it's still ending")
    say(harness, #"{"type":"session-ended","session":"s1","reason":"stopped","code":0}"#)
    #expect(await restart.value == .success("s9"))
    let start = try #require(requests(fake, "start").first)
    #expect(start["kind"] as? String == "agent")
    #expect(start["location"] as? String == "ms")
    #expect((start["payload"] as? [String: Any])?["conversation"] as? String == Self.stamp)
    #expect(harness.watches["s9"] != nil, "the phone watches the new one")
    harness.suspend()
  }

  @Test func anEndedSessionRestartsWithoutAStop() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    let target = HarnessConnection.RestartTarget(
      session: "s1", kind: "agent", location: "ms", conversation: Self.stamp)
    #expect(await harness.restart(target) == .success("s9"))
    #expect(requests(fake, "stop").isEmpty)
    #expect(requests(fake, "start").count == 1)
    harness.suspend()
  }

  @Test func aTerminalDoesntRestart() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, kind: "terminal", conversation: nil)
    let target = try #require(harness.restartTarget("s1"))
    guard case .failure = await harness.restart(target) else {
      Issue.record("restarted a terminal")
      return
    }
    #expect(requests(fake, "stop").isEmpty)
    #expect(requests(fake, "start").isEmpty)
    harness.suspend()
  }

  @Test func anAgentWithNoKnownConversationDoesntRestart() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, conversation: nil)
    let target = try #require(harness.restartTarget("s1"))
    guard case .failure = await harness.restart(target) else {
      Issue.record("restarted with no conversation")
      return
    }
    #expect(requests(fake, "stop").isEmpty, "nothing is stopped")
    harness.suspend()
  }

  @Test func aSessionThatDoesntEndInTimeSaysSo() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    harness.restartWait = .milliseconds(300)
    started(harness)
    let target = try #require(harness.restartTarget("s1"))
    guard case .failure(let failure) = await harness.restart(target) else {
      Issue.record("restarted before it ended")
      return
    }
    #expect(failure.message.contains("didn\u{2019}t stop in time"))
    #expect(requests(fake, "start").isEmpty)
    harness.suspend()
  }

  @Test func theQuestionIsTheMacsForAnAgentAndNoneOnceEnded() {
    let agent = HarnessConnection.RestartTarget(
      session: "s1", kind: "agent", location: "ms", conversation: Self.stamp)
    #expect(
      RestartFlow.question(agent, title: "tabs", status: .approval)
        == RestartQuestion.session("tabs", situation: .approval))
    #expect(
      RestartFlow.question(agent, title: "tabs", status: .waiting)
        == RestartQuestion.session("tabs", situation: .waiting))
    #expect(
      RestartFlow.question(agent, title: "tabs", status: .idle)
        == RestartQuestion.session("tabs", situation: .running))
    #expect(RestartFlow.question(agent, title: "tabs", status: nil) == nil)
    #expect(RestartFlow.question(agent, title: "tabs", status: .exited) == nil)
    #expect(RestartFlow.question(agent, title: "tabs", status: .failed) == nil)
    let terminal = HarnessConnection.RestartTarget(
      session: "s2", kind: "terminal", location: "ms", conversation: nil)
    let question = RestartFlow.question(terminal, title: "docs", status: .working)
    #expect(question?.title == "\u{201C}docs\u{201D} is still active.")
    #expect(question?.message.contains("hangs up its shell") == true)
    #expect(RestartFlow.question(terminal, title: "docs", status: nil) == nil)
  }
}

/// The switcher card's miniature (`WindowMiniature`): the window's list as its view lists
/// it, laid out as the list (folder headings, microspace names), cut off with "+ N more".
@MainActor
struct WindowMiniatureTests {
  private func info(_ id: String, _ kind: String, _ location: String, state: String? = "idle")
    -> HarnessSessionInfo
  {
    let summary = state.map { HarnessSessionSummary(state: $0, package: "\(id).agent") }
    return HarnessSessionInfo(
      session: id, kind: kind, location: location, watchers: 1, summary: summary)
  }

  private func conversation(_ short: String, _ location: String) throws -> HarnessConversation {
    HarnessConversation(
      location: location, id: "2026-11-05-100000+1100-\(short)", stamp: "2026-11-05-100000+1100",
      short: short)
  }

  @Test func theListsSectionsAndRowsInOrder() throws {
    let listing = HarnessScreen.listing(
      sessions: [info("s1", "agent", "scopes/a", state: "approval"), info("s2", "terminal", "scopes/b")],
      mail: [:], inactive: [try conversation("old", "scopes/a")], folders: [], anonymous: false,
      view: .allFiles)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx", maxRows: 9)
    #expect(rows.hidden == 0)
    #expect(
      rows.shown.map(\.kind) == [
        .folder("scopes"), .heading("a"), .session("s1", .approval), .inactive("old"),
        // a terminal has no row: `b` held only one, so it is gone
      ])
    #expect(rows.shown.map(\.depth) == [0, 1, 1, 1], "the microspace and its lines a level in")
  }

  @Test func itFollowsTheView() throws {
    let listing = HarnessScreen.listing(
      sessions: [info("s1", "agent", "scopes/a")], mail: [:],
      inactive: [try conversation("old", "scopes/a")], folders: [], anonymous: false,
      view: .active)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx", maxRows: 9)
    #expect(!rows.shown.contains { if case .inactive = $0.kind { true } else { false } })
  }

  @Test func itsCutOffWithACountOfTheRowsLeft() throws {
    let sessions = (1...6).map { info("s\($0)", "agent", "scopes/a") }
    let listing = HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: [], folders: [], anonymous: false, view: .allFiles)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx", maxRows: 4)
    #expect(rows.shown.count == 4)
    #expect(
      rows.hidden == 4, "the folder, the microspace and two sessions shown; four more")
    #expect(rows.shown.first?.kind == .folder("scopes"))
  }

  @Test func theRootIsHeadedByTheMacrospacesName() {
    let listing = HarnessScreen.listing(
      sessions: [info("s1", "agent", ".")], mail: [:], inactive: [], folders: [],
      anonymous: false, view: .allFiles)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx-agents", maxRows: 9)
    #expect(rows.shown.first?.kind == .heading("fx-agents"), "no folder heading above it")
  }

  @Test func aMicrospaceWithNothingListedIsntDrawn() {
    let listing = HarnessScreen.listing(
      sessions: [info("s1", "agent", "tools/b")], mail: [:], inactive: [],
      folders: [HarnessMicrospace(location: "scopes/a", name: "a")], anonymous: false,
      view: .allFiles)
    let rows = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx", maxRows: 9)
    #expect(
      rows.shown.map(\.kind) == [.folder("tools"), .heading("b"), .session("s1", .idle)],
      "`tools` shows `b` alone (`scopes` is a different folder): its heading stays")
  }
}
