import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// A session of a kind the phone doesn't open (fx-macroharness 1.90.0's `editor`; arch
/// backlog `20261107055406-text-sessions`): a sound, greyed-out row in its file's
/// microspace, not a broken row or a section of its own; and MICA's `open-file-viewer` and
/// `open-file-editor` lines in the transcript.
@MainActor
struct FileSessionTests {
  private static let microspaces = [HarnessMicrospace(location: "scopes/a", name: "a")]

  private func editor(
    _ session: String = "s7", kind: String = HarnessKinds.editor, summary: Bool = true
  ) -> HarnessSessionInfo {
    // Its location is the file's folder, as a viewer's.
    HarnessSessionInfo(
      session: session, kind: kind, location: "scopes/a/docs", watchers: 0,
      summary: summary
        ? HarnessSessionSummary(state: "ok", path: "docs/design.md", microspace: "scopes/a", unsaved: true)
        : nil)
  }

  private func listing(_ sessions: [HarnessSessionInfo], view: AgentFilter = .allFiles)
    -> HarnessScreen.Listing
  {
    HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: [], folders: Self.microspaces, anonymous: false,
      view: view)
  }

  @Test func anEditorIsInItsFilesMicrospaceNotItsFolder() throws {
    let groups = listing([editor()]).groups
    #expect(groups.map(\.location) == ["scopes/a"], "no `scopes / a / docs` section")
    let group = try #require(groups.first)
    #expect(group.files.map(\.name) == ["design.md"])
    #expect(group.files.first?.folder == "docs")
    #expect(group.sessions.isEmpty, "not the generic row")
  }

  /// An editor has no agent, so Active lists it no more than All Agents does (item 155950).
  @Test(arguments: [AgentFilter.active, .all])
  func activeListsNoEditor(view: AgentFilter) {
    let groups = listing([editor()], view: view).groups
    #expect(groups.allSatisfy { $0.files.isEmpty && $0.sessions.isEmpty }, "\(groups.map(\.location))")
  }

  @Test func anEditorWithNoSummaryYetWaitsForIt() {
    let groups = listing([editor(summary: false)]).groups
    #expect(groups.map(\.location) == ["scopes/a"])
    #expect(groups.first?.files.isEmpty == true)
    #expect(groups.first?.sessions.isEmpty == true)
  }

  @Test func aLaterKindWithAFileIsListedAlike() {
    let groups = listing([editor(kind: "sketcher")]).groups
    #expect(groups.first?.files.map(\.info.kind) == ["sketcher"])
  }

  @Test func aKindWithNoFileKeepsTheGenericRowAtItsLocation() {
    let info = HarnessSessionInfo(session: "s9", kind: "robot", location: "scopes/a", watchers: 0)
    let groups = listing([info]).groups
    #expect(groups.first?.sessions.map(\.kind) == ["robot"])
  }

  @Test func theRowSaysWhatItIsAndThatItOpensOnTheMac() throws {
    let file = try #require(listing([editor()]).groups.first?.files.first)
    #expect(HarnessFileSessionRow.label(file) == "design.md, editor, open on the Mac")
    #expect(HarnessFileSessionRow.symbol(HarnessKinds.editor) == "square.and.pencil")
    #expect(HarnessFileSessionRow.symbol("sketcher") == "doc")
  }

  @Test func theSwitchersMiniatureShowsItDimmed() {
    let rows = WindowMiniature.rows(listing([editor()]), summaries: [:], macrospace: "fx", maxRows: 9)
    #expect(rows.shown.map(\.kind) == [.folder("scopes"), .heading("a"), .file("design.md")])
  }

  // MARK: MICA's open-file lines

  private func watch() -> HarnessAgentWatch {
    let watch = HarnessAgentWatch(session: "s1", sendInput: { _, _ in })
    watch.attached()
    return watch
  }

  /// scopekit 4.1.0: the open events draw no row; the harness's notice sent with each is the
  /// line, so one open is one row (and the old `open-file` name is no longer read).
  @Test func oneOpenIsOneRowNamingTheFile() {
    let watch = watch()
    for line in [
      #"{"type":"open-file-viewer","path":"docs/a.md"}"#,
      #"{"type":"notice","text":"Opened a viewer: docs/a.md","voice":"harness","blank_after":false}"#,
      #"{"type":"open-file-editor","path":"docs/b.md"}"#,
      #"{"type":"notice","text":"Opened an editor: docs/b.md","voice":"harness","blank_after":false}"#,
      #"{"type":"open-file","path":"docs/c.md"}"#,
    ] {
      watch.receive(.event(session: "s1", payload: line))
    }
    let contents = watch.transcript.entries.map(\.content)
    #expect(contents.count == 2, "one row for each open, none for the events")
    #expect(contents.compactMap(MicaTranscript.viewerPath(ofNotice:)) == ["docs/a.md"])
    #expect(contents.compactMap(MicaTranscript.editorPath(ofNotice:)) == ["docs/b.md"])
  }
}
