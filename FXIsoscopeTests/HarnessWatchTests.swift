import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsShared
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// One agent session watched through the harness, fed the wire's own JSON lines: the
/// catch-up and its replay, "show earlier", a reconnect's replay, live entries, gates
/// another watcher answered, refusals, and `$` lines the phone can't run.
@MainActor
struct HarnessWatchTests {
  /// What the watch sent as the session's input, and the refusal handler of each.
  final class Sent {
    var payloads: [String] = []
    var refusals: [@Sendable (String) -> Void] = []
    /// The requests about the session (`queue` is answered `queued`).
    let requests = Locked<[HarnessRequest]>([])
  }

  private static let stamp = "2026-11-07-101010+1100"

  private func watch() -> (HarnessAgentWatch, Sent) {
    let sent = Sent()
    let requests = sent.requests
    let calls = HarnessSessionCalls(
      queue: { session, text in
        requests.withLock { $0.append(.queue(session: session, text: text)) }
        return .success("q1")
      },
      unqueue: { session, id in
        requests.withLock { $0.append(.unqueue(session: session, id: id)) }
        return .success(())
      },
      pause: { session in
        requests.withLock { $0.append(.pause(session: session)) }
        return .success(())
      })
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { payload, refused in
      sent.payloads.append(payload)
      sent.refusals.append(refused)
    }
    watch.attached()
    return (watch, sent)
  }

  private func feed(_ watch: HarnessAgentWatch, _ lines: [String]) {
    for line in lines { watch.receive(.event(session: "s1", payload: line)) }
  }

  private static func user(_ seq: Int, _ text: String) -> String {
    #"{"kind":"user","seq":\#(seq),"at":"t","text":"\#(text)"}"#
  }

  private static func assistant(_ seq: Int, _ text: String) -> String {
    #"{"kind":"assistant","seq":\#(seq),"at":"t","text":"\#(text)","calls":0}"#
  }

  /// A late watcher's catch-up, as the harness sends it: the last values, then MICA's
  /// replay for this watcher (entries 5 and 6, with 4 before them), then the open gate.
  private static let catchUp = [
    #"{"type":"hello","protocol":2,"version":"1.70.0","features":["replay-requests","live-entries"]}"#,
    #"{"type":"provider-changed","name":"claude"}"#,
    #"{"type":"conversation-changed","id":"101010","stamp":"\#(stamp)"}"#,
    #"{"type":"cwd-changed","cwd":"docs"}"#,
    #"{"type":"title","activity":"idle"}"#,
    #"{"type":"history-begin","conversation":"\#(stamp)","reason":"request"}"#,
    #"{"type":"history","entry":\#(user(5, "five"))}"#,
    #"{"type":"history","entry":\#(assistant(6, "six"))}"#,
    #"{"type":"history-done","omitted":4}"#,
    #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#,
  ]

  private func caughtUp() -> (HarnessAgentWatch, Sent) {
    let (watch, sent) = watch()
    feed(watch, Self.catchUp)
    return (watch, sent)
  }

  // MARK: The catch-up

