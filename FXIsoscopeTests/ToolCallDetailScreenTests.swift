import Foundation
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The detail screen's words (item 131708): the heading line, the call's status, and what
/// stands in for no output; and which call it shows (utools-isos-2).
@MainActor
struct ToolCallDetailScreenTests {
  private func call(running: Bool = false, ok: Bool? = true, summary: String = "", output: String = "")
    -> CallDetail
  {
    CallDetail(
      entryID: 1, name: "run-shell", args: "git status", running: running, ok: ok, summary: summary,
      output: output)
  }

  @Test func theHeadingNamesTheToolWhereItRanAndHowItEnded() {
    #expect(
      ToolCallDetailScreen.heading(call(summary: "exit code 0"), sandboxed: true)
        == "run-shell · Sandboxed · Done · exit code 0")
    #expect(ToolCallDetailScreen.heading(call(ok: false), sandboxed: false) == "run-shell · Unsandboxed · Failed")
    #expect(ToolCallDetailScreen.heading(call(), sandboxed: nil) == "run-shell · Done", "no word when unsaid")
  }

  @Test func theTitleIsTheToolName() {
    var c = call()
    c.name = "RUN SHELL"
    #expect(ToolCallDetailScreen.title(c) == "run-shell")
  }

  @Test func aMessageScreenHasTheEditorContextCardOnlyWhenThereIsContext() {
    #expect(TextDetailScreen.messageCards(text: "hi", context: nil).map(\.heading) == ["Message"])
    #expect(TextDetailScreen.messageCards(text: "hi", context: "").map(\.heading) == ["Message"])
    let cards = TextDetailScreen.messageCards(text: "hi", context: "a.swift:3")
    #expect(cards.map(\.heading) == ["Message", "Editor context"])
    #expect(cards[1].text == "a.swift:3")
  }

  @Test func theStatusIsRunningDoneFailedOrNoResult() {
    #expect(ToolCallDetailScreen.status(call(running: true, ok: nil)) == "Running")
    #expect(ToolCallDetailScreen.status(call(ok: true)) == "Done")
    #expect(ToolCallDetailScreen.status(call(ok: false)) == "Failed")
    #expect(ToolCallDetailScreen.status(call(ok: nil)) == "No result", "a replay cut short")
  }

  @Test func noOutputSaysSo() {
    #expect(ToolCallDetailScreen.output(call(output: "M a.swift")) == "M a.swift")
    #expect(ToolCallDetailScreen.output(call(running: true, ok: nil)) == "No output yet.")
    #expect(ToolCallDetailScreen.output(call()) == "No output.")
  }

  /// The demo's Release notes agent replays an `edit-file` call and its result: the latest
  /// call carries both its arguments and its output (what the UI test reads).
  @MainActor @Test func aReplayedResultReachesTheLatestCall() throws {
    let transcript = MicaTranscript()
    transcript.started()
    transcript.apply(.message(.historyBegin(conversation: "c", reason: .start)))
    transcript.apply(
      .message(
        .history(
          MicaRecordEntry(
            seq: 1, at: "2026-11-11T09:41:00+11:00",
            body: .toolCall(callID: "c1", tool: "edit-file", arguments: ["path": .string("docs/a.md")])))))
    transcript.apply(
      .message(
        .history(
          MicaRecordEntry(
            seq: 2, at: "2026-11-11T09:41:01+11:00",
            body: .toolResult(callID: "c1", tool: "edit-file", ok: true, content: "edited docs/a.md", attachments: [])))))
    transcript.apply(.message(.historyDone(omitted: 0)))
    let latest = try #require(transcript.latestCall)
    #expect(latest.argumentLines == ["path: docs/a.md"])
    #expect(latest.output == "edited docs/a.md")
    #expect(latest.ok == true)
  }

  /// A transcript replaying two finished calls, entries 1 and 3.
  private func twoCalls() -> MicaTranscript {
    let transcript = MicaTranscript()
    transcript.started()
    transcript.apply(.message(.historyBegin(conversation: "c", reason: .start)))
    let tool = "web-search"
    for (seq, query) in [(1, "semver"), (3, "swift")] {
      transcript.apply(
        .message(
          .history(
            MicaRecordEntry(
              seq: seq, at: "2026-11-11T09:41:00+11:00",
              body: .toolCall(callID: "c\(seq)", tool: tool, arguments: ["query": .string(query)])))))
      transcript.apply(
        .message(
          .history(
            MicaRecordEntry(
              seq: seq + 1, at: "2026-11-11T09:41:01+11:00",
              body: .toolResult(callID: "c\(seq)", tool: tool, ok: true, content: query, attachments: [])))))
    }
    transcript.apply(.message(.historyDone(omitted: 0)))
    return transcript
  }

  /// utools-isos-2: a tapped line pins the screen to its call; Follow (nil) shows the latest,
  /// and so does a pinned entry that is no longer a call.
  @Test func thePinnedCallIsShownElseTheLatest() throws {
    let transcript = twoCalls()
    let calls = transcript.entries.filter { if case .tool = $0.content { true } else { false } }
    try #require(calls.count == 2)
    #expect(ToolCallDetailScreen.shown(transcript, pinned: calls[0].id)?.output == "semver", "pinned")
    #expect(ToolCallDetailScreen.shown(transcript, pinned: nil)?.output == "swift", "following")
    #expect(ToolCallDetailScreen.shown(transcript, pinned: -1)?.output == "swift", "no such call")
  }

  /// Follow shows only while the pinned call is still there: a trimmed one already follows.
  @Test func followIsOfferedOnlyForAPinnedCallStillThere() throws {
    let transcript = twoCalls()
    let calls = transcript.entries.filter { if case .tool = $0.content { true } else { false } }
    try #require(calls.count == 2)
    #expect(ToolCallDetailScreen.isPinned(transcript, pinned: calls[0].id), "pinned")
    #expect(!ToolCallDetailScreen.isPinned(transcript, pinned: nil), "following")
    #expect(!ToolCallDetailScreen.isPinned(transcript, pinned: -1), "trimmed away")
  }
}
