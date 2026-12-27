import Foundation
import MacroHarness
import NanoChat
import Testing

@testable import FXIsoscope

/// The nanoagents' audit record (isos-8, arch's `docs/audit-trail-nanoagents-design.md`):
/// the recorder's answer numbers, a tool call's fields, the push question's events, the
/// session's hooks into the outbox, the Settings switch, and the trail's nano rows.
@MainActor
struct NanoAuditTests {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-nano-audit-tests-\(UUID().uuidString)", isDirectory: true)
  let notifier = SilentNanoNotifier()

  func makeAgents(recorder: NanoAuditRecorder?, defaults: UserDefaults? = nil) -> NanoAgents {
    let agents = NanoAgents(
      store: NanoStore(directory: directory.appendingPathComponent("nano")), keys: MemoryNanoKeys(),
      defaults: defaults, transport: FixtureNanoTransport(), notifier: notifier, audit: recorder)
    agents.save(
      provider: NanoProvider(id: "p1", name: "Anthropic", kind: .anthropic, defaultModel: "claude-demo-large"),
      key: "fixture-key")
    return agents
  }

  func settle(_ session: NanoChatSession) async {
    for _ in 0..<250 where session.isStreaming { try? await Task.sleep(for: .milliseconds(20)) }
  }

  // MARK: The recorder

  @Test func answerNumbersCountPerConversationAndSurviveARelaunch() {
    let dir = directory.appendingPathComponent("audit")
    let recorder = NanoAuditRecorder(directory: dir)
    #expect(recorder.nextAnswer(in: "a") == 1)
    #expect(recorder.nextAnswer(in: "a") == 2)
    #expect(recorder.nextAnswer(in: "b") == 1)
    // Kept on disk: a new recorder carries on.
    let again = NanoAuditRecorder(directory: dir)
    #expect(again.nextAnswer(in: "a") == 3)
    again.forget("a")
    #expect(again.nextAnswer(in: "a") == 1)
  }

  @Test func recordingQueuesTheEntryAndSaysSo() {
    let recorder = NanoAuditRecorder(directory: directory.appendingPathComponent("audit"))
    var told = 0
    recorder.onRecord = { told += 1 }
    recorder.record(.shown(nano: "a", answer: 1, bodyBytes: 12))
    #expect(told == 1)
    #expect(recorder.outbox.entries.map(\.event) == ["shown"])
    #expect(recorder.outbox.entries.first?.clientSeq == 1)
  }

  // MARK: A tool call's fields

  @Test func aToolCallRecordsSizesNeverContent() {
    let write = NanoAuditToolFields.entry(
      NanoToolCall(id: "1", name: "write-file", input: ["path": "a.md", "content": "héllo"]),
      result: (text: "ok", isError: false), nano: "n", answer: 2, title: nil)
    #expect(write.event == "tool-call")
    #expect(write.fields["path"] == .string("a.md"))
    #expect(write.fields["bytes"] == .int(6))
    #expect(write.fields["ok"] == .bool(true))
    #expect(write.fields["tool"] == .string("write_file"), "the name scopekit's summary counts by")
    #expect(!write.object.values.contains { ($0 as? String) == "héllo" })

    let read = NanoAuditToolFields.entry(
      NanoToolCall(id: "2", name: "read-file", input: ["path": "b"]),
      result: (text: "1234", isError: false), nano: "n", answer: 2, title: nil)
    #expect(read.fields["bytes"] == .int(4))
    let failed = NanoAuditToolFields.entry(
      NanoToolCall(id: "3", name: "read-file", input: ["path": "b"]),
      result: (text: "Error: no such file", isError: true), nano: "n", answer: 2, title: nil)
    #expect(failed.fields["bytes"] == nil)
    #expect(failed.fields["ok"] == .bool(false))

    let commit = NanoAuditToolFields.entry(
      NanoToolCall(id: "4", name: "git-commit", input: ["message": "Fix it"]),
      result: (text: WorkingCopyBridge.commitWaitingPrefix + " …", isError: false), nano: "n",
      answer: 2, title: "Trip")
    #expect(commit.fields["tool"] == .string("git_commit"))
    #expect(commit.fields["message"] == .string("Fix it"))
    #expect(commit.fields["waiting"] == .bool(true))
    #expect(commit.fields["title"] == .string("Trip"))
  }

  // MARK: The push question

