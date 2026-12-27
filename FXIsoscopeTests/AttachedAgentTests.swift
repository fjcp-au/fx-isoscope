import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// An attached agent (design 084222, "One kind of agent"): a folder agent whose package sits
/// beside its file. The file's view finds it by path among the agent sessions; the viewer's
/// and editor's watches carry only the view.
@MainActor
struct AttachedAgentTests {
  private static func agent(_ session: HarnessSessionID, at location: String = "docs-ms")
    -> HarnessSessionInfo
  {
    HarnessSessionInfo(session: session, kind: HarnessKinds.agent, location: location, watchers: 1)
  }

  private static let attached = HarnessSessionSummary(
    package: "docs/notes.md.agent", about: "notes.md")

  private func session(
    forFile path: String, microspace: String = "docs-ms", _ sessions: [HarnessSessionInfo],
    _ summaries: [HarnessSessionID: HarnessSessionSummary]
  ) -> HarnessSessionID? {
    AttachedAgent.session(
      forFile: path, microspace: microspace, among: sessions, summary: { summaries[$0] })
  }

  // MARK: Pairing a file with its agent

  @Test func aFilesAgentIsTheAgentAttachedToItsPath() {
    let sessions = [Self.agent("a1"), Self.agent("a2")]
    let summaries = ["a1": HarnessSessionSummary(package: "engineer.agent"), "a2": Self.attached]
    #expect(session(forFile: "docs/notes.md", sessions, summaries) == "a2")
    #expect(session(forFile: "docs/other.md", sessions, summaries) == nil)
  }

  @Test func anAgentOfAnotherMicrospaceIsNotTheFilesAgent() {
    let sessions = [Self.agent("a1", at: "elsewhere")]
    #expect(session(forFile: "docs/notes.md", sessions, ["a1": Self.attached]) == nil)
  }

