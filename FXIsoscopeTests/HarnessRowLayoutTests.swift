import Foundation
import MacroHarness
import MacsSharedCore
import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

/// The window's list drawn as the Mac's sidebar (10 Nov, arch backlog
/// 20261110035511): each section headed by its path from the macrospace's root, each row
/// with the Mac's icons, its working directory only below the root, and its time.
@MainActor
struct HarnessRowLayoutTests {
  // MARK: Agent names with no package (150943)

  @Test func anAgentWithNoPackageIsNamedFromTheList() {
    let stamp = "2026-12-22-020947+1100"
    let list = [
      HarnessConversation(
        location: "ms", id: stamp + "-engineer", stamp: stamp, short: "engineer", slug: "engineer")
    ]
    let bare = HarnessSessionSummary(title: "x", conversation: stamp)
    #expect(HarnessRowText.name(bare, among: list, location: "ms") == "engineer")
    #expect(HarnessRowText.name(bare, among: list, location: "other") == nil)
    #expect(HarnessRowText.name(bare, among: [], location: "ms") == nil)
    let packaged = HarnessSessionSummary(
      title: "x", conversation: stamp, package: "sub/reviewer.agent")
    #expect(HarnessRowText.name(packaged, among: list, location: "ms") == "reviewer")
  }

  // MARK: Section headings