  private func asking(_ confirmation: PushConfirmation, _ message: String) async -> Task<Bool, Never> {
    let task = Task { await confirmation.ask(repo: "fx", message: message) }
    for _ in 0..<100 where confirmation.question?.message != message {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return task
  }

  @Test func thePushQuestionReportsItsAskAndEnd() async {
    let confirmation = PushConfirmation()
    var events: [String] = []
    confirmation.onEvent = { event in
      switch event {
      case .asked: events.append("asked")
      case .ended(_, let outcome, _): events.append(outcome.rawValue)
      }
    }
    let first = await asking(confirmation, "m")
    let second = await asking(confirmation, "m2")
    #expect(await first.value == false)
    confirmation.answer(true)
    #expect(await second.value == true)
    let third = await asking(confirmation, "m3")
    confirmation.answer(false, outcome: .dismissed)
    #expect(await third.value == false)
    // Nothing up: no second end.
    confirmation.answer(false, outcome: .dismissed)
    #expect(events == ["asked", "replaced", "asked", "allowed", "asked", "dismissed"])
  }

  @Test func aStopEndsThePushQuestionAsStopped() async {
    let confirmation = PushConfirmation()
    var outcomes: [NanoAuditPushOutcome] = []
    confirmation.onEvent = { if case .ended(_, let outcome, _) = $0 { outcomes.append(outcome) } }
    let task = await asking(confirmation, "m")
    task.cancel()
    #expect(await task.value == false)
    for _ in 0..<100 where outcomes.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(outcomes == [.stopped])
  }

  // MARK: The session's hooks

  @Test func anAnswerRecordsItsPromptAnswerAndNotificationUnderOneNumber() async throws {
    let recorder = NanoAuditRecorder(directory: directory.appendingPathComponent("audit"))
    let agents = makeAgents(recorder: recorder)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello there"))
    await settle(session)
    let entries = recorder.outbox.entries
    #expect(entries.map(\.event) == ["prompt", "answer", "shown"])
    #expect(Set(entries.map(\.answer)) == [1])
    #expect(Set(entries.map(\.nano)) == [session.id])
    let prompt = try #require(entries.first)
    #expect(prompt.fields["bytes"] == .int(11))
    #expect(prompt.fields["mode"] == .string("chat"))
    #expect(prompt.fields["provider"] == .string("Anthropic"))
    #expect(prompt.fields["title"] == nil)  // never the first message's line
    #expect(entries[1].fields["outcome"] == .string("done"))
    #expect(entries[1].fields["bytes"] == .int("Hello from the fixture.".utf8.count))
    // No words of the prompt or the answer anywhere.
    let words = entries.flatMap { $0.object.values.compactMap { $0 as? String } }
    #expect(!words.contains { $0.contains("Hello") })
  }

  @Test func theOldSwitchOffStillRecords() async throws {
    // The audit is always recorded: the old Settings switch's stored false is ignored.
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    defaults.set(false, forKey: "nano.recordAudit")
    let recorder = NanoAuditRecorder(directory: directory.appendingPathComponent("audit"))
    let agents = makeAgents(recorder: recorder, defaults: defaults)
    let session = try #require(agents.newSession())
    #expect(agents.auditAnswerNumber(for: session.id) != nil)
    #expect(session.send("Hello"))
    await settle(session)
    #expect(!recorder.outbox.entries.isEmpty)
  }

  @Test func noRecorderRecordsNothing() async throws {
    let agents = makeAgents(recorder: nil)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    #expect(agents.auditAnswerNumber(for: session.id) == nil)
  }

  @Test func noNotificationRecordsNoShown() async throws {
    let recorder = NanoAuditRecorder(directory: directory.appendingPathComponent("audit"))
    notifier.notifies = false
    let agents = makeAgents(recorder: recorder)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    #expect(recorder.outbox.entries.map(\.event) == ["prompt", "answer"])
  }

  // MARK: The trail's rows

  private func entry(_ seq: Int, _ event: String, _ fields: [String: AuditValue]) -> AuditEntry {
    var all = fields
    all["event"] = .string(event)
    all["nano"] = .string("c1")
    all["answer"] = .int(1)
    all["client_at"] = .string("2026-11-24 10:00:0\(seq)+11:00")
    return AuditEntry(
      seq: seq, at: "2026-11-24 10:00:0\(seq)+11:00", kind: "nano", agent: nil, conversation: nil,
      microspace: nil, host: "air", prev: "p\(seq)", hash: "h\(seq)", fields: all)
  }

  @Test func aNanoAnswerReadsAsOneRow() throws {
    let rows = AuditTrailRows.rows([
      entry(1, "prompt", ["provider": .string("Anthropic"), "model": .string("m"), "mode": .string("chat"), "bytes": .int(5)]),
      entry(2, "answer", ["outcome": .string("failed"), "why": .string("timed out"), "bytes": .int(0), "ms": .int(12000)]),
    ])
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(AuditPresentation.title(row) == "Nanoagent · m answered")
    #expect(AuditPresentation.symbol(row).name == "iphone")
    #expect(AuditPresentation.symbol(row).isFailure)
    #expect(AuditPresentation.detail(row)?.hasPrefix("Failed: timed out") == true)
    #expect(row.nanoAnswer?.entries.map(AuditPresentation.nanoEntryTitle) == ["Prompt", "Answer"])
  }

  @Test func aNanoEntryIsTitledInWords() {
    #expect(AuditPresentation.nanoEntryTitle(entry(1, "tool-call", ["tool": .string("write_file")])) == "Tool call write_file")
    #expect(AuditPresentation.nanoEntryTitle(entry(2, "asked", [:])) == "Push question")
    #expect(AuditPresentation.nanoEntryTitle(entry(3, "ended", [:])) == "Push answered")
    #expect(AuditPresentation.nanoEntryTitle(entry(4, "shown", [:])) == "Notified")
    #expect(AuditPresentation.nanoEntryTitle(entry(5, "later", [:])) == "later")
  }

  @Test func onlyTheAppsOwnLaunchHasARecorder() {
    let own = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    #expect(NanoAgents.hasRecorder(defaults: .standard, environment: [:]))
    #expect(!NanoAgents.hasRecorder(defaults: own, environment: [:]), "a unit test's own defaults")
    #expect(!NanoAgents.hasRecorder(defaults: .standard, environment: ["FX_UI_TEST": "1"]), "a UI test")
    #expect(!NanoAgents.hasRecorder(defaults: .standard, environment: ["FX_DEMO": "standard"]), "the demo")
  }

  @Test func theNanoRefusalHasItsTitle() {
    #expect(
      AuditPresentation.refusalTitle(AuditRefusal(kind: .nano, detail: "x"))
        == "The Mac refused the phone agents' entries")
  }
}