  @Test func theCatchUpDrawsTheReplayAndOpensThePrompt() {
    let (watch, _) = caughtUp()
    let t = watch.transcript
    #expect(
      t.entries.map(\.content) == [
        .status(MicaReplay.omittedNote(4)), .submission("five"), .answer("six"), .historyEnd,
      ])
    #expect(t.gate == .prompt)
    #expect(t.micaVersion == "1.70.0")
    #expect(t.provider == "claude")
    #expect(t.workingDirectory == "docs")
    #expect(t.contextPercent == 12)
    #expect(t.canLoadEarlier)
  }

  @Test func theRowsAreThePublishPathsRows() {
    let (watch, _) = caughtUp()
    let rows = TranscriptRows.rows(of: watch.transcript).map(RowShape.init)
    #expect(rows == [.init("line"), .init("human"), .init("answer"), .init("divider")])
  }

  @Test func showEarlierAsksBeforeTheOldestEntryAndPrependsWhatComes() throws {
    let (watch, sent) = caughtUp()
    #expect(watch.loadEarlier())
    let request = try #require(sent.payloads.last)
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
    #expect(object["type"] as? String == "replay-more")
    #expect(object["before"] as? Int == 5)
    #expect(object["conversation"] as? String == Self.stamp)
    #expect(!watch.loadEarlier(), "one at a time")
    feed(watch, [
      #"{"type":"history-begin","conversation":"\#(Self.stamp)","reason":"more"}"#,
      #"{"type":"history","entry":\#(Self.user(4, "four"))}"#,
      #"{"type":"history-done","omitted":3}"#,
    ])
    #expect(
      watch.transcript.entries.map(\.content) == [
        .status(MicaReplay.omittedNote(3)), .submission("four"), .submission("five"),
        .answer("six"), .historyEnd,
      ])
    #expect(watch.transcript.gate == .prompt, "a replay leaves the open gate alone")
  }

  @Test func aReconnectsReplayReplacesWhatWasShown() {
    let (watch, _) = caughtUp()
    feed(watch, [
      #"{"type":"history-begin","conversation":"\#(Self.stamp)","reason":"request"}"#,
      #"{"type":"history","entry":\#(Self.assistant(6, "six"))}"#,
      #"{"type":"history-done","omitted":5}"#,
    ])
    #expect(
      watch.transcript.entries.map(\.content) == [
        .status(MicaReplay.omittedNote(5)), .answer("six"), .historyEnd,
      ])
  }

  @Test func aNewerKindOfLineIsSkippedAndNonJSONShowsAsText() {
    let (watch, _) = watch()
    feed(watch, [#"{"type":"something-new"}"#, "plain words"])
    #expect(watch.transcript.entries.map(\.content) == [.stray("plain words")])
    watch.transcript.clear()
    watch.receive(.diagnostic(session: "s1", text: "a line of stderr"))
    #expect(watch.transcript.entries.map(\.content) == [.diagnostic("a line of stderr")])
  }

  // MARK: Acting

  @Test func aMessageIsSentAtThePromptAndDrawnFromItsEntryOnce() async throws {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("hello"))
    #expect(sent.payloads.last == MicaInput.line("hello").wireLine)
    #expect(watch.transcript.gate == nil)
    feed(watch, [
      #"{"type":"entry","entry":\#(Self.user(7, "hello"))}"#,
      #"{"type":"title","activity":"working"}"#,
    ])
    let submissions = watch.transcript.entries.filter { $0.content == .submission("hello") }
    #expect(submissions.count == 1, "live entries draw it; the phone doesn't echo it too")
    #expect(watch.submit("again"), "no gate open: it's queued for the next prompt")
    #expect(await eventually { sent.requests.current == [.queue(session: "s1", text: "again")] })
    #expect(sent.payloads.count == 1, "not sent as input")
  }

  @Test func anotherWatchersAnswerClosesTheApprovalHere() {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("go"))
    feed(watch, [#"{"type":"approve","command":"run-shell: ls","detail":"{}"}"#])
    #expect(watch.transcript.gate == .approve(command: "run-shell: ls", detail: "{}"))
    watch.receive(.gateResolved(session: "s1", gate: "approve"))
    #expect(watch.transcript.gate == nil)
    let count = sent.payloads.count
    #expect(!watch.decide("y"))
    #expect(sent.payloads.count == count, "nothing sent for a gate that's closed")
  }

  @Test func anApprovalIsAnsweredWithItsComment() {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("go"))
    feed(watch, [#"{"type":"approve","command":"run-shell: ls","detail":""}"#])
    #expect(watch.decide("y", comment: "fine"))
    #expect(sent.payloads.last == MicaInput.decision("y: fine").wireLine)
  }

  @Test func aMessageThatLostTheRaceIsQueued() async throws {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("mine"))
    let refused = try #require(sent.refusals.last)
    refused("the `prompt` gate was already answered")
    #expect(await eventually { sent.requests.current == [.queue(session: "s1", text: "mine")] })
    #expect(watch.transcript.returnedText == nil, "not back in the field")
  }

  @Test func aRefusedAnswerComesBackToSendAgain() async throws {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("go"))
    feed(watch, [#"{"type":"reply","request":"Which one?"}"#])
    #expect(watch.submit("the first"))
    let refused = try #require(sent.refusals.last)
    refused("the `reply` gate was already answered")
    #expect(await eventually { watch.transcript.returnedText?.text == "the first" })
    #expect(
      watch.transcript.entries.last?.content
        == .status("Not sent: the `reply` gate was already answered."))
    #expect(sent.requests.current.isEmpty, "an answer isn't queued as a message")
  }

  @Test func interruptStopsATurnButNotAtThePrompt() {
    let (watch, sent) = caughtUp()
    #expect(!watch.interrupt(), "at the prompt an interrupt would end the session")
    #expect(watch.submit("work"))
    #expect(watch.interrupt())
    #expect(sent.payloads.last == MicaInput.interrupt.wireLine)
  }

  // MARK: `$` lines

  @Test func aShellLineIsNeverSent() {
    let (watch, sent) = caughtUp()
    #expect(HarnessAgentWatch.isShellLine("  $ ls"))
    #expect(HarnessAgentWatch.isShellLine("$$git status"))
    #expect(!HarnessAgentWatch.isShellLine("costs $5"))
    #expect(!watch.submit("$ ls"))
    #expect(sent.payloads.isEmpty)
    #expect(watch.transcript.gate == .prompt)
  }

  @Test func aShellGateThatReachesThePhoneIsInterruptedOnce() {
    let (watch, sent) = caughtUp()
    #expect(watch.submit("go"))
    feed(watch, [#"{"type":"shell","command":"ls","shared":false,"cwd":"."}"#])
    #expect(sent.payloads.last == MicaInput.interrupt.wireLine)
    #expect(watch.transcript.entries.last?.content == .status(HarnessAgentWatch.noShellNote))
    let count = sent.payloads.count
    feed(watch, [#"{"type":"thinking-dot"}"#])
    #expect(sent.payloads.count == count, "the gate is still open, but already interrupted")
    watch.receive(.gateResolved(session: "s1", gate: "shell"))
    #expect(watch.transcript.gate == nil)
  }

  /// The gate checks run once per replay, after it is applied (045059's isos-1): a replay
  /// ending on a shell gate interrupts it once, even after an earlier gate was declined.
  @Test func aReplayEndingOnAShellGateIsInterruptedOnce() {
    let (watch, sent) = caughtUp()
    let shell = #"{"type":"shell","command":"ls","shared":false,"cwd":"."}"#
    #expect(watch.submit("go"))
    feed(watch, [shell])
    let interrupts = { sent.payloads.filter { $0 == MicaInput.interrupt.wireLine }.count }
    #expect(interrupts() == 1)
    feed(watch, [
      #"{"type":"history-begin","conversation":"\#(Self.stamp)","reason":"request"}"#,
      #"{"type":"history","entry":\#(Self.user(5, "five"))}"#,
    ])
    #expect(interrupts() == 1, "nothing applied while held")
    feed(watch, [shell])  // ends the hold
    #expect(interrupts() == 2, "the replay's gate is a new one")
    #expect(watch.transcript.entries.last?.content == .status(HarnessAgentWatch.noShellNote))
    #expect(
      watch.transcript.entries.filter { $0.content == .status(HarnessAgentWatch.noShellNote) }
        .count == 1)
  }

  // MARK: The reply as it streams (`answer-delta`, FXMacroscope v1.30.31)

  /// The watch caught up and working, its redraws run by hand (none are booked here:
  /// each delta below comes after the last draw).
  private func streaming() -> HarnessAgentWatch {
    let (watch, _) = caughtUp()
    var clock = 100.0
    watch.transcript.streamClock = {
      clock += 1
      return clock
    }
    watch.transcript.bookStreamFlush = { _, _ in }
    feed(watch, [
      #"{"type":"entry","entry":\#(Self.user(7, "go"))}"#,
      #"{"type":"title","activity":"working"}"#,
    ])
    return watch
  }

  @Test func aStreamingReplyGrowsThenItsAnswerReplacesIt() {
    let watch = streaming()
    let before = watch.transcript.entries.count
    feed(watch, [#"{"type":"answer-delta","text":"Half "}"#])
    #expect(watch.transcript.streamingText == "Half ")
    #expect(watch.transcript.entries.count == before, "a delta is never a row")
    feed(watch, [#"{"type":"answer-delta","text":"done."}"#])
    #expect(watch.transcript.streamingText == "Half done.")
    let rate = watch.transcript.streamingRate
    #expect(rate != nil, "measured once the run has some length")
    #expect(StreamingAnswer.rateLabel(rate ?? 0).hasSuffix(" tok/s"))
    feed(watch, [#"{"type":"answer","text":"Half done."}"#])
    #expect(watch.transcript.streamingText == nil)
    #expect(watch.transcript.streamingRate == nil)
    #expect(watch.transcript.entries.last?.content == .answer("Half done."))
    #expect(
      TranscriptRows.rows(of: watch.transcript).last.map(RowShape.init) == .init("answer"),
      "drawn as the rendered row")
  }

  @Test func aRunTheTurnLeavesOpenIsDropped() {
    let watch = streaming()
    feed(watch, [#"{"type":"answer-delta","text":"Interrupted mid"}"#])
    #expect(watch.transcript.streamingText != nil)
    feed(watch, [
      #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#
    ])
    #expect(watch.transcript.streamingText == nil)
    #expect(!watch.transcript.entries.contains { $0.content == .answer("Interrupted mid") })
  }

  @Test func aRunIsDroppedWhenTheSessionEnds() {
    let watch = streaming()
    feed(watch, [#"{"type":"answer-delta","text":"Cut off"}"#])
    watch.ended(HarnessExit(code: 1))
    #expect(watch.transcript.streamingText == nil)
  }

  @Test func theRateReadsAsTheMacs() {
    #expect(StreamingAnswer.rateLabel(41.6) == "≈ 42 tok/s")
    #expect(StreamingAnswer.rateLabel(0.2) == "≈ 0 tok/s")
  }

  // MARK: Ending

  @Test func theSessionEndsOnce() {
    let (watch, _) = caughtUp()
    watch.ended(nil)
    watch.ended(HarnessExit(code: 0))
    #expect(watch.hasEnded)
    #expect(!watch.transcript.isRunning)
    #expect(watch.transcript.entries.last?.content == .status("MICA was stopped."))
    #expect(!watch.submit("too late"))
  }

  @Test func aRefusedAttachSaysWhy() {
    let (watch, _) = watch()
    watch.attachFailed("no session s1")
    #expect(watch.problem == "no session s1")
    #expect(
      watch.transcript.entries.last?.content
        == .status("Couldn't watch this agent: no session s1."))
  }
}

/// A row's kind, for comparing rows without their ids.
private struct RowShape: Equatable {
  let kind: String
  init(_ kind: String) { self.kind = kind }
  init(_ row: TranscriptRow) {
    switch row.kind {
    case .human: kind = "human"
    case .answer: kind = "answer"
    case .line: kind = "line"
    case .shown: kind = "shown"
    case .divider: kind = "divider"
    }
  }
}
