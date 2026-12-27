import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// isos-9: a scratch note's title (its first line, else its time), the Notes row's order (as
/// FXMacroscope's `ScratchNotesTests`, whose rules `ScratchNotes` copies), and where the
/// notes and the sessions on them are listed.
@MainActor
struct ScratchNotesTests {
  // MARK: The rules, as the Mac's

  @Test func theTitleIsTheFirstLineThatIsNotBlank() {
    #expect(ScratchNotes.title(firstLineOf: "\n  \n  Shopping list  \nmilk") == "Shopping list")
  }

  @Test func aHeadingsHashesAreStripped() {
    #expect(ScratchNotes.title(firstLineOf: "## Plan for Friday\n") == "Plan for Friday")
    #expect(ScratchNotes.title(firstLineOf: "#\n# Real title") == "Real title")
    #expect(ScratchNotes.title(firstLineOf: "#tag and more") == "#tag and more", "not a heading")
    #expect(ScratchNotes.title(firstLineOf: "###\tTabbed") == "Tabbed")
  }

  @Test func aBlankNoteHasNoTitle() {
    #expect(ScratchNotes.title(firstLineOf: "") == nil)
    #expect(ScratchNotes.title(firstLineOf: " \n\t\n#  \n") == nil)
  }

  @Test func aLongLineIsCutWithAnEllipsis() {
    let line = String(repeating: "a", count: 70)
    #expect(ScratchNotes.title(firstLineOf: line) == String(repeating: "a", count: ScratchNotes.titleLimit) + "…")
    let exact = String(repeating: "b", count: ScratchNotes.titleLimit)
    #expect(ScratchNotes.title(firstLineOf: exact) == exact)
  }

  @Test func aNotesNameGivesItsTime() throws {
    let when = try #require(ScratchNotes.date(ofName: "2026-11-27-104512+0800.md"))
    #expect(when == Date(timeIntervalSince1970: 1_795_747_512))
    #expect(ScratchNotes.date(ofName: "2026-11-27-104512+0800-2.md") == when)
    #expect(ScratchNotes.date(ofName: "groceries.md") == nil)
    #expect(ScratchNotes.date(ofName: "2026-11-27-104512+0800-x.md") == nil)
    #expect(ScratchNotes.date(ofName: "2026-11-27-104512+0800-.md") == nil)
  }

  @Test func theTimeTitleIsDayMonthAndTime() throws {
    let when = Date(timeIntervalSince1970: 1_795_747_512)
    let plusEight = try #require(TimeZone(identifier: "Asia/Singapore"))
    #expect(ScratchNotes.timeTitle(when, timeZone: plusEight) == "27 Nov 10:45")
  }

  @Test func aRowIsTitledByItsFirstLineElseItsTimeElseItsName() throws {
    let plusEight = try #require(TimeZone(identifier: "Asia/Singapore"))
    let name = "2026-11-27-104512+0800.md"
    #expect(ScratchNotes.rowTitle(name: name, firstLine: "Plan", timeZone: plusEight) == "Plan")
    #expect(ScratchNotes.rowTitle(name: name, firstLine: nil, timeZone: plusEight) == "27 Nov 10:45")
    #expect(ScratchNotes.rowTitle(name: "groceries.md", firstLine: nil, timeZone: plusEight) == "groceries.md")
  }

