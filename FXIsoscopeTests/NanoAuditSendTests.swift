import Foundation
import MacroHarness
import MacsRemoteAPI
import NanoChat
import Testing

@testable import FXIsoscope

/// The send side of the nanoagents' audit record (isos-8): `HarnessConnection.sendNanoAudit`,
/// its answers and refusals through `HarnessAuditWatch.onNano`, a new client, and
/// `AppState.forget` taking a Mac's cursor out of the outbox, against a `FakeHarness`.
@MainActor
struct NanoAuditSendTests {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-nano-audit-send-\(UUID().uuidString)", isDirectory: true)

  private static let helloWithAudit =
    #"{"type":"hello","protocol":1,"version":"1.136.0","kinds":["agent","mover","terminal","audit"],"root":"/Users/me/fx-agents","client":1}"#

  private func outbox(onSkip: (@Sendable (String, NanoAuditEntry, String) -> Void)? = nil) -> NanoAuditOutbox {
    NanoAuditOutbox(file: directory.appendingPathComponent("outbox.json"), onSkip: onSkip)
  }

  private func entry(_ answer: Int) -> NanoAuditEntry {
    .shown(nano: "n1", answer: answer, bodyBytes: 10)
  }

  /// A harness that serves `audit` (as session s9) and takes every input.
  private func connection(_ fake: FakeHarness, outbox: NanoAuditOutbox) -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(1, resumed: false), Self.helloWithAudit],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      switch type {
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      case "start":
        return .init(
          status: 200,
          lines: [#"{"type":"started","req":"\#(req)","session":"s9","kind":"audit","location":"."}"#])
      case "input":
        return .init(status: 204)
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    let harness = HarnessConnection(
      pairing: Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now), token: "tok",
      session: fake.session, auditDirectory: nil)
    harness.nanoAudit = outbox
    return harness
  }

  /// The `audit-nano` frames the fake was sent, oldest first.
  private func frames(_ fake: FakeHarness) -> [NSDictionary] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == "input" }
      .compactMap { $0.object["payload"] as? NSDictionary }
      .filter { $0["type"] as? String == "audit-nano" }
  }

  private func seqs(_ frame: NSDictionary?) -> [Int] {
    ((frame?["entries"] as? [NSDictionary]) ?? []).compactMap { $0["client_seq"] as? Int }
  }

  private func chain(nanoSeq: Int?) -> String {
    let nano = nanoSeq.map { #","nano_seq":\#($0)"# } ?? ""
    return #"{"ok":true,"head":{"seq":5,"hash":"h5","at":"2026-11-24 07:00:00+08:00"},"breaks":[],"seen":5,"unseen":0\#(nano)}"#
  }

  private func deliver(_ harness: HarnessConnection, _ payload: String) {
    harness.handle(
      .message(HarnessMessage(line: #"{"type":"event","session":"s9","payload":\#(payload)}"#)!))
  }

  /// Connected, the audit session attached, nothing delivered yet.
  private func attached(_ fake: FakeHarness, _ outbox: NanoAuditOutbox) async -> HarnessConnection {
    let harness = connection(fake, outbox: outbox)
    harness.connect()
    #expect(await eventually { harness.auditWatch?.isAttached == true })
    return harness
  }

  /// A quiet wait, for a test that something is not sent.
  private func pause() async { try? await Task.sleep(for: .milliseconds(200)) }

  // MARK: When nothing goes

  @Test func nothingGoesToAHarnessWhoseChainHasNoNanoSeq() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    let start = fake.seen.first { FakeHarness.request($0.body).type == "start" }
    #expect(start?.body.contains(outbox.clientID) == true, "the attach names the phone's client_id")
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: nil))}"#)
    #expect(!harness.audit.offersNano)
    harness.sendNanoAudit()
    await pause()
    #expect(frames(fake).isEmpty, "a harness that doesn't take audit-nano is sent none")
    #expect(outbox.cursors.isEmpty)
    harness.suspend()
  }

  @Test func nothingGoesBeforeTheAuditSessionIsAttached() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = connection(fake, outbox: outbox)
    harness.sendNanoAudit()
    await pause()
    #expect(frames(fake).isEmpty)
    harness.suspend()
  }

  // MARK: Frames and answers

  @Test func anAttachWithNanoSeqAcknowledgesThenSendsOneFrameAtATime() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    outbox.record(entry(2))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    #expect(outbox.cursors[harness.macID] == 0, "the chain's nano_seq is acknowledged first")
    #expect(seqs(frames(fake).first) == [1, 2])
    #expect(frames(fake).first?["client_id"] as? String == outbox.clientID)
    // A new entry while the frame is out waits for its answer.
    outbox.record(entry(3))
    harness.sendNanoAudit()
    await pause()
    #expect(frames(fake).count == 1, "one frame in flight")
    // The answer moves the cursor and sends the next frame.
    deliver(harness, #"{"type":"audit-nano","chain":\#(chain(nanoSeq: 2))}"#)
    #expect(await eventually { frames(fake).count == 2 })
    #expect(seqs(frames(fake).last) == [3])
    #expect(outbox.cursors[harness.macID] == 2)
    #expect(outbox.entries.map(\.clientSeq) == [3], "what the Mac wrote leaves the queue")
    harness.suspend()
  }

  @Test func aRefusalThatWaitsSendsNothingMoreForAMinute() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    deliver(harness, #"{"type":"audit-error","kind":"nano","detail":"can't write the audit log: disk full"}"#)
    #expect(harness.audit.nanoRefusals == 1)
    await pause()
    #expect(frames(fake).count == 1, "nothing again until the wait is over")
    #expect(!outbox.hasEntries(for: harness.macID), "the Mac waits: the same cursor isn't acknowledged again")
    #expect(outbox.entries.map(\.clientSeq) == [1], "nothing is lost")
    harness.suspend()
  }

  @Test func aRefusalsWaitSurvivesANewRecordWithinTheMinute() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    deliver(harness, #"{"type":"audit-error","kind":"nano","detail":"can't write the audit log: disk full"}"#)
    await pause()
    // A record inside the minute sends again (`AppState.sendNanoAudit`): the wait holds.
    outbox.record(entry(2))
    harness.sendNanoAudit()
    await pause()
    #expect(frames(fake).count == 1, "the second send doesn't end the refusal's wait")
    #expect(outbox.entries.map(\.clientSeq) == [1, 2])
    harness.suspend()
  }

  @Test func aShapeRefusalOfTwoEntriesResendsOne() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    outbox.record(entry(2))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    #expect(seqs(frames(fake).first) == [1, 2])
    deliver(harness, #"{"type":"audit-error","kind":"nano","detail":"client_seq starts at 1"}"#)
    #expect(await eventually { frames(fake).count == 2 }, "a shape error resends at once, halved")
    #expect(seqs(frames(fake).last) == [1])
    #expect(outbox.skipped(for: harness.macID).isEmpty, "nothing skipped while the frame had two")
    harness.suspend()
  }

  @Test func aFrameTooLongIsAShapeRefusal() async {
    // scki 7.1.2: the two frame-wide errors are shape errors, which a shorter frame clears.
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    outbox.record(entry(2))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    deliver(harness, #"{"type":"audit-error","kind":"nano","detail":"an audit-nano carries at most 50 entries"}"#)
    #expect(await eventually { frames(fake).count == 2 }, "resent at once, halved, not after a minute")
    #expect(seqs(frames(fake).last) == [1])
    harness.suspend()
  }

  @Test func anAnswerThatDoesntMoveTheCursorSendsNothing() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    // A faulty harness answers without writing: the same frame isn't sent straight back.
    deliver(harness, #"{"type":"audit-nano","chain":\#(chain(nanoSeq: 0))}"#)
    await pause()
    #expect(frames(fake).count == 1, "no resend on an answer that moved nothing")
    // The next record sends it again.
    outbox.record(entry(2))
    harness.sendNanoAudit()
    #expect(await eventually { frames(fake).count == 2 })
    #expect(seqs(frames(fake).last) == [1, 2])
    harness.suspend()
  }

  @Test func aRefusalPassesItsDetailToTheOutbox() async {
    let fake = FakeHarness()
    let skipped = Locked<[String]>([])
    let outbox = outbox { _, entry, detail in skipped.withLock { $0.append("\(entry.clientSeq): \(detail)") } }
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    // A shape error on a frame of one: that entry is skipped for this Mac.
    deliver(harness, #"{"type":"audit-error","kind":"nano","detail":"client_seq starts at 1"}"#)
    #expect(outbox.skipped(for: harness.macID) == [1])
    #expect(skipped.current == ["1: client_seq starts at 1"])
    await pause()
    #expect(frames(fake).count == 1)
    harness.suspend()
  }

  @Test func aNewClientClearsTheFrameThatWasOut() async {
    let fake = FakeHarness()
    let outbox = outbox()
    outbox.record(entry(1))
    let harness = await attached(fake, outbox)
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 1 })
    // The harness forgot the phone (a new client): the frame's answer will never come.
    harness.handle(.stream(.opened(client: 2, resumed: false)))
    #expect(await eventually {
      fake.seen.filter { FakeHarness.request($0.body).type == "start" }.count == 2
        && harness.auditWatch?.isAttached == true
    })
    deliver(harness, #"{"type":"audit","chain":\#(chain(nanoSeq: 0))}"#)
    #expect(await eventually { frames(fake).count == 2 }, "the same entries go again")
    #expect(seqs(frames(fake).last) == [1])
    harness.suspend()
  }

  // MARK: Forgetting a Mac

  @Test func forgettingAMacsLastWindowTakesItsCursorOut() async {
    let fake = FakeHarness()
    fake.reply = { _ in .init(status: 200, lines: [#"{"type":"sessions","req":"list","sessions":[]}"#]) }
    let recorder = NanoAuditRecorder(directory: directory.appendingPathComponent("audit"))
    let agents = NanoAgents(
      store: NanoStore(directory: directory.appendingPathComponent("nano")), keys: MemoryNanoKeys(),
      defaults: nil, audit: recorder)
    let state = AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      harnessSession: fake.session, probe: { _ in .harness }, demo: nil, nano: agents)
    let base = fake.baseURL.absoluteString
    let first = state.pairHarness(PairingLink(string: base + "?t=tok")!)
    let second = state.pairHarness(
      PairingLink(string: base.replacingOccurrences(of: ":8123", with: ":8124") + "?t=tok")!)
    #expect(first.macID == second.macID, "two windows of one Mac")
    #expect(first.nanoAudit === recorder.outbox)
    recorder.outbox.acknowledge(pairing: first.macID, nanoSeq: 0)
    state.forget(first)
    #expect(recorder.outbox.cursors[second.macID] == 0, "the Mac's other window keeps it")
    state.forget(second)
    #expect(recorder.outbox.cursors[second.macID] == nil)
  }
}