  @Test func theMicrospaceMatchesByItsLastFolders() {
    let sessions = [Self.agent("a1", at: "docs-ms")]
    #expect(
      session(forFile: "docs/notes.md", microspace: "/Users/x/docs-ms", sessions, ["a1": Self.attached])
        == "a1")
    #expect(!AttachedAgent.sameMicrospace("ms", "/Users/x/other-ms"))
  }

  @Test func theRootMicrospaceMatchesOnlyItself() {
    // "." is the window's root microspace, not a wildcard (isos/reviewer, 20261202113917).
    #expect(AttachedAgent.sameMicrospace(".", "."))
    #expect(!AttachedAgent.sameMicrospace("nested-ms", "."))
    #expect(!AttachedAgent.sameMicrospace(".", "nested-ms"))
    let nested = [Self.agent("a1", at: "nested-ms")]
    #expect(session(forFile: "docs/notes.md", microspace: ".", nested, ["a1": Self.attached]) == nil)
    let root = [Self.agent("a1", at: ".")]
    #expect(session(forFile: "docs/notes.md", microspace: ".", root, ["a1": Self.attached]) == "a1")
  }

  @Test func onlyAnAgentSessionIsAFilesAgent() {
    let viewer = HarnessSessionInfo(
      session: "v1", kind: HarnessKinds.viewer, location: "docs-ms", watchers: 1)
    #expect(session(forFile: "docs/notes.md", [viewer], ["v1": Self.attached]) == nil)
  }

  @Test func aFileAtTheRootPairsWithItsAgent() {
    let summary = HarnessSessionSummary(package: "README.md.agent", about: "README.md")
    #expect(session(forFile: "README.md", [Self.agent("a1")], ["a1": summary]) == "a1")
  }

  @Test func aDetachedAgentHasNoFile() {
    let summary = HarnessSessionSummary(package: "docs/Untitled.agent")
    #expect(session(forFile: "docs/notes.md", [Self.agent("a1")], ["a1": summary]) == nil)
  }

  // MARK: The file's row and its agent's child row (arch, 20261202114950)

  private static func attachedAgent(
    _ session: HarnessSessionID = "a1", title: String? = "Plan", lost: Bool = false
  ) -> HarnessSessionInfo {
    HarnessSessionInfo(
      session: session, kind: HarnessKinds.agent, location: "docs-ms", watchers: 1,
      summary: HarnessSessionSummary(
        state: "idle", title: title, package: "docs/notes.md.agent", lost: lost, about: "notes.md"))
  }

  private static let notesViewer = HarnessSessionInfo(
    session: "v1", kind: HarnessKinds.viewer, location: "docs-ms/docs", watchers: 1,
    summary: HarnessSessionSummary(state: "ok", path: "docs/notes.md", microspace: "docs-ms"))

  private func group(
    _ sessions: [HarnessSessionInfo], view: AgentFilter = .allFiles,
    selected: HarnessSessionID? = nil, inactive: [HarnessConversation] = []
  ) throws -> HarnessScreen.LocationGroup {
    try #require(
      HarnessScreen.listing(
        sessions: sessions, mail: [:], inactive: inactive,
        folders: [HarnessMicrospace(location: "docs-ms", name: "docs-ms")], anonymous: false,
        view: view, selected: selected
      ).groups.first { $0.location == "docs-ms" })
  }

  @Test func anAttachedAgentIsAChildRowOfItsFilesView() throws {
    let group = try group([Self.attachedAgent(), Self.notesViewer])
    #expect(group.sessions.isEmpty, "no row of its own beside the file's")
    #expect(group.viewers.map(\.path) == ["docs/notes.md"])
    #expect(group.viewers.first?.agents.map(\.session) == ["a1"])
    #expect(group.closedFiles.isEmpty)
    #expect(group.attachedAgents.map(\.session) == ["a1"])
  }

  @Test(arguments: [AgentFilter.allFiles, .all])
  func withNoViewOpenTheFileHasARowAndItsAgentIsUnderIt(view: AgentFilter) throws {
    let group = try group([Self.attachedAgent()], view: view)
    #expect(group.sessions.isEmpty)
    #expect(group.closedFiles.map(\.name) == ["notes.md"])
    #expect(group.closedFiles.map(\.folder) == ["docs"])
    #expect(group.closedFiles.first?.agents.map(\.session) == ["a1"])
    #expect(group.holdsListed)
  }

  /// A copied package keeps its `about`, so two agents can share one file (isos/reviewer,
  /// 20261202120021): still one row for the file, both agents under it.
  @Test func twoAgentsOnOneFileShareItsRow() throws {
    let agents = [Self.attachedAgent("a1"), Self.attachedAgent("a2", title: "Copy")]
    let open = try group(agents + [Self.notesViewer])
    #expect(open.sessions.isEmpty)
    #expect(open.closedFiles.isEmpty)
    #expect(open.viewers.count == 1)
    #expect(Set(open.viewers.first?.agents.map(\.session) ?? []) == ["a1", "a2"])
    let closed = try group(agents)
    #expect(closed.sessions.isEmpty)
    #expect(closed.closedFiles.map(\.name) == ["notes.md"])
    #expect(Set(closed.closedFiles.first?.agents.map(\.session) ?? []) == ["a1", "a2"])
    #expect(Set(closed.attachedAgents.map(\.session)) == ["a1", "a2"])
  }

  @Test func aLostAgentKeepsARowOfItsOwn() throws {
    let group = try group([Self.attachedAgent(lost: true)])
    #expect(group.sessions.map(\.session) == ["a1"])
    #expect(group.closedFiles.isEmpty)
  }

  @Test func selectedListsTheAttachedAgentAlone() throws {
    let group = try group([Self.attachedAgent(), Self.notesViewer], view: .selected, selected: "a1")
    #expect(group.sessions.map(\.session) == ["a1"])
    #expect(group.closedFiles.isEmpty && group.viewers.isEmpty)
  }

  /// 153922: the child row is named by its package folder, like any agent, whatever MICA's title says.
  @Test func theChildRowIsNamedByItsPackageFolder() {
    let info = Self.attachedAgent("a1")
    func title(_ title: String?, copy: Bool = false) -> String {
      HarnessRowText.rowTitle(
        info,
        HarnessSessionSummary(title: title, package: "docs/helper.agent", copy: copy, about: "notes.md"))
    }
    #expect(title("Plan") == "helper")
    #expect(title(nil) == "helper")
    #expect(title("Plan", copy: true) == AgentPackageNotice.copy.displayName(of: "helper"))
  }

  // MARK: An attached agent that isn't running (isos-1, arch backlog 20261203034800)

  /// The user's `notes.md` agent, not running: maha lists it by its file (`short`).
  private static func notesAgent(
    short: String = "docs/notes.md", lost: Bool = false, orphaned: Bool = false,
    at location: String = "docs-ms"
  ) -> HarnessConversation {
    HarnessConversation(
      location: location, id: "docs/notes.md.agent", short: short,
      about: .init(kind: "file", path: "docs/notes.md", orphaned: orphaned),
      package: "docs/notes.md.agent", lost: lost)
  }

  /// The bug: the attached file listed no child agent row, only a plain row that read as
  /// the file. Now the agent is a child row of the file's view.
  @Test func anInactiveAttachedAgentIsAChildRowOfItsFilesView() throws {
    let group = try group([Self.notesViewer], inactive: [Self.notesAgent()])
    #expect(group.inactive.isEmpty, "no row of its own beside the file's")
    #expect(group.viewers.map(\.path) == ["docs/notes.md"])
    #expect(group.viewers.first?.inactiveAgents.map(\.id) == ["docs/notes.md.agent"])
    #expect(group.closedFiles.isEmpty)
  }

  @Test(arguments: [AgentFilter.allFiles, .all])
  func withNoViewOpenAnInactiveAgentIsUnderItsFilesRow(view: AgentFilter) throws {
    let group = try group([], view: view, inactive: [Self.notesAgent()])
    #expect(group.inactive.isEmpty)
    #expect(group.closedFiles.map(\.name) == ["notes.md"])
    #expect(group.closedFiles.map(\.folder) == ["docs"])
    #expect(group.closedFiles.first?.inactiveAgents.map(\.id) == ["docs/notes.md.agent"])
  }

  @Test func aRunningAndAnInactiveAgentShareTheFilesRow() throws {
    let group = try group([Self.attachedAgent()], inactive: [Self.notesAgent()])
    #expect(group.inactive.isEmpty && group.sessions.isEmpty)
    #expect(group.closedFiles.count == 1)
    #expect(group.closedFiles.first?.agents.map(\.session) == ["a1"])
    #expect(group.closedFiles.first?.inactiveAgents.map(\.id) == ["docs/notes.md.agent"])
  }

  /// Item 142248: a closed file the tree lists had two rows, the stand-in above the tree and
  /// the tree's own, which had no agent under it. The tree now comes as levels (isos-6): the
  /// file's agent node is the list's, never a row of the tree.
  @Test func aFileTheTreeListsHasOneRowWithItsAgentUnderIt() throws {
    let group = try group([Self.attachedAgent()], inactive: [Self.notesAgent()])
    var tree = NavTreeStore()
    tree.apply(
      .root(nodes: [NavNode(key: "docs-ms", kind: .microspace, label: "docs-ms", location: "docs-ms")]))
    tree.apply(
      .level(
        NavLevel(key: "docs-ms", nodes: [NavNode(key: "docs-ms/docs", kind: .directory, label: "docs")])))
    tree.apply(
      .level(
        NavLevel(
          key: "docs-ms/docs",
          nodes: [
            NavNode(
              key: "file:docs-ms/docs/notes.md", kind: .file, label: "notes.md",
              children: [
                NavNode(key: "agent:docs-ms|n", kind: .agent, label: "notes.md", id: "docs/notes.md.agent")
              ],
              path: "docs/notes.md")
          ])))
    let rows = NavFileTree.rows(tree, microspace: "docs-ms", open: ["docs-ms", "docs-ms/docs"])
    let placed = HarnessScreen.placingClosedFiles(group.closedFiles, treeRows: rows)
    let names =
      rows.compactMap { row -> String? in
        switch row.kind {
        case .folder(let name, _, _, _, _), .file(let name, _): name
        default: nil
        }
      } + placed.standIns.map(\.name)
    #expect(names == ["docs", "notes.md"], "one notes.md row, and no agent row")
    let file = try #require(placed.inTree["docs/notes.md"])
    #expect(file.agents.map(\.session) == ["a1"])
    #expect(file.inactiveAgents.map(\.id) == ["docs/notes.md.agent"])
  }

  /// A closed file the tree doesn't list (its folder folded, or another view) keeps its own
  /// row, its agents under it.
  @Test func aFileTheTreeDoesntListKeepsItsOwnRow() throws {
    let group = try group([], inactive: [Self.notesAgent()])
    let placed = HarnessScreen.placingClosedFiles(group.closedFiles, treeRows: [])
    #expect(placed.inTree.isEmpty)
    #expect(placed.standIns.map(\.path) == ["docs/notes.md"])
  }

  @Test(arguments: [(true, false), (false, true)])
  func aLostOrOrphanedInactiveAgentKeepsARowOfItsOwn(lost: Bool, orphaned: Bool) throws {
    let group = try group([], inactive: [Self.notesAgent(lost: lost, orphaned: orphaned)])
    #expect(group.inactive.map(\.id) == ["docs/notes.md.agent"])
    #expect(group.closedFiles.isEmpty)
  }

  @Test func activeHidesAnInactiveAttachedAgentAsAnyInactiveRow() {
    let listing = HarnessScreen.listing(
      sessions: [Self.notesViewer], mail: [:], inactive: [Self.notesAgent()],
      folders: [HarnessMicrospace(location: "docs-ms", name: "docs-ms")], anonymous: false,
      view: .active, selected: nil)
    #expect(listing.hidden == 1)
    let group = listing.groups.first { $0.location == "docs-ms" }
    #expect(group?.viewers.isEmpty ?? true, "nor the file's view (item 155950)")
    #expect(group?.closedFiles.isEmpty ?? true)
  }

  /// Item 155950: Active listed the open files' views beside the agents. It lists a running
  /// attached agent under its file's row, as All Agents does, and not the view.
  @Test func activeListsARunningAttachedAgentUnderItsFileButNotTheView() throws {
    let group = try group([Self.attachedAgent(), Self.notesViewer], view: .active)
    #expect(group.viewers.isEmpty, "no view row")
    #expect(group.closedFiles.map(\.name) == ["notes.md"])
    #expect(group.closedFiles.first?.agents.map(\.session) == ["a1"])
  }

  @Test func anInactiveChildRowIsNamedByItsName() {
    #expect(HarnessRowText.inactiveTitle(Self.notesAgent(short: "Notes helper")) == "Notes helper")
  }

  /// A screen reader hears its file, as for a running agent's child row (isos/reviewer).
  @Test func anInactiveChildRowSaysItsFile() {
    let child = HarnessInactiveRow(conversation: Self.notesAgent(), title: "Agent").sidebarRow.label
    #expect(child.hasPrefix("Agent, attached to docs/notes.md"), "\(child)")
    let own = HarnessInactiveRow(conversation: Self.notesAgent(lost: true)).sidebarRow.label
    #expect(!own.contains("attached to"), "a lost one has no file: \(own)")
  }

  /// The switcher's miniature draws it after its file's line, dimmed (isos/reviewer).
  @Test func theMiniatureShowsAnInactiveAgentUnderItsFile() throws {
    let listing = HarnessScreen.listing(
      sessions: [Self.notesViewer], mail: [:], inactive: [Self.notesAgent(short: "Notes helper")],
      folders: [HarnessMicrospace(location: "docs-ms", name: "docs-ms")], anonymous: false,
      view: .allFiles, selected: nil)
    let kinds = WindowMiniature.rows(listing, summaries: [:], macrospace: "fx", maxRows: 9).shown
      .map(\.kind)
    let file = try #require(kinds.firstIndex { if case .viewer = $0 { true } else { false } })
    #expect(kinds.dropFirst(file + 1).first == .inactive("Notes helper"), "\(kinds)")
    #expect(kinds.filter { $0 == .inactive("Notes helper") }.count == 1)
  }

  @Test func theConversationButtonOpensTheRunningAgentElseResumesTheInactiveOne() {
    let notes = Self.notesAgent()
    #expect(
      AttachedAgent.target(forFile: "docs/notes.md", microspace: "docs-ms", running: "a1", inactive: [notes])
        == .running("a1"))
    #expect(
      AttachedAgent.target(forFile: "docs/notes.md", microspace: "docs-ms", running: nil, inactive: [notes])
        == .inactive(notes))
    #expect(
      AttachedAgent.target(forFile: "docs/other.md", microspace: "docs-ms", running: nil, inactive: [notes])
        == nil)
    #expect(
      AttachedAgent.target(
        forFile: "docs/notes.md", microspace: "docs-ms", running: nil,
        inactive: [Self.notesAgent(at: "elsewhere")]) == nil, "another microspace's")
    #expect(
      AttachedAgent.target(
        forFile: "docs/notes.md", microspace: "docs-ms", running: nil,
        inactive: [Self.notesAgent(lost: true)]) == nil, "a lost one has no file")
  }

  // MARK: Focus (isos/reviewer, 20261202113917)

  @Test func anAgentInAFileIsInFocusOnlyOnItsConversation() {
    #expect(HarnessAgentScreen.focusesAgent(inFile: false, showsChrome: false))
    #expect(HarnessAgentScreen.focusesAgent(inFile: true, showsChrome: true))
    #expect(!HarnessAgentScreen.focusesAgent(inFile: true, showsChrome: false))
  }

  // MARK: The views carry only their own frames

  private func shellOutput(_ text: String) -> HarnessMessage {
    let data = Data(text.utf8).base64EncodedString()
    return .event(
      session: "s1", payload: #"{"type":"shell-output","shell":"1","data":"\#(data)"}"#)
  }

  @Test func aViewerTakesNoMicaOrShellFrames() {
    let watch = HarnessViewerWatch(session: "s1") { _, _ in }
    watch.attached()
    watch.receive(shellOutput("hi"))
    watch.receive(
      .event(session: "s1", payload: #"{"type":"prompt","percent":12,"marker":"","time":"t"}"#))
    watch.receive(.event(session: "s1", payload: #"{"type":"editor-state"}"#))
    #expect(watch.document.file == nil)
  }

  @Test func anEditorTakesNoMicaOrShellFrames() {
    let watch = HarnessEditorWatch(session: "s1") { _, _ in }
    watch.attached()
    watch.receive(shellOutput("hi"))
    watch.receive(.event(session: "s1", payload: #"{"type":"viewer-state"}"#))
    #expect(!watch.document.hasText)
  }

  // MARK: The agent screen's session (20261121080931)

  @Test func theAgentScreenTakesOnlyAnAgentSession() {
    let ref = HarnessSessionRef(pairingID: UUID(), session: "s3")
    #expect(AgentScreenTarget.of(kind: HarnessKinds.agent, ref) == .agent)
    // Not listed yet: the screen waits for it as before.
    #expect(AgentScreenTarget.of(kind: nil, ref) == .agent)
    guard case .file(_, let viewer) = AgentScreenTarget.of(kind: HarnessKinds.viewer, ref) else {
      Issue.record("a viewer is a file's session")
      return
    }
    #expect(viewer == .viewer(HarnessViewerRef(pairingID: ref.pairingID, session: "s3")))
    #expect(AgentScreenTarget.openLabel(viewer) == "Open the Viewer")
    guard case .file(_, let editor) = AgentScreenTarget.of(kind: HarnessKinds.editor, ref) else {
      Issue.record("an editor is a file's session")
      return
    }
    #expect(editor == .editor(HarnessEditorRef(pairingID: ref.pairingID, session: "s3")))
    #expect(AgentScreenTarget.openLabel(editor) == "Open the Editor")
    guard case .other = AgentScreenTarget.of(kind: "terminal", ref) else {
      Issue.record("a terminal is not an agent")
      return
    }
  }
}
