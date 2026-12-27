import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Siri's second part: picking a session's latest reply from history pages, the spoken
/// summary, and the send path's choice between input and queue.
struct SiriReplyAndTellTests {
  private static func assistant(_ seq: Int, _ text: String) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: ["kind": "assistant", "seq": seq, "at": "2026-11-15T10:00:00+11:00", "text": text, "calls": 0])
    return String(decoding: data, as: UTF8.self)
  }

  private static func user(_ seq: Int, _ text: String) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: ["kind": "user", "seq": seq, "at": "2026-11-15T10:00:00+11:00", "text": text])
    return String(decoding: data, as: UTF8.self)
  }

  private static func page(_ entries: [String], before: String? = nil, more: Bool = false)
    -> BrowseResult<HarnessHistoryPage>
  {
    .success(HarnessHistoryPage(conversation: "c", entries: entries, before: before, more: more))
  }

  // MARK: Picking

  @Test func theNewestAssistantTextIsPicked() {
    let entries = [Self.assistant(1, "old"), Self.user(2, "q"), Self.assistant(3, "new"), Self.user(4, "q2")]
    #expect(LatestReply.newestText(in: entries) == "new")
  }

  @Test func anEmptyAssistantTextIsSkipped() {
    #expect(LatestReply.newestText(in: [Self.assistant(1, "kept"), Self.assistant(2, "  ")]) == "kept")
  }

  @Test func anEmptyConversationHasNoReply() async {
    let found = await LatestReply.find { _ in Self.page([]) }
    #expect(found == .none)
  }

  @Test func pagingBackFindsAnOlderReply() async {
    var asked: [String?] = []
    let found = await LatestReply.find { before in
      asked.append(before)
      return before == nil
        ? Self.page([Self.user(5, "q")], before: "p2", more: true)
        : Self.page([Self.assistant(2, "older")])
    }
    #expect(found == .reply("older"))
    #expect(asked == [nil, "p2"])
  }

  @Test func pagingStopsAfterThreePages() async {
    var asked = 0
    let found = await LatestReply.find { _ in
      asked += 1
      return Self.page([Self.user(1, "q")], before: "more", more: true)
    }
    #expect(found == .none)
    #expect(asked == LatestReply.maxPages)
  }

  @Test func aRefusedOrFailedPageIsAFailure() async {
    let refused = await LatestReply.find { _ in .refused(.notFound, message: "no such conversation") }
    #expect(refused == .failed("no such conversation"))
    let failed = await LatestReply.find { _ in .failed("The Mac didn't answer in time.") }
    #expect(failed == .failed("The Mac didn't answer in time."))
  }

  // MARK: Summarising

  @Test func theSummaryIsTheFirstTwoSentences() {
    let text = "Done. The build passes. Next I would tidy the docs."
    #expect(LatestReply.summary(of: text) == "Done. The build passes.")
  }

  @Test func markdownAndCodeAreStripped() {
    let text = "## Result\n\nI changed **`foo`** in [the file](https://x.y/z).\n\n```swift\nlet a = 1\n```\n\n- then more"
    #expect(LatestReply.summary(of: text) == "Result. I changed foo in the file.")
  }

  @Test func aLongFirstSentenceIsCutAtAWord() {
    let text = String(repeating: "word ", count: 100) + "end."
    let said = LatestReply.summary(of: text)
    #expect(said.count <= LatestReply.summaryLimit)
    #expect(said.hasSuffix("word…"))
  }

  @Test func twoSentencesAreCappedAtTheLimit() {
    let first = String(repeating: "a", count: 200) + "."
    let second = String(repeating: "b", count: 200) + "."
    #expect(LatestReply.summary(of: first + " " + second) == first)
  }

  @Test func onlyCodeSummarisesToNothing() {
    #expect(LatestReply.summary(of: "```\nlet a = 1\n```") == "")
  }

  // MARK: Sending

  @Test func aPromptTakesInput() {
    #expect(SessionMessage.route(gate: "prompt", status: .idle, text: "hi") == .input)
  }

  @Test func aWorkingSessionQueues() {
    #expect(SessionMessage.route(gate: nil, status: .working, text: "hi") == .queue)
  }

  @Test func anOpenQuestionOrApprovalRefuses() {
    for gate in ["approve", "reply", "shell"] {
      guard case .refused = SessionMessage.route(gate: gate, status: .waiting, text: "hi") else {
        Issue.record("\(gate) should refuse")
        continue
      }
    }
  }

  @Test func anEndedSessionRefuses() {
    #expect(SessionMessage.route(gate: nil, status: .exited, text: "hi") == .refused("That agent has stopped."))
  }

  @Test func aBlankOrShellLineRefuses() {
    guard case .refused = SessionMessage.route(gate: "prompt", status: .idle, text: "  ") else {
      Issue.record("blank should refuse")
      return
    }
    guard case .refused = SessionMessage.route(gate: "prompt", status: .idle, text: "$ ls") else {
      Issue.record("shell line should refuse")
      return
    }
  }

  @Test func theReadBackNamesTheSession() {
    #expect(TellSessionIntent.readBack("hello", to: "Release notes") == "Send 'hello' to Release notes?")
  }
}
