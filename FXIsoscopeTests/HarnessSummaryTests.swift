import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Live rows on the harness path (fx-macroharness 0.7.0): each session's summary from the
/// list and from `session-updated`, the shared status an agent's summary shows, the
/// attention count, and the microspaces for the New Session picker.
@MainActor
struct HarnessSummaryTests {
  private func connection(
    _ fake: FakeHarness, reply: @escaping @Sendable (String, String) -> String
  ) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [reply(type, req)])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  /// A stream that opens, says hello and then `lines`, and stays open.
  private func stream(_ lines: [String] = []) -> [FakeHarness.Response] {
    [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello] + lines,
        stayOpen: true)
    ]
  }

  nonisolated private static func sessions(_ req: String, _ list: String) -> String {
    #"{"type":"sessions","req":"\#(req)","sessions":\#(list)}"#
  }

  /// A `session-updated` broadcast, as the stream delivers it.
  private func updated(_ session: HarnessSessionID, _ summary: HarnessSessionSummary)
    -> HarnessConnection.Inbound
  {
    .message(.sessionUpdated(session: session, summary: summary))
  }

  // MARK: Reading a summary (MacroHarness decodes it; the status table is MacsSharedCore's)

  @Test func aSummaryKeepsWhatItKnowsAndIgnoresTheRest() throws {
    let line =
      #"{"type":"session-updated","session":"s2","summary":{"state":"approval","activity":"approval","gate":"approve","title":"tabs","conversation":"2026-11-07-101010+1100","provider":"claude","cwd":"docs","mood":"cheerful"}}"#
    let message = try #require(HarnessMessage(line: line))
    #expect(
      message
        == .sessionUpdated(
          session: "s2",
          summary: HarnessSessionSummary(
            state: "approval", activity: "approval", gate: "approve", title: "tabs",
            conversation: "2026-11-07-101010+1100", provider: "claude", cwd: "docs")))
  }

  @Test func aTerminalsControllerMayBeNoOne() throws {
    let held = try #require(
      HarnessMessage(
        line: #"{"type":"session-updated","session":"s3","summary":{"rows":40,"cols":120,"controller":7,"cwd":"/Users/me"}}"#))
    #expect(
      held
        == .sessionUpdated(
          session: "s3",
          summary: HarnessSessionSummary(cwd: "/Users/me", rows: 40, cols: 120, controller: 7)))
    let free = try #require(
      HarnessMessage(
        line: #"{"type":"session-updated","session":"s3","summary":{"rows":40,"cols":120,"controller":null}}"#))
    #expect(
      free == .sessionUpdated(session: "s3", summary: HarnessSessionSummary(rows: 40, cols: 120)))
  }

  @Test func anAgentsRowShowsTheSharedStatus() {
    let status = { (summary: HarnessSessionSummary?) in
      SessionStatusKind(harnessState: summary?.state, activity: summary?.activity)
    }
    #expect(status(HarnessSessionSummary(state: "waiting", activity: "question")) == .waiting)
    #expect(status(HarnessSessionSummary(state: "idle")) == .idle)
    #expect(status(nil) == .starting, "no summary yet, or MICA starting up (no state)")
  }

  /// 153922: an agent's name is its package folder's name, from the harness's first summary
  /// (`sub/engineer.agent` is "engineer"); MICA's title and an attached file's name name
  /// nothing. Fails before: the title and the file's name came first, and a copy had no name.
  @Test func anAgentIsNamedByItsPackageFolderAlone() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1)
    #expect(HarnessRowText.title(info, nil) == "", "no package yet: no name, never a number")
    #expect(HarnessRowText.title(info, HarnessSessionSummary(title: "tabs")) == "")
    let engineer = HarnessSessionSummary(package: "sub/engineer.agent")
    #expect(HarnessRowText.name(engineer) == "engineer")
    #expect(HarnessRowText.title(info, engineer) == "engineer")
    #expect(
      HarnessRowText.name(HarnessSessionSummary(title: "tabs", package: "engineer.agent"))
        == "engineer", "MICA's title doesn't name it")
    #expect(
      HarnessRowText.name(HarnessSessionSummary(package: "notes.md.agent", about: "notes.md"))
        == "notes.md")
    #expect(
      HarnessRowText.name(HarnessSessionSummary(package: "engineer.agent", copy: true))
        == "engineer", "a copy's folder names it too; its notice's suffix comes in rowTitle")
    #expect(HarnessRowText.name(HarnessSessionSummary(package: ".agent")) == nil)
    #expect(HarnessRowText.detail("working", HarnessSessionSummary(provider: "claude")) == "working · claude")
    #expect(HarnessRowText.detail("idle", nil) == "idle")
  }

  /// 153922: an agent whose summary has no package yet still has its row.
  @Test func anAgentWithNoPackageYetStillHasItsRow() {
    let sessions = ["s1", "s2"].map {
      HarnessSessionInfo(session: $0, kind: "agent", location: "ms", watchers: 0)
    }
    let listed = HarnessScreen.listing(
      sessions: sessions, summaries: ["s1": HarnessSessionSummary(cwd: "/Users/me")],
      mail: [:], inactive: [], folders: [], anonymous: false, view: .all
    ).groups.flatMap(\.sessions).map(\.session).sorted()
    #expect(listed == ["s1", "s2"])
  }

  /// isos-5, isos-10, 051920, then 142724: the row says what the agent runs on in the composer
  /// chain's steps, with the account and the model, never the raw `claude-code/opus`; its own
  /// `·` between them, not the chain's `›`.
  @Test func aRowSaysWhatItRunsOnAsTheComposerLineDoes() {
    let summary = HarnessSessionSummary(provider: "claude-code/opus", tier: "large", account: "work")
    #expect(
      HarnessRowText.detail("working", summary) == "working · Claude Code · work · large (opus)")
    #expect(
      HarnessRowText.detail("idle", HarnessSessionSummary(provider: "claude-code/opus"))
        == "idle · Claude Code · opus")
  }

  /// isos-10 (163713): the summary's display name and model, as the composer line shows them.
  @Test func aRowShowsTheSummarysDisplayNameAndModel() {
    let summary = HarnessSessionSummary(
      provider: "fireworks", tier: "small", providerDisplayName: "Fireworks",
      model: "accounts/fireworks/models/glm-5p3-flash")
    #expect(HarnessRowText.detail("idle", summary) == "idle · Fireworks · small (glm-5p3-flash)")
  }

  // MARK: Keeping the rows live

  @Test func theListBringsEachSessionsSummary() async {
    let fake = FakeHarness()
    fake.streams = stream()
    let harness = connection(fake) { type, req in
      Self.sessions(
        req,
        #"[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"waiting","activity":"question","title":"tabs"}},{"session":"s2","kind":"agent","location":"ms","watchers":0}]"#
      )
    }
    harness.connect()
    #expect(await eventually { harness.sessions.count == 2 })
    #expect(harness.summary("s1")?.title == "tabs")
    #expect(harness.summary("s2") == nil, "an older harness, or a kind without one")
    #expect(harness.attentionCount == 1)
    harness.suspend()
    #expect(harness.attentionCount == 0, "stale while not connected")
  }

  @Test func updatesReachEveryClientWatcherOrNot() async {
    let fake = FakeHarness()
    fake.streams = stream([
      #"{"type":"session-started","session":"s5","kind":"agent","location":"ms","summary":{"state":"running"}}"#,
      #"{"type":"session-updated","session":"s5","summary":{"state":"approval","activity":"approval","gate":"approve","title":"tabs"}}"#,
    ])
    let harness = connection(fake) { _, req in Self.sessions(req, "[]") }
    harness.connect()
    #expect(await eventually { harness.summary("s5")?.state == "approval" })
    #expect(harness.watches.isEmpty, "no attach needed")
    #expect(harness.attentionCount == 1)
    harness.handle(updated("s5", HarnessSessionSummary(state: "running", activity: "working", title: "tabs")))
    #expect(harness.summary("s5")?.gate == nil, "each summary replaces the last whole")
    #expect(harness.attentionCount == 0)
    harness.suspend()
  }

  @Test func aSessionStartedWithItsSummaryShowsIt() async {
    let fake = FakeHarness()
    fake.streams = stream([
      #"{"type":"session-started","session":"s6","kind":"agent","location":"ms","summary":{"state":"running","activity":"idle"}}"#
    ])
    let harness = connection(fake) { _, req in Self.sessions(req, "[]") }
    harness.connect()
    #expect(await eventually { harness.sessions.contains { $0.session == "s6" } })
    #expect(harness.summary("s6")?.activity == "idle")
    harness.suspend()
  }

  @Test func aListThatArrivesLateKeepsWhatChangedMeanwhile() async {
    let fake = FakeHarness()
    fake.streams = stream()
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      // A snapshot from before the broadcasts below, answered after them.
      return .init(
        status: 200,
        lines: [
          Self.sessions(
            req,
            #"[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"running","activity":"idle"}},{"session":"s2","kind":"agent","location":"ms","watchers":1,"summary":{"state":"running"}}]"#
          )
        ],
        delay: 0.3)
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    harness.handle(.message(HarnessMessage(line: #"{"type":"session-ending","session":"s2","reason":"stopped"}"#)!))
    harness.handle(.message(HarnessMessage(line: #"{"type":"session-started","session":"s3","kind":"agent","location":"ms","summary":{"state":"running"}}"#)!))
    harness.handle(updated("s1", HarnessSessionSummary(state: "waiting", activity: "question")))
    #expect(await eventually { harness.sessions.contains { $0.session == "s1" } })
    #expect(harness.sessions.map(\.session).sorted() == ["s1", "s3"])
    #expect(harness.summary("s1")?.state == "waiting", "newer than the snapshot")
    #expect(harness.summary("s2") == nil)
    #expect(harness.summary("s3")?.state == "running")
    harness.suspend()
  }

  @Test func anEndedSessionsSummaryGoes() {
    let harness = connection(FakeHarness()) { _, req in Self.sessions(req, "[]") }
    harness.handle(.message(HarnessMessage(line: #"{"type":"session-started","session":"s1","kind":"agent","location":"ms"}"#)!))
    harness.handle(updated("s1", HarnessSessionSummary(state: "waiting")))
    harness.handle(.message(HarnessMessage(line: #"{"type":"session-ending","session":"s1","reason":"stopped"}"#)!))
    #expect(harness.summary("s1") == nil)
  }
}
