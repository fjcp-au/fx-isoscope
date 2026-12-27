import Foundation
import MacsRemoteAPI
import MacsShared
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// What a long-press Copy takes: the row pressed, or the block of an answer pressed, never
/// the whole transcript. The Mac's `TranscriptCopyTextTests` (FXMacroscope 1.161.0), on the
/// phone's port, so the two copy the same text.
@MainActor
struct TranscriptCopyTextTests {
  private let transcript = MicaTranscript()

  private func blocks(_ markdown: String) -> [MarkdownBlock] { MarkdownBlocks.parse(markdown) }

  private func only(_ markdown: String) throws -> MarkdownBlock {
    let parsed = blocks(markdown)
    #expect(parsed.count == 1)
    return try #require(parsed.first)
  }

  // MARK: Rows

  @Test func anAnswersRowCopyIsItsMarkdownAsSaved() {
    let markdown = "A paragraph with `code`.\n\n- one\n- two"
    #expect(TranscriptCopyText.row(.answer(markdown), in: transcript) == markdown)
  }

  @Test func aToolRowsCopyIsTheCallAndTheOutputItHolds() {
    let quiet = MicaTranscript.Content.tool(
      name: "mcp__mica__read-file", args: "a.swift", attention: .plain, log: [])
    #expect(TranscriptCopyText.row(quiet, in: transcript) == "⏺ read-file a.swift", "the bare name, as the row")
    let loud = MicaTranscript.Content.tool(name: "read-file", args: "a.swift", attention: .plain, log: ["42 lines"])
    #expect(TranscriptCopyText.row(loud, in: transcript) == "⏺ read-file a.swift\n42 lines")
  }

  /// The arguments MICA sent say more than the headline: Copy has them, as the opened row.
  @Test func aToolRowsCopyHasTheFullArgumentsTheOpenedRowShows() {
    let arguments: [String: MicaJSONValue] = [
      "path": .string("notes.txt"), "content": .string("the whole content\nof the file"),
    ]
    let text = TranscriptCopyText.tool(name: "write-file", args: "notes.txt", arguments: arguments, log: [])
    let body = TranscriptCopyText.toolBody(name: "write-file", args: "notes.txt", arguments: arguments)
    #expect(!body.isEmpty, "the opened row has body lines for these arguments")
    #expect(text == (["⏺ write-file notes.txt"] + body.map(\.text)).joined(separator: "\n"))
    #expect(text.contains("the whole content"), "the content is in the copy: \(text)")
    #expect(text.contains("of the file"))
  }

  /// With no full arguments, a fetch's body is its whole URL, as the phone's row shows it.
  @Test func aFetchsCopyHasItsWholeURL() {
    let url = "https://developer.apple.com/documentation/swiftui/view/scrolldismisseskeyboard(_:)?language=swift"
    let text = TranscriptCopyText.tool(name: "FETCH", args: url, arguments: nil, log: [])
    #expect(text.contains("\n" + url), "the whole URL under the cut headline: \(text)")
  }

  @Test func aShellRowsCopyIsTheCommandItsOutputAndAFailingExit() {
    let ran = MicaTranscript.Content.shell(command: "ls", shared: false, output: "a\nb\n", code: 2)
    #expect(TranscriptCopyText.row(ran, in: transcript) == "$ ls\na\nb\n[exit code 2]")
  }

  /// A shown card's Copy Output is its text alone, without its label, as the Mac's (item 084235).
  @Test func aShownCardsCopyIsItsTextAlone() {
    let shown = MicaTranscript.Content.shown(label: "Output of ls", ShownText(format: .text, text: "a\nb\n"))
    #expect(TranscriptCopyText.row(shown, in: transcript) == "a\nb\n")
  }

  @Test func aNoticesCopyIsItsText() {
    #expect(TranscriptCopyText.row(.status("the process ended"), in: transcript) == "the process ended")
    #expect(TranscriptCopyText.row(.historyEnd, in: transcript).isEmpty, "the divider is not text")
  }

  @Test func theRowItemNamesItsKindNeverBareCopy() {
    func title(_ kind: TranscriptRow.Kind, id: String = "3") -> String {
      TranscriptCopyText.rowTitle(TranscriptRow(id: id, entry: 3, kind: kind))
    }
    func line(_ label: String) -> TranscriptRow.Kind {
      .line(TranscriptLine(label: label, detail: "x"))
    }
    #expect(title(.answer("x")) == "Copy Answer")
    #expect(title(.human("x", context: nil)) == "Copy Message")
    #expect(title(line("approval")) == "Copy Decision")
    #expect(title(line("read")) == "Copy Tool Call")
    #expect(title(line("shell")) == "Copy Command")
    #expect(title(line("read"), id: "3.network") == "Copy Notice", "a call's network line")
    #expect(title(.divider("attached 12:29")) == "Copy Notice")
    #expect(title(.shown(label: "Output of ls", ShownText(text: "a"))) == "Copy Output")
    for notice in ["note", "context", "stderr", "compacted", "network", "blocked"] {
      #expect(title(line(notice)) == "Copy Notice", "\(notice)")
    }
  }