  @Test func aMicrospaceIsHeadedByItsPath() {
    let heading = HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: "fx-agents")
    #expect(heading.folders == ["scopes"])
    #expect(heading.name == "fx-isoscope")
    #expect(heading.icon == .symbol("cube"), "the Mac's microspace icon")
    #expect(heading.text == "scopes / fx-isoscope", "no $/, no trailing /")
    let top = HarnessLocation.heading("fx-agents-arch", folder: nil, macrospace: "fx-agents")
    #expect(top.folders.isEmpty)
    #expect(top.text == "fx-agents-arch")
    let deep = HarnessLocation.heading("a/b/c/ms", folder: nil, macrospace: "fx-agents")
    #expect(deep.text == "a / b / c / ms")
  }

  @Test func theRootIsHeadedByTheMacrospace() {
    for root in [".", ""] {
      let heading = HarnessLocation.heading(root, folder: nil, macrospace: "fx-agents")
      #expect(heading.text == "fx-agents")
      #expect(heading.icon == .macrospace, "scki's stacked cubes")
    }
  }

  @Test func theMacrospaceIconShrinksAsASymbolWould() {
    #expect(HeadingIconView.factor(.medium) == 1)
    let small = HeadingIconView.factor(.small)
    #expect(small > 0.5 && small < 1, "\(small)")
    #expect(HeadingIconView.factor(.large) > 1)
  }

  @Test func anAnonymousFolderIsHeadedByItsName() {
    let plain = HarnessMicrospace(location: "/Users/me/notes", name: "notes", plain: true)
    let heading = HarnessLocation.heading(plain.location, folder: plain, macrospace: "")
    #expect(heading.text == "notes")
    #expect(heading.icon == .symbol("folder"))
    let gone = HarnessLocation.heading("/Users/me/gone", folder: nil, macrospace: "")
    #expect(gone.text == "gone")
    #expect(gone.icon == .symbol("cube"))
  }

  @Test func theNameIsBoldAndTheFoldersGrey() {
    let heading = HarnessLocation.heading("scopes/fx-isoscope", folder: nil, macrospace: "x")
    let path = SectionHeading.path(heading)
    #expect(String(path.characters) == "scopes / fx-isoscope")
    let runs = path.runs.map { (String(path[$0.range].characters), $0.inlinePresentationIntent) }
    #expect(runs.count == 2)
    #expect(runs.first?.0 == "scopes / ")
    #expect(runs.first?.1 == nil)
    #expect(runs.last?.0 == "fx-isoscope")
    #expect(runs.last?.1 == .stronglyEmphasized)
  }

  @Test func theSectionTitleReadsAsTheHeading() {
    #expect(HarnessScreen.sectionTitle("scopes/fx-a", folder: nil) == "scopes / fx-a")
    #expect(HarnessScreen.sectionTitle(".", folder: nil, macrospace: "fx-agents") == "fx-agents")
  }

  // MARK: Rows

  @Test func theWorkdirShowsOnlyBelowTheRoot() {
    #expect(HarnessRowText.workdir(nil) == nil)
    #expect(HarnessRowText.workdir(".") == nil, "the $/ is gone")
    #expect(HarnessRowText.workdir("docs") == "docs/")
    #expect(HarnessRowText.workdir("docs/adr") == "docs/adr/")
  }

  @Test func theTimeReadsAsTheMacs() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let time = { (ago: TimeInterval, status: SessionStatusKind) in
      HarnessRowText.shownTime(now.addingTimeInterval(-ago), status: status, now: now)
    }
    #expect(time(20, .idle) == "now", "no seconds")
    #expect(time(4 * 60 + 5, .idle) == "4m")
    #expect(time(2 * 3600, .waiting) == "2h")
    #expect(time(3 * 86400, .inactive) == "3d")
    #expect(time(3600, .working) == "now", "working: output is flowing")
    #expect(HarnessRowText.shownTime(nil, status: .idle, now: now) == nil)
    #expect(HarnessRowText.shownTime(nil, status: .working, now: now) == "now")
  }

  @Test func aScreenReaderHearsTheWholeRow() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1)
    let summary = HarnessSessionSummary(
      state: "waiting", title: "release", provider: "claude", cwd: "docs", mail: 2)
    // No package (an older harness): the working directory says where, the title is given.
    #expect(
      HarnessRowText.agentLabel(info, summary, words: "waiting for you", title: "release")
        == "release, docs/, waiting for you · claude, 2 messages of mail")
  }

  // MARK: The agent's progress (set-progress, scki 6.24.1)

  @Test func aScreenReaderHearsTheProgress() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1)
    let summary = HarnessSessionSummary(
      state: "working", title: "release", provider: "claude", mail: 1,
      progress: HarnessAgentProgress(done: 3, total: 7, label: "tests"),
      package: "release.agent")
    #expect(
      HarnessRowText.agentLabel(info, summary, words: "working")
        == "release, working · claude, progress 3 of 7, tests, 1 message of mail")
    let none = HarnessSessionSummary(
      state: "working", title: "release", provider: "claude", package: "release.agent")
    #expect(!HarnessRowText.agentLabel(info, none, words: "working").contains("progress"))
  }

  /// The agent screen's bar says how far in percent; its words below say the count and
  /// the label (`AgentProgressStrip`), so neither repeats the other.
  @Test func theHeadersBarIsHeardInPercent() {
    #expect(AgentProgressStrip.barValue(3.0 / 7, stale: nil) == "43 percent")
    #expect(AgentProgressStrip.barValue(1, stale: nil) == "100 percent")
    #expect(AgentProgressStrip.barValue(1.5, stale: nil) == "100 percent", "clamped")
    #expect(
      AgentProgressStrip.barValue(0, stale: "not updated for 30 minutes")
        == "0 percent, not updated for 30 minutes")
  }

  @Test func withoutATotalThereIsNoBar() {
    let labelOnly = HarnessAgentProgress(done: 2, label: "reading")
    #expect(labelOnly.fraction == nil, "no bar, on the row or the screen")
    #expect(labelOnly.text == "reading", "the screen's words")
  }

  @Test func theRowTakesItsProgressFromTheSummary() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1)
    let progress = HarnessAgentProgress(
      done: 1, total: 4, label: "steps", at: Date(timeIntervalSince1970: 1_000_000))
    let row = HarnessAgentRow(
      info: info, summary: HarnessSessionSummary(state: "working", progress: progress))
      .sidebarRow
    #expect(row.progress == progress)
    #expect(row.label.contains("progress 1 of 4, steps"))
    #expect(HarnessAgentRow(info: info, summary: nil).sidebarRow.progress == nil)
    #expect(progress.isStale(now: Date(timeIntervalSince1970: 1_000_000 + 1799)) == false)
    #expect(progress.isStale(now: Date(timeIntervalSince1970: 1_000_000 + 1800)), "30 minutes")
  }

  @Test func aStaleProgressIsHeardAsStale() {
    let at = Date(timeIntervalSince1970: 1_000_000)
    let progress = HarnessAgentProgress(done: 1, total: 4, label: "steps", at: at)
    // scopekit's shared words (20.1.0, item 134426), as the Mac says them.
    #expect(progress.staleWordsWhenStale(now: at.addingTimeInterval(60)) == nil)
    #expect(
      progress.staleWordsWhenStale(now: at.addingTimeInterval(1800))
        == "not updated for 30 minutes")
    #expect(
      AgentProgressStrip.barValue(0.43, stale: HarnessAgentProgress.staleWords)
        == "43 percent, not updated for 30 minutes")
    #expect(
      HarnessSidebarRow.label("release, working", recipientMark: nil, stale: HarnessAgentProgress.staleWords)
        == "release, working, progress not updated for 30 minutes")
    #expect(HarnessSidebarRow.label("release, working", recipientMark: nil) == "release, working")
  }

  /// An agent's row leads with its state icon, as the Mac's (isos-3, item 184507): the
  /// summary's own look, else the status's; nothing in the status column.
  @Test func anAgentsRowLeadsWithItsStateIcon() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 0)
    let working = HarnessAgentRow(info: info, summary: HarnessSessionSummary(state: "working"))
      .sidebarRow
    #expect(working.leadingIcon == .agent(.waitingOnAI))
    #expect(working.leadingIcon.look().shape == .sparkle)
    #expect(working.iconOpacity == 1)
    #expect(!working.quiet)
    let bare = HarnessSidebarRow(title: "a", status: .idle, label: "a")
    #expect(bare.leadingIcon == .agent(.idle), "no icon given: the status's own")
    let asleep = HarnessSidebarRow(title: "a", status: .paused, label: "a")
    #expect(asleep.leadingIcon == .agent(.asleep))
  }

  /// A shell's row leads with its cog, as the Mac's (isos-4, item 184507), in its state's
  /// look: green while busy. The unsandboxed shell's cog has no badge: its yellow triangle
  /// follows the name (item 101631).
  @Test func aShellsRowLeadsWithItsCog() {
    let idle = HarnessShellRow(shell: HarnessShell(name: "1"))
    #expect(idle.leadingIcon.look().shape == .cog)
    #expect(idle.leadingIcon.look().tone == .idle, "blue at its prompt")
    #expect(idle.leadingIcon.look().badge == nil)
    let unsandboxed = HarnessShellRow(shell: HarnessShell(name: "!", sandboxed: false))
    #expect(unsandboxed.leadingIcon.look().shape == .cog)
    #expect(unsandboxed.leadingIcon.look().badge == nil, "no triangle on the cog's corner")
    #expect(unsandboxed.leadingIcon.look() == idle.leadingIcon.look(), "the cog's colours stay")
    #expect(unsandboxed.dangerMark?.symbol == "exclamationmark.triangle.fill", "after the name")
    #expect(unsandboxed.dangerMark?.tone == .caution, "yellow")
    #expect(idle.dangerMark == nil, "a sandboxed shell has none")
    let running = HarnessShell(
      name: "2", busy: true,
      command: HarnessShellCommand(
        id: "c1", text: "cargo test", state: .running, started: Date(), ended: nil, status: nil))
    let busy = HarnessShellRow(shell: running)
    #expect(busy.leadingIcon.look().shape == .cog)
    #expect(busy.leadingIcon.look() != idle.leadingIcon.look(), "a running command's cog has its own look")
    #expect(busy.leadingIcon == .shell(.running, unsandboxed: false))
  }

  // MARK: When a row was last active

  @Test func aStatusChangeIsWhatCounts() {
    let idle = HarnessSessionSummary(state: "idle", title: "a")
    #expect(!HarnessSessionSummary.statusDiffers(idle, HarnessSessionSummary(state: "idle", title: "b")))
    #expect(
      !HarnessSessionSummary.statusDiffers(
        idle, HarnessSessionSummary(state: "idle", title: "a", mail: 1)), "mail isn't output")
    #expect(HarnessSessionSummary.statusDiffers(idle, HarnessSessionSummary(state: "working")))
    #expect(HarnessSessionSummary.statusDiffers(idle, HarnessSessionSummary(state: "idle", gate: "prompt")))
  }

  @Test func theRowsTimeIsWhenItsStatusLastChanged() {
    let pairing = Pairing(
      id: UUID(), baseURL: URL(string: "http://mac.local:1")!, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok")
    var clock = Date(timeIntervalSince1970: 1_000_000)
    harness.now = { clock }
    harness.handle(
      .message(
        .sessionStarted(
          session: "s1", kind: "agent", location: "ms",
          summary: HarnessSessionSummary(state: "working"))))
    #expect(harness.lastActive("s1") == clock, "seen starting")
    let started = clock
    clock = clock.addingTimeInterval(60)
    harness.handle(
      .message(.sessionUpdated(session: "s1", summary: HarnessSessionSummary(state: "working", title: "t"))))
    #expect(harness.lastActive("s1") == started, "a new title isn't a change of status")
    clock = clock.addingTimeInterval(60)
    harness.handle(
      .message(.sessionUpdated(session: "s1", summary: HarnessSessionSummary(state: "idle", title: "t"))))
    #expect(harness.lastActive("s1") == clock, "gone idle")
    harness.handle(.message(.sessionEnded(session: "s1", reason: .exited, code: 0)))
    #expect(harness.lastActive("s1") == nil)
  }
}

