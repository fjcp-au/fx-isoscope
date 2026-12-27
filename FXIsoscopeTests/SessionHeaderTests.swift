import Foundation
import MicroProtocol
import Testing

@testable import FXIsoscope

/// An open session's header (arch backlog `20261110111305-isos-session-title-new-style`):
/// the name as its row says it, the microspace's path as its section heading draws it,
/// then the state and where it works.
@MainActor
struct SessionHeaderTests {
  @Test func thePathIsTheSectionHeadingsOwn() {
    let heading = SessionHeaderText.heading("scopes/fx-isoscope", on: nil)
    #expect(heading == HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: ""))
    #expect(heading.folders == ["scopes"])
    #expect(heading.name == "fx-isoscope")
    #expect(heading.text == "scopes / fx-isoscope")
    let styled = SectionHeading.path(heading)
    #expect(String(styled.characters) == "scopes / fx-isoscope", "drawn by the same code")
  }

  @Test func anAgentsSubtitleIsTheMicrospacesNameOnly() {
    let nested = HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: "")
    let agent = SessionHeaderText.agentHeading(nested)
    #expect(agent.folders.isEmpty)
    #expect(agent.text == "fx-isoscope")
    #expect(agent.icon == nested.icon)
    #expect(
      SessionHeaderText.label(title: "Work", heading: agent, state: nil, workdir: nil)
        == "Work, fx-isoscope", "no state, no working directory")
    let root = HarnessLocation.heading(".", folder: nil, macrospace: "fx-agents")
    #expect(SessionHeaderText.agentHeading(root) == root, "the root by the macrospace's name")
    // A terminal's header is unchanged: the whole path, then its state and folder.
    #expect(
      SessionHeaderText.label(title: "Terminal s3", heading: nested, state: "Running", workdir: "docs/")
        == "Terminal s3, scopes / fx-isoscope, Running, docs/")
  }

  /// The conversation screen's subtitle (arch backlog 20261121202706): the microspace's
  /// whole name, never its path, shrunk to fit rather than cut.
  @Test func anAgentsSubtitleIsTheWholeNameNeverThePath() {
    let deep = HarnessLocation.heading(
      "_common/tools/fx-agents-architecture-notes", folder: nil, macrospace: "fx-agents")
    let agent = SessionHeaderText.agentHeading(deep)
    #expect(String(SessionHeaderText.subtitlePath(agent).characters) == "fx-agents-architecture-notes")
    let anonymous = HarnessLocation.heading("/Users/me/Scratch/notes", folder: nil, macrospace: "")
    #expect(String(SessionHeaderText.subtitlePath(SessionHeaderText.agentHeading(anonymous)).characters) == "notes")
    #expect(SessionHeaderText.subtitleFits >= 0.5 && SessionHeaderText.subtitleFits < 1, "shrinks, legibly")
  }

  /// An attached agent's subtitle is its file's name (arch/leadarch, 2026-12-02); its title
  /// is MICA's.
  @Test func anAttachedAgentsSubtitleIsItsFilesName() {
    let nested = HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: "")
    let attached = SessionHeaderText.agentHeading(nested, file: "plan.md")
    #expect(String(SessionHeaderText.subtitlePath(attached).characters) == "plan.md")
    #expect(attached.icon == nested.icon)
    #expect(SessionHeaderText.agentHeading(nested, file: "").text == "fx-isoscope", "no file: the microspace")
  }

  /// The subtitle's file follows the live summary: a detach clears it, the session's end
  /// keeps the last one, and it never repeats the title.
  @Test func anAttachedAgentsSubtitleFollowsADetachAndNeverRepeatsTheTitle() {
    #expect(SessionHeaderText.attachedFile(live: .some("plan.md"), shown: nil, title: "Plan") == "plan.md")
    #expect(
      SessionHeaderText.attachedFile(live: .some(nil), shown: "plan.md", title: "Plan") == nil,
      "detached while live: the microspace")
    #expect(
      SessionHeaderText.attachedFile(live: nil, shown: "plan.md", title: "Plan") == "plan.md",
      "ended: the last file seen")
    #expect(
      SessionHeaderText.attachedFile(live: .some("plan.md"), shown: nil, title: "plan.md") == nil,
      "the title is the file's name: the microspace")
  }

  /// The switcher (arch backlog 20261121202830): the window already shown, picked again, goes
  /// to its list; another window becomes current.
  @Test func pickingTheCurrentWindowGoesToItsList() {
    let here = UUID()
    let there = UUID()
    let asking = DetailRoute.agent(HarnessSessionRef(pairingID: here, session: "s-1"))
    #expect(PickOpen.onPick(here, current: here, pick: nil) == .list(nil))
    #expect(PickOpen.onPick(here, current: here, pick: .session(asking)) == .list(asking))
    #expect(PickOpen.onPick(there, current: here, pick: nil) == .switchTo(nil))
    #expect(PickOpen.onPick(there, current: nil, pick: .session(asking)) == .switchTo(.session(asking)))
  }

  @Test func aTerminalsFolderIsShownBelowItsMicrospace() {
    let root = "/Users/me/fx-agents"
    func workdir(_ cwd: String?, _ location: String = "scopes/fx-isoscope") -> String? {
      SessionHeaderText.terminalWorkdir(cwd: cwd, location: location, root: root)
    }
    #expect(workdir("/Users/me/fx-agents/scopes/fx-isoscope") == nil, "its root")
    #expect(workdir("/Users/me/fx-agents/scopes/fx-isoscope/docs") == "docs/")
    #expect(workdir("/Users/me/fx-agents/scopes/fx-isoscope/docs/img/") == "docs/img/")
    #expect(workdir("/Users/me/fx-agents/scopes/fx-isoscope-old") == nil, "not below it")
    #expect(workdir("/tmp") == nil)
    #expect(workdir(nil) == nil)
    #expect(workdir("/Users/me/fx-agents/tools", ".") == "tools/", "the macrospace's root")
    #expect(
      SessionHeaderText.terminalWorkdir(
        cwd: "/Users/me/notes/a", location: "/Users/me/notes", root: nil) == "a/",
      "a \"(no macrospace)\" folder")
    #expect(
      SessionHeaderText.terminalWorkdir(cwd: "/x/a", location: "ms", root: nil) == nil,
      "no root, no telling")
  }

  @Test func aViewersStateIsShownOnlyWhenItIsntShowingTheFile() {
    #expect(SessionHeaderText.viewerState(nil, ended: false) == "Opening…")
    #expect(SessionHeaderText.viewerState(.ok, ended: false) == nil)
    #expect(SessionHeaderText.viewerState(.missing, ended: false) == "File missing")
    #expect(SessionHeaderText.viewerState(.refused, ended: false) == "Not allowed")
    #expect(SessionHeaderText.viewerState(.tooLarge, ended: false) == "Too large")
    #expect(SessionHeaderText.viewerState(.error, ended: false) == "Error")
    #expect(SessionHeaderText.viewerState(.ok, ended: true) == "Closed")
  }

  @Test func aScreenReaderHearsItInOrder() {
    let heading = HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: "")
    #expect(
      SessionHeaderText.label(title: "Viewer work", heading: heading, state: "Working", workdir: "docs/")
        == "Viewer work, scopes / fx-isoscope, Working, docs/")
    #expect(
      SessionHeaderText.label(title: "notes.md", heading: heading, state: nil, workdir: nil)
        == "notes.md, scopes / fx-isoscope")
  }
}