  /// Show Call Details (utools-isos-2) is on a tool call's own line only.
  @Test func onlyAToolCallsLineOffersItsDetails() {
    func offers(_ kind: TranscriptRow.Kind, id: String = "3", entry: Int? = 3) -> Bool {
      TranscriptCopyText.offersCallDetails(TranscriptRow(id: id, entry: entry, kind: kind))
    }
    func line(_ label: String) -> TranscriptRow.Kind {
      .line(TranscriptLine(label: label, detail: "x"))
    }
    #expect(offers(line("read")))
    #expect(offers(line("web-search")))
    #expect(!offers(line("read"), id: "3.network"), "a call's network line")
    #expect(!offers(line("read"), entry: nil), "no entry, no call")
    for other in ["approval", "shell", "note", "context", "stderr", "compacted", "network", "blocked"] {
      #expect(!offers(line(other)), "\(other)")
    }
    #expect(!offers(.answer("x")))
    #expect(!offers(.human("x", context: nil)))
    #expect(!offers(.shown(label: "Output of ls", ShownText(text: "a"))), "a shown card is not the call")
  }

  /// The title is scopekit's, shared with the Mac (arch backlog 20261129012430): the hover
  /// only when it says more than the time, and a turn's usage line without its end time when
  /// that is the row's own second.
  @Test func theMenuTitleAddsTheHoverOnlyWhenItSaysMoreThanTheTime() throws {
    let zone = try #require(TimeZone(identifier: "Australia/Sydney"))
    let at = Date(timeIntervalSince1970: 1_795_000_000)
    let time = TurnUsage.menuStamp(at, in: zone)
    let stamp = TurnUsage.stamp(at, in: zone)
    #expect(TurnUsage.menuTitle(at: at, hover: stamp, in: zone) == time)
    #expect(TurnUsage.menuTitle(at: at, hover: nil, in: zone) == time)
    #expect(
      TurnUsage.menuTitle(at: at, hover: "12k in, 300 out · \(stamp)", in: zone)
        == time + "\n12k in, 300 out", "the end time is said once")
    #expect(
      TurnUsage.menuTitle(at: at, hover: "12k in, 300 out", in: zone)
        == time + "\n12k in, 300 out")
    #expect(TurnUsage.menuTitle(at: nil, hover: "usage", in: zone) == "usage")
    #expect(TurnUsage.menuTitle(at: nil, hover: nil, in: zone) == nil)
  }

  // MARK: The Mac's markdown, parsed for the phone

  /// The transcript's parser (scopekit's, the Mac's) gives the phone the Mac's task
  /// items, strikethrough and bare web addresses, as links.
  @Test func anAnswersTaskItemsStrikethroughAndBareLinksAreTheMacs() throws {
    let list = try only("- [x] done\n- [ ] to do")
    guard case .bulletList(let items) = list.kind else {
      Issue.record("not a list: \(list.kind)")
      return
    }
    #expect(items.map(\.task) == [.done, .open])
    #expect(TranscriptCopyText.block(list).contains("[x] done"))

    let struck = try only("It was ~~old~~ new.")
    guard case .paragraph(let runs) = struck.kind else {
      Issue.record("not a paragraph: \(struck.kind)")
      return
    }
    #expect(runs.contains { $0.strikethrough && $0.text == "old" })

    let bare = try only("See https://example.com/a?b=1 for it.")
    #expect(TranscriptCopyText.links(bare) == ["https://example.com/a?b=1"])
  }

  // MARK: Blocks

  @Test func aParagraphIsItsWordsWithNoMarks() throws {
    let block = try only("A paragraph with `inline code`, **bold** and a [link](https://example.com).")
    #expect(TranscriptCopyText.blockTitle(block) == "Copy Paragraph")
    #expect(TranscriptCopyText.block(block) == "A paragraph with inline code, bold and a link.")
  }

  @Test func aHeadingAndAQuoteAreTheirWords() throws {
    let heading = try only("## The heading")
    #expect(TranscriptCopyText.blockTitle(heading) == "Copy Heading")
    #expect(TranscriptCopyText.block(heading) == "The heading")
    let quote = try only("> quoted words")
    #expect(TranscriptCopyText.blockTitle(quote) == "Copy Quote")
    #expect(TranscriptCopyText.block(quote) == "quoted words")
  }

  @Test func aCodeBlockIsItsCodeWithNoFence() throws {
    let block = try only("```swift\nlet a = 1\nlet b = 2\n```")
    #expect(TranscriptCopyText.blockTitle(block) == "Copy Code")
    #expect(TranscriptCopyText.block(block) == "let a = 1\nlet b = 2")
  }

  @Test func aListKeepsItsMarkersAndNesting() throws {
    let bullets = try only("- one\n- two\n  - under two\n- three")
    #expect(TranscriptCopyText.blockTitle(bullets) == "Copy List")
    #expect(TranscriptCopyText.block(bullets) == "- one\n- two\n  - under two\n- three")
    let numbers = try only("1. first\n2. second")
    #expect(TranscriptCopyText.block(numbers) == "1. first\n2. second")
    let tasks = try only("- [x] done\n- [ ] to do")
    #expect(TranscriptCopyText.block(tasks) == "- [x] done\n- [ ] to do")
    // scki 6.25.0's states copy as their marks; `[~]` and `[>]` as `[-]` and `[/]`.
    let states = try only("- [-] cancelled\n- [~] dropped\n- [/] going\n- [>] started")
    #expect(TranscriptCopyText.block(states) == "- [-] cancelled\n- [-] dropped\n- [/] going\n- [/] started")
    let numbered = try only("1. [/] going\n2. [x] done")
    #expect(TranscriptCopyText.block(numbered) == "1. [/] going\n2. [x] done")
  }

  @Test func aTableIsAPipeTable() throws {
    let block = try only("| a | b |\n| --- | --- |\n| 1 | x\\|y |")
    #expect(TranscriptCopyText.blockTitle(block) == "Copy Table")
    #expect(TranscriptCopyText.block(block) == "| a | b |\n| --- | --- |\n| 1 | x\\|y |")
  }

  @Test func eachBlockOfAnAnswerCopiesOnlyItself() {
    let parsed = blocks("First paragraph.\n\n- a point\n\nLast paragraph.")
    #expect(parsed.map(TranscriptCopyText.block) == ["First paragraph.", "- a point", "Last paragraph."])
  }

  // MARK: Links

  @Test func aBlocksLinksAreEachOfItsLinksOnceInOrder() throws {
    let paragraph = try only("See [a](docs/a.md), [b](https://example.com) and [a again](docs/a.md).")
    #expect(TranscriptCopyText.links(paragraph) == ["docs/a.md", "https://example.com"])
    let list = try only("- [one](one.md)\n  - [two](two.md)")
    #expect(TranscriptCopyText.links(list) == ["one.md", "two.md"])
    let table = try only("| a |\n| --- |\n| [c](c.md) |")
    #expect(TranscriptCopyText.links(table) == ["c.md"])
    #expect(TranscriptCopyText.links(try only("no links here")).isEmpty)
    #expect(TranscriptCopyText.links(try only("```\n[x](y.md)\n```")).isEmpty, "code is not linked")
  }

  @Test func aRuleHasNoCopyOfItsOwn() {
    let rule = MarkdownBlock(kind: .rule)
    #expect(TranscriptCopyText.blockTitle(rule) == nil)
    #expect(TranscriptCopyText.block(rule).isEmpty)
  }

  // MARK: The row's time (arch backlog 20261125131707)

  /// The menu's title is the row's date and time, to the second, with the weekday, in the
  /// phone's time zone, as the Mac's menu shows it; a row with none has none.
  @Test func theMenusTitleIsTheRowsDateAndTime() throws {
    let at = try #require(TurnUsage.date(fromRecordTime: "2026-11-26T08:00:05+08:00"))
    let zone = try #require(TimeZone(identifier: "Australia/Sydney"))
    #expect(TurnUsage.menuTitle(at: at, hover: nil, in: zone) == "2026-11-26 11:00:05+11:00 (Thu)")
    #expect(TurnUsage.menuTitle(at: nil, hover: nil) == nil)
  }

  /// A transcript replayed after a restart has its rows' times, as a live one does: the
  /// record entry's `at` (scopekit 7.2.0); the replay's end line (the `attached` divider,
  /// scopekit 7.3.0) has the time it was heard.
  @Test func aReplayedRowHasItsRecordTime() throws {
    let t = MicaTranscript()
    t.started()
    t.apply(.message(.historyBegin(conversation: "c", reason: .start)))
    t.apply(.message(.history(MicaRecordEntry(seq: 1, at: "2026-11-26T08:00:00+08:00", body: .user(text: "go")))))
    t.apply(.message(.history(MicaRecordEntry(seq: 2, at: "2026-11-26T08:00:05+08:00", body: .assistant(text: "ok", calls: 0)))))
    t.apply(.message(.historyDone(omitted: 0)))
    let times = MicaTranscript.rowTimes(t.entries)
    let user = try #require(t.entries.first { $0.content == .submission("go") })
    let answer = try #require(t.entries.first { $0.content == .answer("ok") })
    #expect(times[user.id] == TurnUsage.date(fromRecordTime: "2026-11-26T08:00:00+08:00"))
    #expect(times[answer.id] == TurnUsage.date(fromRecordTime: "2026-11-26T08:00:05+08:00"))
    let end = try #require(t.entries.first { $0.content == .historyEnd })
    #expect(times[end.id] != nil, "the attached divider has its time")
  }
}