/// The list as the Mac's tree (harmonise isos-2): a panel per top-level item, a microspace or
/// a folder, its first row the item itself, and every folder and microspace under it a row,
/// a level deeper each; no joined path anywhere.
@MainActor
struct ListPanelsTests {
  private func groups(_ locations: [String]) -> [HarnessScreen.LocationGroup] {
    locations.map { HarnessScreen.LocationGroup(location: $0) }
  }

  /// Each row as `id@depth`, a panel's rows in order.
  private func shape(_ panels: [HarnessScreen.ListPanel]) -> [[String]] {
    panels.map { $0.rows.map { "\($0.id)@\($0.depth)" } }
  }

  @Test func aFolderHoldingMicrospacesNestsInItsPanel() {
    let panels = HarnessScreen.listPanels(
      groups([".", "fx-root", "scopes/a", "scopes/b", "tools/d", "tools/extra/e"]))
    #expect(
      shape(panels) == [
        [".@0"], ["fx-root@0"], ["folder:scopes@0", "scopes/a@1", "scopes/b@1"],
        ["folder:tools@0", "tools/d@1", "folder:tools/extra@1", "tools/extra/e@2"],
      ])
    #expect(panels.map(\.id) == [".", "fx-root", "folder:scopes", "folder:tools"])
  }

  @Test func aFolderRowIsNamedByItsOwnNameNotItsPath() {
    let panels = HarnessScreen.listPanels(groups(["a/b/ms"]))
    #expect(shape(panels) == [["folder:a@0", "folder:a/b@1", "a/b/ms@2"]])
    #expect(panels[0].rows[1].item == .folder(path: "a/b", name: "b"))
    #expect(panels[0].rows[2].parents == ["folder:a", "folder:a/b"], "folded by either folder")
  }

  @Test func aMicrospaceHoldingAnotherIsItsFolder() {
    let panels = HarnessScreen.listPanels(groups(["tools", "tools/extra"]))
    #expect(shape(panels) == [["tools@0", "tools/extra@1"]], "no `tools` folder row")
    #expect(panels[0].rows[1].parents == ["tools"], "folded with the microspace")
  }

  @Test func theRootComesFirst() {
    let panels = HarnessScreen.listPanels(groups(["a", "."]))
    #expect(panels.map(\.id) == [".", "a"])
  }

  @Test func aNoMacrospaceWindowsFoldersHaveNoFolderRows() {
    let panels = HarnessScreen.listPanels(
      groups(["/Users/me/fx-agents", "/Users/me/notes"]))
    #expect(shape(panels) == [["/Users/me/fx-agents@0"], ["/Users/me/notes@0"]])
  }

  /// The same in every view: a folder doesn't flip between heading and row.
  @Test(arguments: [AgentFilter.active, .all, .allFiles])
  func theFolderRowStaysInEveryView(view: AgentFilter) {
    let listing = HarnessScreen.listing(
      sessions: [
        HarnessSessionInfo(session: "s1", kind: "agent", location: "tools/a", watchers: 1)
      ],
      mail: [:], inactive: [],
      folders: [
        HarnessMicrospace(location: "tools/a", name: "a"),
        HarnessMicrospace(location: "tools/b", name: "b"),
      ],
      anonymous: false, view: view)
    let panels = HarnessScreen.listPanels(listing.groups)
    #expect(panels.count == 1)
    #expect(panels[0].rows.first?.item == .folder(path: "tools", name: "tools"))
  }

  @Test func scratchMicrospacesArePanelsUnderTheScratchHeading() {
    var scratch = HarnessScreen.LocationGroup(location: "/Users/me/Scratch/s1")
    scratch.folder = HarnessMicrospace(location: "/Users/me/Scratch/s1", name: "s1", scratch: true)
    var scratch2 = HarnessScreen.LocationGroup(location: "/Users/me/Scratch/s2")
    scratch2.folder = HarnessMicrospace(location: "/Users/me/Scratch/s2", name: "s2", scratch: true)
    let panels = HarnessScreen.listPanels(
      [scratch, HarnessScreen.LocationGroup(location: "fx-root"), scratch2])
    #expect(panels.map(\.id) == ["fx-root", scratch.location, scratch2.location], "scratch last")
    #expect(panels.map(\.scratchHeading) == [false, true, false])
  }

  @Test func noMicrospacesNoPanels() {
    #expect(HarnessScreen.listPanels([]).isEmpty)
  }

  // MARK: Directories

  @Test func rowsSitUnderTheirWorkingDirectory() {
    func info(_ id: String) -> HarnessSessionInfo {
      HarnessSessionInfo(session: id, kind: "agent", location: "scopes/a", watchers: 0)
    }
    let cwds: [String: String] = ["s1": ".", "s2": "docs/adr", "s3": "docs", "s5": "docs/adr"]
    let placed = HarnessScreen.placement(of: ["s1", "s2", "s3", "s4", "s5"].map(info)) {
      cwds[$0.session]
    }
    #expect(placed.map(\.id) == ["", "docs", "docs/adr"])
    #expect(placed.map(\.depth) == [0, 1, 2])
    #expect(placed.map(\.heading) == [nil, "docs", "adr"])
    #expect(placed.map { $0.sessions.map(\.session) } == [["s1", "s4"], ["s3"], ["s2", "s5"]])
    // A directory shows only while a session is in it or below it.
    let one = HarnessScreen.placement(of: [info("s1")]) { _ in "docs" }
    #expect(one.map(\.id) == ["", "docs"])
    #expect(HarnessScreen.placement(of: [info("s1")]) { _ in nil }.map(\.id) == [""])
  }

  /// 153922: one row per agent, in its package's folder as the outline places it; the summary's
  /// home and cwd place nothing, so a `cd` or a turn moves no row.
  @Test func anAgentsOneRowSitsInItsPackagesFolder() {
    func info(_ id: String) -> HarnessSessionInfo {
      HarnessSessionInfo(session: id, kind: "agent", location: "a", watchers: 0)
    }
    let sections = NavSections(NavSectionsTests.tree())
    let sessions = ["s-deep", "s2", "s-unknown"].map(info)
    let placed = HarnessScreen.placement(of: sessions) {
      HarnessScreen.place($0.session, outline: sections)
    }
    #expect(placed.map(\.id) == ["", "docs"])
    #expect(placed.map { $0.sessions.map(\.session) } == [["s2", "s-unknown"], ["s-deep"]])
    #expect(placed.flatMap(\.sessions).count == sessions.count, "each agent once")
  }

  @Test func theHeaderSaysTheHomeOnlyWhenItIsntTheRoot() {
    #expect(HarnessRowText.home("tools/fx-x") == "Home: $/tools/fx-x/")
    #expect(HarnessRowText.home(".") == nil)
    #expect(HarnessRowText.home(nil) == nil)
  }

  @Test func aLostOrCopiedAgentsRowSaysSo() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "scopes/a", watchers: 0)
    var lost = HarnessSessionSummary(state: "idle", package: "notes.md.agent")
    lost.lost = true
    let lostRow = HarnessAgentRow(info: info, summary: lost).sidebarRow
    #expect(lostRow.title == "notes.md (lost)")
    #expect(lostRow.leadingIcon == .agent(.idle), "a lost agent keeps its sparkle")
    #expect(lostRow.label.hasPrefix("notes.md (lost), "))
    #expect(
      HarnessRowText.noticeWords(.lost).hasSuffix("Use the Mac to attach it to a file, or detach it."))
    #expect(
      HarnessRowText.noticeWords(.copy).hasSuffix(
        "Use the Mac to make it a new agent or move it to the Bin."))

    var copy = HarnessSessionSummary(state: "idle", package: "engineer.agent")
    copy.copy = true
    let copyRow = HarnessAgentRow(info: info, summary: copy).sidebarRow
    #expect(copyRow.title == "engineer (copy)")
    #expect(copyRow.leadingIcon == .agent(.idle))

    // No notice: the row as it was; the plain title (notifications, Siri) never changes.
    let plain = HarnessSessionSummary(state: "idle", package: "engineer.agent")
    #expect(HarnessAgentRow(info: info, summary: plain).sidebarRow.title == "engineer")
    #expect(HarnessRowText.title(info, lost) == "notes.md")
  }

  @Test func anAttachedAgentIsNamedByItsPackageFolder() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "scopes/a", watchers: 0)
    // Away from its file's row (153922): its package folder's name, not MICA's title.
    var attached = HarnessSessionSummary(state: "idle", title: "Plan")
    attached.package = "docs/notes.md.agent"
    attached.about = "notes.md"
    let row = HarnessAgentRow(info: info, summary: attached).sidebarRow
    #expect(row.title == "notes.md")
    #expect(row.label.hasPrefix("notes.md, attached to docs/notes.md, "))
    #expect(HarnessRowText.title(info, attached) == "notes.md")
    #expect(HarnessRowText.name(HarnessSessionSummary(state: "idle")) == nil)

    // At the microspace's root, the path is the file's name alone.
    attached.package = "notes.md.agent"
    #expect(HarnessRowText.attachedTo(attached) == "attached to notes.md")

    // Lost: its own row, with the notice's suffix.
    attached.lost = true
    #expect(HarnessAgentRow(info: info, summary: attached).sidebarRow.title == "notes.md (lost)")
    #expect(HarnessRowText.attachedTo(attached) == "was attached to notes.md")

    // Detached: its own name, no file.
    var detached = HarnessSessionSummary(state: "idle")
    detached.package = "docs/Untitled 1.agent"
    #expect(HarnessAgentRow(info: info, summary: detached).sidebarRow.title == "Untitled 1")
    #expect(HarnessRowText.attachedTo(detached) == nil)
  }

  @Test func anInactiveLostAgentsRowSaysSo() {
    // Item 084222's lost row, for an agent no session runs: the listing's `lost` gives the
    // suffix, in the row and its spoken label; the phone only shows it (D5).
    let lost = HarnessConversation(
      location: "scopes/a", id: "docs/notes.md.agent", stamp: "20261202-090000",
      short: "notes.md", package: "docs/notes.md.agent", lost: true)
    let row = HarnessInactiveRow(conversation: lost).sidebarRow
    #expect(row.title == "notes.md (lost)")
    #expect(row.label.hasPrefix("notes.md (lost), "))
    #expect(lost.packageNotice == .lost)

    // Not lost: the plain name.
    var found = lost
    found.lost = false
    #expect(HarnessInactiveRow(conversation: found).sidebarRow.title == "notes.md")
    #expect(HarnessRowText.inactiveTitle(found) == "notes.md")
  }

  @Test func aPullToRefreshScansOnlyWhereTheHubOffersIt() {
    let items = [
      HarnessMicrospace(location: "scopes/a", name: "a"),
      HarnessMicrospace(location: "/tmp/plain", name: "plain", plain: true),
    ]
    #expect(HarnessConnection.rescanLocations(items, canRescan: true) == ["scopes/a"])
    #expect(HarnessConnection.rescanLocations(items, canRescan: false).isEmpty)
    #expect(HarnessConnection.rescanLocations(nil, canRescan: true).isEmpty)
  }

  // MARK: Fixed row slots (item 023946)

  /// Where `row`'s slots are laid out in a list 390 points wide, in global coordinates.
  private func slots(_ row: HarnessSidebarRow) throws -> [RowSlot: CGRect] {
    var found: [RowSlot: CGRect] = [:]
    var row = row
    row.slotFrames = { found[$0] = $1 }
    let host = UIHostingController(rootView: row.frame(width: 390))
    host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 80)
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = host.view.frame
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    return found
  }

  private func same(_ a: CGFloat?, _ b: CGFloat?) -> Bool {
    guard let a, let b else { return false }
    return abs(a - b) < 0.01
  }

  /// 013635: an agent's row is its icon and name alone (the list adds the chat button and the
  /// chevron), so a long name isn't cut short by the mail, time and marks.
  @Test func anAgentRowDrawsNoSlotsAndMarks() throws {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1)
    let busy = HarnessSessionSummary(state: "working", isStarred: true)
    #expect(HarnessAgentRow(info: info, summary: busy).sidebarRow.minimal)
    #expect(HarnessInactiveRow(conversation: HarnessConversation(
      location: "ms", id: "2026-11-29-101010+1100-tabs", stamp: "2026-11-29-101010+1100",
      short: "tabs")).sidebarRow.minimal)
    var row = HarnessAgentRow(info: info, summary: busy).sidebarRow
    row.slotFrames = { _, _ in }
    #expect(try slots(row).isEmpty, "no mail, time or background slot")
    #expect(!HarnessSidebarRow(title: "a", status: .idle, label: "a").minimal, "file and other rows are as they were")
  }

  /// 034448: after the name, as FXMacroscope's: the cup, the envelope, the star last; an
  /// agent row has no slot for the mail, and its long name wraps instead of being cut at 1 line.
  @Test func anAgentRowShowsTheMacsMarksAfterItsName() throws {
    let mark = try #require(MailRecipientMark(conversation: "a", recipient: "a", nominated: true))
    func row(mail: Int? = nil, recipient: MailRecipientMark? = nil, minimal: Bool = true)
      -> HarnessSidebarRow
    {
      HarnessSidebarRow(
        title: "coord-analysis", mail: mail, recipientMark: recipient, status: .idle,
        label: "coord-analysis", dismissed: true, starred: true, staysAwake: true,
        minimal: minimal)
    }
    #expect(
      row(mail: 2).shownMarks == [.staysAwake, .mail("envelope.fill"), .star], "waiting mail: filled")
    #expect(
      row(recipient: mark).shownMarks == [.staysAwake, .mail(MailRecipientMark.followed.symbol), .star],
      "the receiver: outlined")
    #expect(
      row(mail: 2, recipient: mark).shownMarks
        == [.staysAwake, .mail(MailRecipientMark.followed.symbol), .mail("envelope.fill"), .star],
      "the receiver with mail waiting: both envelopes, as the Mac's")
    #expect(row().shownMarks == [.staysAwake, .star], "no mail, no envelope; no dismissed bell")
    #expect(
      row(mail: 2, minimal: false).shownMarks == [.staysAwake, .dismissed, .star],
      "a full row keeps its mail in the slot, and its bell")
    #expect(HarnessSidebarRow.minimalTitleLines == 2)
  }

  @Test func theMailAndTimeKeepTheirPlaceWithAndWithoutEachMark() throws {
    let active = Date().addingTimeInterval(-300)
    let mark = try #require(MailRecipientMark(conversation: "a", recipient: "a", nominated: true))
    func row(
      mail: Int? = nil, recipient: MailRecipientMark? = nil, background: Int = 0,
      starred: Bool = false, staysAwake: Bool = false, dismissed: Bool = false,
      lastActive: Date? = active
    ) -> HarnessSidebarRow {
      HarnessSidebarRow(
        title: "engineer", mail: mail, recipientMark: recipient, lastActive: lastActive,
        status: .idle, label: "engineer", dismissed: dismissed, background: background,
        starred: starred, staysAwake: staysAwake)
    }
    let bare = try slots(row())
    #expect(Set(bare.keys) == Set(RowSlot.allCases), "every slot was laid out")
    #expect(bare[.time, default: .zero].width > 0, "the time slot has its width")
    let marked: [(String, HarnessSidebarRow)] = [
      ("unread mail", row(mail: 3)), ("the receiver", row(recipient: mark)),
      ("background commands", row(background: 12)), ("starred", row(starred: true)),
      ("stays awake", row(staysAwake: true)),
      ("dismissed", row(dismissed: true)), ("no time", row(lastActive: nil)),
      (
        "every mark",
        row(mail: 1, recipient: mark, background: 2, starred: true, staysAwake: true, dismissed: true)
      ),
    ]
    for (what, row) in marked {
      let laidOut = try slots(row)
      // The mail column is what a background badge would push; the time is rightmost.
      // Within a hundredth of a point: layout sums fractions, so the same place can differ
      // in the last bits of a CGFloat.
      for slot in [RowSlot.mail, .time] {
        #expect(same(laidOut[slot]?.minX, bare[slot]?.minX), "\(what): the \(slot) slot moved")
        #expect(same(laidOut[slot]?.width, bare[slot]?.width), "\(what): the \(slot) slot's width changed")
      }
    }
  }

  /// The receiver is an outline, nominated or followed, as on the Mac; only waiting mail is
  /// a filled envelope, so a nominated receiver never looks like unread mail (review of
  /// 483f4b0).
  @Test func aNominatedReceiverDoesNotLookLikeUnreadMail() throws {
    let nominated = try #require(MailRecipientMark(conversation: "a", recipient: "a", nominated: true))
    let followed = try #require(MailRecipientMark(conversation: "a", recipient: "a", nominated: false))
    let unread = HarnessSidebarRow.mailSymbol(mail: 2, recipient: nil)
    #expect(unread == HarnessSidebarRow.unreadMailSymbol)
    #expect(HarnessSidebarRow.mailSymbol(mail: nil, recipient: nominated) != unread)
    #expect(HarnessSidebarRow.mailSymbol(mail: 0, recipient: nominated) == MailRecipientMark.followed.symbol)
    #expect(HarnessSidebarRow.mailSymbol(mail: nil, recipient: followed) == MailRecipientMark.followed.symbol)
    #expect(HarnessSidebarRow.mailSymbol(mail: 1, recipient: nominated) == unread, "mail wins")
    #expect(HarnessSidebarRow.mailSymbol(mail: nil, recipient: nil) == nil)
    #expect(
      HarnessSidebarRow.label("engineer", recipientMark: nominated).contains("nominated"),
      "still said")
  }
}
