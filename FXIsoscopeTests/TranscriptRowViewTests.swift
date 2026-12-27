import Foundation
import MacsShared
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The phone's drawing of scopekit's `TranscriptRow`s (1.153.0, UX wave 4): lines run
/// together in blocks, a line fits the width in characters, and its parts carry the Mac's
/// two tones, red only for a problem or a failure.
struct TranscriptRowViewTests {
  private func line(_ id: String, entry: Int? = 1, _ label: String = "read") -> TranscriptRow {
    TranscriptRow(id: id, entry: entry, kind: .line(TranscriptLine(label: label, detail: "x")))
  }

  @Test func consecutiveLinesAreOneBlockAndEveryOtherRowStandsAlone() {
    let rows = [
      TranscriptRow(id: "1", entry: 1, kind: .human("hi", context: nil)),
      line("2"), line("2.network"), line("3"),
      TranscriptRow(id: "4", entry: 4, kind: .answer("done")),
      line("5"),
      TranscriptRow(id: "6", entry: 6, kind: .divider("attached 09:12")),
    ]
    let groups = TranscriptRowGroup.groups(rows)
    #expect(groups.map { $0.rows.map(\.id) } == [["1"], ["2", "2.network", "3"], ["4"], ["5"], ["6"]])
    #expect(groups.map(\.id) == ["1", "2", "4", "5", "6"], "a block is known by its first row")
    #expect(TranscriptRowGroup.groups([]).isEmpty)
  }

  /// Scroll position memory and Show in Transcript find an entry's block: the one holding it,
  /// else the last starting before it, else the first.
  @Test func anEntryIsFoundInItsBlockOrTheNearestBefore() {
    let groups = TranscriptRowGroup.groups([
      TranscriptRow(id: "1", entry: 1, kind: .human("hi", context: nil)),
      line("2", entry: 2), line("2.network", entry: 2), line("3", entry: 3),
      TranscriptRow(id: "6", entry: 6, kind: .answer("done")),
    ])
    #expect(TranscriptRowGroup.id(showing: 3, in: groups) == "2", "inside a block of lines")
    #expect(TranscriptRowGroup.id(showing: 6, in: groups) == "6")
    #expect(TranscriptRowGroup.id(showing: 5, in: groups) == "2", "no row: the block before")
    #expect(TranscriptRowGroup.id(showing: 0, in: groups) == "1", "before them all: the first")
    #expect(TranscriptRowGroup.id(showing: 1, in: []) == nil)
    #expect(TranscriptRowGroup.entry(ofID: "12.network") == 12)
    #expect(TranscriptRowGroup.entry(ofID: "7") == 7)
    #expect(TranscriptRowGroup.entry(ofID: "day") == nil)
  }

  @Test func onlyACallsSuffixedLineIsAnExtraLine() {
    #expect(!line("12", entry: 12).isExtraLine)
    #expect(line("12.network", entry: 12).isExtraLine)
    #expect(!line("12.day", entry: nil).isExtraLine, "no entry, nothing to copy of it")
    #expect(line("12").line?.label == "read")
    #expect(TranscriptRow(id: "1", entry: 1, kind: .answer("a")).line == nil)
  }

  @Test func aCallsMarkFollowsItsState() {
    func call(running: Bool, ok: Bool?) -> CallDetail {
      CallDetail(entryID: 1, name: "RUN SHELL", args: "x", running: running, ok: ok)
    }
    typealias Mark = TranscriptLook.ResultMark
    #expect(Mark.of(failed: false, call: call(running: true, ok: nil)) == .running)
    #expect(Mark.of(failed: false, call: call(running: false, ok: true)) == .ok)
    #expect(Mark.of(failed: false, call: call(running: false, ok: false)) == .failed)
    #expect(Mark.of(failed: true, call: nil) == .failed, "the line's own failure")
    #expect(Mark.of(failed: false, call: nil) == nil, "no call, no mark")
  }

  @Test func theAgentsTextLinesAre18PointsApartAtTheMacsSize() {
    #expect(abs(TranscriptLook.lineSpacingExtra(bodySize: 13) + 13 * 1.19 - 18) < 0.01)
    #expect(TranscriptLook.lineSpacingExtra(bodySize: 26) == TranscriptLook.lineSpacingExtra(bodySize: 13) * 2)
  }

  /// A tap on a shell call's line goes to its shell: `run-shell`, and since fx-scopekit
  /// 7.3.2 `shell-wait` and `shell-interrupt` too (the tap needs the line's `goToShell` and
  /// the transcript's run for its entry, as `HarnessAgentScreen.tap(on:)` checks).
  @MainActor
  @Test(arguments: ["RUN SHELL", "SHELL WAIT", "SHELL INTERRUPT"])
  func aShellCallsLineLeadsToItsShell(tool: String) throws {
    let t = MicaTranscript()
    t.started()
    t.apply(.message(.toolBanner(name: tool, args: "2", attention: .plain, call: "toolu_W")))
    t.apply(shell: .command(shell: "2", id: "h7", command: "sleep 9", origin: .agent, call: "toolu_W"))
    let row = try #require(TranscriptRows.rows(of: t).first { $0.line != nil })
    #expect(row.line?.action == .goToShell(shell: "2", run: "h7"))
    let entry = try #require(row.entry)
    #expect(t.shellRun(forEntry: entry)?.id == "h7")
  }

}