  @Test func notesAreNewestFirstARenamedOneByItsDate() {
    let renamed = ScratchNotes.Listed(name: "groceries.md", created: Date(timeIntervalSince1970: 1_795_747_600))
    let first = ScratchNotes.Listed(name: "2026-11-27-104512+0800.md", created: nil)
    let second = ScratchNotes.Listed(name: "2026-11-27-104512+0800-2.md", created: nil)
    let undated = ScratchNotes.Listed(name: "odd.md", created: nil)
    let older = ScratchNotes.Listed(name: "2026-11-26-090000+0800.md", created: nil)
    let ordered = ScratchNotes.ordered([older, undated, first, renamed, second]).map(\.name)
    #expect(
      ordered == [
        "groceries.md", "2026-11-27-104512+0800-2.md", "2026-11-27-104512+0800.md",
        "2026-11-26-090000+0800.md", "odd.md",
      ])
  }

  @Test func aRenamedNoteIsDatedByListDirsModified() {
    let listed = ScratchNotes.Listed(name: "groceries.md", modified: "2026-11-27T10:46:40+08:00")
    #expect(listed.made == Date(timeIntervalSince1970: 1_795_747_600))
    #expect(ScratchNotes.Listed(name: "odd.md", modified: "").made == nil)
    let named = ScratchNotes.Listed(name: "2026-11-27-104512+0800.md", modified: "2026-11-28T00:00:00Z")
    #expect(named.made == Date(timeIntervalSince1970: 1_795_747_512), "the name's time wins")
  }

  @Test func onlyAFileDirectlyInTheNotesFolderIsANote() {
    #expect(ScratchNotes.isNote(path: "notes/a.md"))
    #expect(!ScratchNotes.isNote(path: "notes/sub/a.md"))
    #expect(!ScratchNotes.isNote(path: "notes"))
    #expect(!ScratchNotes.isNote(path: "notesy/a.md"))
    #expect(!ScratchNotes.isNote(path: "other/notes/a.md"))
    #expect(ScratchNotes.isInNotesFolder(path: "notes"))
    #expect(ScratchNotes.isInNotesFolder(path: "notes/sub/a.md"))
    #expect(!ScratchNotes.isInNotesFolder(path: "notesy"))
  }

  @Test func theSharedScratchMicrospaceIsTheOneNamedScratch() {
    #expect(
      ScratchNotes.sharedLocation(scratchRows: ["/s/2026-11-15-scratch-171111", "/s/scratch"]) == "/s/scratch")
    #expect(ScratchNotes.sharedLocation(scratchRows: ["/s/2026-11-15-scratch-171111"]) == nil)
  }

  // MARK: The Notes row

  static let root = "/Users/me/.local/state/fx-agents/scratch"
  static let shared = HarnessMicrospace(location: root + "/scratch", name: "scratch", scratch: true)
  static let walkedShared = HarnessMicrospace(location: "scratch", name: "scratch")

  private func editor(_ session: String, _ path: String, microspace: String = "scratch")
    -> (HarnessSessionInfo, HarnessSessionSummary)
  {
    (
      HarnessSessionInfo(session: session, kind: HarnessKinds.editor, location: "scratch/notes", watchers: 0),
      HarnessSessionSummary(object: ["path": path, "microspace": microspace])
    )
  }

  private func listing(
    _ sessions: [(HarnessSessionInfo, HarnessSessionSummary)], root: String? = ScratchNotesTests.root
  ) -> HarnessScreen.Listing {
    HarnessScreen.listing(
      sessions: sessions.map(\.0),
      summaries: Dictionary(uniqueKeysWithValues: sessions.map { ($0.0.session, $0.1) }),
      mail: [:], inactive: [], folders: [Self.walkedShared, Self.shared], anonymous: false,
      root: root, view: .allFiles)
  }

  @Test func aNotesEditorIsUnderNotesNotItsMicrospace() {
    let listed = listing([editor("e1", "notes/2026-11-27-104512+0800.md"), editor("e2", "plan.md")])
    #expect(listed.sharedScratch == Self.shared.location)
    #expect(listed.notes.map(\.info.session) == ["e1"])
    let group = listed.groups.first { $0.location == Self.shared.location }
    #expect(group?.files.map(\.info.session) == ["e2"])
  }

  @Test func anotherWindowHasNoNotesRow() {
    let listed = listing([editor("e1", "notes/a.md")], root: "/Users/me/Development/fx-agents")
    #expect(listed.sharedScratch == nil)
    #expect(listed.notes.isEmpty)
  }

  @Test func theRowsAreTheFolderAndTheOpenNotesNewestFirst() {
    let files = [
      HarnessDirEntry(name: "2026-11-26-090000+0800.md", kind: .file),
      HarnessDirEntry(name: "2026-11-27-104512+0800.md", kind: .file),
    ]
    let made = listing([editor("e1", "notes/2026-11-27-110000+0800.md")]).notes
    let rows = HarnessScreen.noteRows(files: files, open: made)
    #expect(
      rows.map(\.name) == [
        "2026-11-27-110000+0800.md", "2026-11-27-104512+0800.md", "2026-11-26-090000+0800.md",
      ])
    #expect(rows.first?.open.map(\.info.session) == ["e1"], "one just made, not listed yet")
    #expect(rows.first?.path == "notes/2026-11-27-110000+0800.md")
    #expect(rows.dropFirst().allSatisfy { $0.open.isEmpty })
    #expect(HarnessScreen.noteRows(files: [], open: []).isEmpty, "no notes, no row")
  }

  // The tree's notes filter is in `NavFileTreeTests` (isos-6).

  @Test func aNoteRowSaysWhatItIs() {
    #expect(ScratchNoteRow.label(title: "Plan", open: false) == "Plan, scratch note")
    #expect(ScratchNoteRow.label(title: "Plan", open: true) == "Plan, scratch note, open")
  }
}
