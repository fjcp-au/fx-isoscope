import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Starred agents (arch backlog 20261124063355, scopekit 7.2.0): first in their group, each
/// part in its usual order, with a small star on the row; a star is set by asking the agent
/// (`/star`), so the row has no menu item for it.
@MainActor
struct StarredAgentsTests {
  private func agent(_ id: String, starred: Bool = false) -> HarnessSessionInfo {
    HarnessSessionInfo(
      session: id, kind: HarnessKinds.agent, location: "ms", watchers: 0,
      summary: HarnessSessionSummary(state: "idle", isStarred: starred))
  }

  private func listing(
    _ sessions: [HarnessSessionInfo], inactive: [HarnessConversation] = []
  ) -> HarnessScreen.Listing {
    HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: inactive, folders: [], anonymous: false,
      view: .allFiles)
  }

  @Test func aStarredSessionComesFirstAndTheRestKeepTheirOrder() {
    let sessions = [agent("s1"), agent("s2"), agent("s3", starred: true), agent("s4")]
    #expect(listing(sessions).groups.flatMap(\.sessions).map(\.session) == ["s3", "s1", "s2", "s4"])
  }

  @Test func withNoneStarredNothingMoves() {
    let sessions = [agent("s2"), agent("s1"), agent("s3")]
    #expect(listing(sessions).groups.flatMap(\.sessions).map(\.session) == ["s1", "s2", "s3"])
  }

  /// A summary that arrived later than the session's listing wins: it says the star now.
  @Test func theLatestSummarySaysTheStar() {
    let summaries: [HarnessSessionID: HarnessSessionSummary] = [
      "s2": HarnessSessionSummary(state: "idle", isStarred: true)
    ]
    let listed = HarnessScreen.listing(
      sessions: [agent("s1"), agent("s2")], summaries: summaries, mail: [:], inactive: [],
      folders: [], anonymous: false, view: .allFiles)
    #expect(listed.groups.flatMap(\.sessions).map(\.session) == ["s2", "s1"])
  }

  @Test func aStarredInactiveAgentComesFirstAmongTheInactive() {
    let inactive = [
      HarnessConversation(location: "ms", id: "a", stamp: "a", short: "newest"),
      HarnessConversation(location: "ms", id: "b", stamp: "b", short: "older"),
      HarnessConversation(location: "ms", id: "c", stamp: "c", short: "oldest", isStarred: true),
    ]
    #expect(listing([], inactive: inactive).groups.flatMap(\.inactive).map(\.short) == ["oldest", "newest", "older"])
  }

  /// A file's view has no agent, so no star: its rows keep their order by name, and say
  /// none (item 084222; an attached agent's star is on its own row).
  @Test func aFilesViewHasNoStar() throws {
    func file(_ id: String, kind: String, _ path: String) -> HarnessSessionInfo {
      HarnessSessionInfo(
        session: id, kind: kind, location: "ms", watchers: 0,
        summary: HarnessSessionSummary(state: "ok", path: path, microspace: "ms"))
    }
    let sessions = [
      file("v2", kind: HarnessKinds.viewer, "b.md"),
      file("v1", kind: HarnessKinds.viewer, "a.md"),
      file("e2", kind: HarnessKinds.editor, "d.md"),
      file("e1", kind: HarnessKinds.editor, "c.md"),
    ]
    let group = try #require(listing(sessions).groups.first { !$0.viewers.isEmpty })
    #expect(group.viewers.map(\.id) == ["v1", "v2"])
    #expect(group.files.map(\.id) == ["e1", "e2"])
    let viewer = try #require(group.viewers.first)
    let editor = try #require(group.files.first)
    #expect(HarnessViewerRow.label(viewer) == "a.md, viewer")
    #expect(HarnessFileSessionRow.openLabel(editor) == "c.md, editor")
    #expect(HarnessFileSessionRow.label(editor) == "c.md, editor, open on the Mac")
  }

  @Test func theRowShowsAndSaysTheStar() {
    let starred = HarnessAgentRow(info: agent("s1", starred: true), summary: HarnessSessionSummary(state: "idle", isStarred: true)).sidebarRow
    #expect(starred.starred)
    #expect(HarnessAgentRow(info: agent("s1"), summary: HarnessSessionSummary(state: "idle")).sidebarRow.starred == false)
    #expect(HarnessSidebarRow.label("release, idle", recipientMark: nil, starred: true) == "release, idle, starred")
    #expect(HarnessSidebarRow.label("release, idle", recipientMark: nil) == "release, idle")
  }

  /// 175648 (232647): the filter sees the star, so a starred asleep agent lists under Active
  /// and an unstarred one does not; Selected still lists only the selected row.
  @Test func aStarredAsleepAgentListsUnderActiveButNotUnderSelected() {
    let asleep = HarnessSessionSummary(state: "paused", isStarred: true)
    let row = HarnessScreen.conversation(running: agent("s1", starred: true), ["s1": asleep])
    #expect(row.isStarred)
    #expect(AgentFilter.active.lists(row))
    #expect(!AgentFilter.selected.lists(row))
    let plain = HarnessScreen.conversation(
      running: agent("s2"), ["s2": HarnessSessionSummary(state: "paused")])
    #expect(!AgentFilter.active.lists(plain))
  }

  private func activeListing(_ inactive: [HarnessConversation]) -> HarnessScreen.LocationGroup? {
    HarnessScreen.listing(
      sessions: [], mail: [:], inactive: inactive,
      folders: [HarnessMicrospace(location: "ms", name: "ms")], anonymous: false, view: .active
    ).groups.first { $0.location == "ms" }
  }

  private func inactive(
    _ id: String, starred: Bool, file: String? = nil, elsewhere: Bool = false
  ) -> HarnessConversation {
    HarnessConversation(
      location: "ms", id: id, stamp: id, short: id, activeElsewhere: elsewhere,
      about: file.map { .init(kind: "file", path: $0) }, isStarred: starred)
  }

  @Test func aStarredInactiveAgentListsUnderActiveAndAnUnstarredOneDoesNot() {
    let group = activeListing([
      inactive("2026-12-01-100000+1100", starred: true),
      inactive("2026-12-02-100000+1100", starred: false),
    ])
    #expect(group?.inactive.map(\.id) == ["2026-12-01-100000+1100"])
  }

  @Test func aStarredInactiveAgentOnAClosedFileStaysHiddenAndBringsNoFileRow() {
    let group = activeListing([inactive("2026-12-01-100000+1100", starred: true, file: "notes.md")])
    #expect(group?.closedFiles.isEmpty ?? true)
    #expect(group?.inactive.isEmpty ?? true)
  }

  @Test func aStarredOneActiveElsewhereOnAClosedFileKeepsItsFileRow() {
    let group = activeListing([
      inactive("2026-12-01-100000+1100", starred: true, file: "notes.md", elsewhere: true)
    ])
    #expect(group?.closedFiles.map(\.name) == ["notes.md"])
  }
}
