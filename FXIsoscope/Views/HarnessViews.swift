import EditorCore
import MacroHarness
import MacsRemoteAPI
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI
import UIKit

/// The root screen on the harness path: the current shared window's screen
/// (`AppState.currentWindow`), or with none paired yet, a way to add one; or, when
/// "On this iPhone" is the window on screen, the nanoagents' list.
struct CurrentWindowView: View {
  @Environment(AppState.self) private var state
  let addWindow: () -> Void
  /// Opens Settings (the nano window's empty state points there).
  var openSettings: () -> Void = {}

  var body: some View {
    if state.showsNano {
      NanoWindowScreen(openSettings: openSettings)
        .id(NanoAgents.windowID)
    } else if let window = state.currentWindow {
      HarnessScreen(ref: HarnessRef(pairingID: window.id))
        // A fresh screen (its alerts and dialogs) for each window.
        .id(window.id)
    } else if let scratch = state.currentScratch {
      // A Mac's Scratch window, when none of its shared windows is the scratch macrospace's own.
      HarnessScreen(ref: HarnessRef(pairingID: scratch.id))
        .id(scratch.id)
    } else {
      ContentUnavailableView {
        Label("No Shared Window", systemImage: "macbook.and.iphone")
      } description: {
        Text(
          "On the Mac, share a window (the router button under its navigation column), then scan "
            + "the QR code it shows.")
      } actions: {
        Button("Add a Shared Window", action: addWindow)
          .buttonStyle(.borderedProminent)
      }
    }
  }
}

/// A window's state on the switcher's card: the macrospace's roll-up, as its heading draws
/// it (roll-up looks isos-1, 014302), or a dimmed `wifi.slash` while it's not connected.
struct HarnessWindowIcon: View {
  let harness: HarnessConnection

  /// The card's state: the macrospace's roll-up, Starting then Unknown until the agents are
  /// listed (isos-2, 074106); nil while the window isn't connected.
  static func state(of harness: HarnessConnection) -> NavState? {
    guard harness.status.isOnline else { return nil }
    return HarnessScreen.macrospaceShown(of: harness)
  }

  var body: some View {
    if let state = Self.state(of: harness) {
      MacrospaceIconView(look: state.look, textStyle: .body, animates: !DemoScenario.uiTesting)
        .accessibilityHidden(false)
        .accessibilityLabel(state.name)
    } else {
      StateIcon(symbol: "wifi.slash", color: .secondary)
    }
  }
}

/// The orange count of what waits on the user; nothing when it's 0.
struct WaitingCount: View {
  let count: Int

  var body: some View {
    if count > 0 {
      Text("\(count)")
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.orange))
        .accessibilityLabel("\(count) waiting")
    }
  }
}

struct HarnessStatusDot: View {
  let status: HarnessConnection.Status

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 7, height: 7)
      .accessibilityLabel(status.explanation)
  }

  private var color: Color {
    switch status {
    case .online: .green
    case .connecting, .suspended: .gray
    case .reconnecting: .yellow
    case .unauthorized, .notHarness, .incompatible: .red
    }
  }
}

/// The kinds of session the phone starts.
enum NewSessionKind: String, Identifiable {
  case agent
  var id: String { rawValue }

  var title: String { "New Agent" }

  var systemImage: String { "sparkles" }
}

/// One harness's sessions, by location, each row live from its summary: agent sessions
/// open their transcript, terminals their terminal; the mover isn't listed, nor the
/// macrospace's root (12 Nov). A viewer (a read-only view of one file) is a row in its file's
/// microspace, after the sessions: the file's name and its format's icon, no status, grey
/// while the file is missing; it opens the file, and a swipe closes it for everyone
/// (`stop`, the one thing that closes a viewer). Mail the harness can't post (`mail-waiting`) is marked in its
/// microspace's section, above the sessions; the microspace's inactive conversations
/// (fx-macroharness 0.11.0) follow them, as the window's view (Sessions, Microspaces, Conversations)
/// lists them, and tapping one resumes it. Each microspace's header offers a new agent
/// session or terminal there; there's no
/// + at the top (the user, arch backlog 20261108103648): the switcher's button is there.
/// The "(no macrospace)" window (an anonymous harness) has a section for every folder it
/// lists, empty or not, each by its name with its icon, kept live by the broadcast; it has
/// no mail and no mover.
/// Sessions started or resumed here are pushed onto the root's stack, so the window keeps
/// them when the user switches away and back.
struct HarnessScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  let ref: HarnessRef
  /// The level this screen shows (145158): a microspace's own rows, or one of its folders'.
  /// Nil on the macrospace screen, the window's root, which lists each microspace as a heading
  /// over a few of its rows.
  var level: HarnessLevelRef? = nil
  /// The scratch window's Notes screen (083040): its notes alone, pushed by the Notes row, as
  /// a folder's screen is by its row (no fold inside a group).
  var notes = false

  /// The window's own screen, the macrospace's: no level, not the Notes screen.
  private var isRoot: Bool { level == nil && !notes }

  @State private var starting = false
  /// Bumped when an agent's idle linger ends, so the list is worked out again (154511).
  @State private var idleTick = 0
  /// Sessions whose wake (a resume) is out: a start can wait minutes for a busy hub (092511),
  /// so a second Wake for the same one isn't run while the first is.
  @State private var waking: Set<HarnessSessionID> = []
  /// The list has scrolled far enough that the large title has shrunk into the toolbar.
  @State private var titleCollapsed = false
  /// The judder diagnostics' switches (145432), read when the screen shows; the last offset logged.
  @State private var judder = TitleJudderDiagnostics.current()
  @State private var lastLoggedOffset: CGFloat?
  /// How far the list is pulled down past its top (the rubber band); the filter row follows it.
  @State private var filterPull: CGFloat = 0
  /// How far the list scrolls before the large title has collapsed into the toolbar.
  nonisolated static let titleCollapseOffset: CGFloat = 44
  /// How far back up the list scrolls before the title expands again: below the collapse point,
  /// so a nudge across it doesn't flip the title back (145432).
  nonisolated static let titleExpandOffset: CGFloat = 36
  /// The top inset when the list rests at its top, sampled only there: the system shrinks the
  /// live inset as the title collapses, which fed back into the flag (145432).
  @State private var restInset: CGFloat?

  /// Whether the title is collapsed: it collapses past `titleCollapseOffset` and expands again
  /// only below `titleExpandOffset`; between the two it stays as `previous`. With no rest inset
  /// yet, it is not collapsed.
  nonisolated static func titleCollapsed(offset: CGFloat, restInset: CGFloat?, previous: Bool)
    -> Bool
  {
    guard let restInset else { return false }
    let total = offset + restInset
    if total > titleCollapseOffset { return true }
    if total < titleExpandOffset { return false }
    return previous
  }
  @State private var failure: String?
  /// The tree files whose viewer is being opened (`location:path`), each shown as opening.
  @State private var openingFiles: Set<String> = []
  /// The inactive rows shown when the hidden line was tapped: set by the tap, taken by the
  /// view's change, which then scrolls to the first newly shown (isos-6b).
  @State private var shownBeforeHiddenTap: Set<String>?
  /// The tree's links whose line (where each leads) a tap has shown, as `location:path`.
  @State private var shownLinks: Set<String> = []
  @State private var stopping: HarnessSessionInfo?
  @State private var deleting: ConversationTarget?
  /// Rename…'s alert: the conversation, and the field's text.
  @State private var renaming: RenameTarget?
  @State private var renameText = ""
  /// "Renames at its next prompt", shown under the list a while after a pending rename.
  @State private var renameNote: RenameNote?
  @State private var restartFlow = RestartFlow()
  /// New Microspace…'s sheet, and where its browser starts.
  @State private var newMicrospace: NewMicrospaceStart?
  /// A microspace just made, to scroll to once the harness's `microspaces-changed` lists it.
  @State private var madeMicrospace: String?
  /// How far a microspace's rows sit in from its group row: the rows' icon column, so a
  /// nested row starts under its parent's icon, growing with Dynamic Type (isos-8, arch
  /// item 20261127044935).
  @ScaledMetric(relativeTo: .body) private var indent: CGFloat = HarnessSidebarRow.iconColumn

  /// The Scratch entry this screen shows, when `ref` is a Mac's Scratch id (`ScratchEntry`): its
  /// list is the scratch rows alone, read through the entry's window.
  private var entry: ScratchEntry? {
    state.scratchMac(forWindow: ref.pairingID).flatMap { state.scratchEntry(onMac: $0.id) }
  }

  private var scratchOnly: Bool { entry != nil }

  /// The Scratch rows as last listed (`StoredScratchRows`), shown until the reader lists.
  private var stored: StoredScratchRows? { entry?.stored }

  /// Whether the rows shown are the stored ones: nothing acts on them (074814).
  private var showsStored: Bool { entry?.showsStored == true }

  /// The width of the tap over an agent row's state icon (041820): the icon's column, the
  /// least a finger can hit.
  nonisolated static let iconTapWidth: CGFloat = 44
  /// And its height: the row's least tap target, as the bubble's.
  nonisolated static let iconTapHeight: CGFloat = 44

  nonisolated static func sessionRowID(_ session: HarnessSessionID) -> String {
    "session-row:" + session
  }

  /// An inactive conversation's row, by its `rowKey`.
  nonisolated static func inactiveRowID(_ rowKey: String) -> String {
    "inactive-row:" + rowKey
  }

  /// The inactive conversations a listing shows, by `rowKey`.
  nonisolated static func inactiveKeys(_ listing: Listing) -> Set<String> {
    Set(listing.groups.flatMap { $0.inactive.map(\.rowKey) })
  }

  /// The row a tap on "N inactive agents hidden" scrolls to (isos-6b, item 230657): the
  /// first inactive conversation `listing` shows that wasn't shown before, in list order. A
  /// folded microspace draws none of its rows, so its are passed over.
  nonisolated static func firstNewlyShown(
    in listing: Listing, shownBefore: Set<String>, isFolded: (String) -> Bool = { _ in false }
  ) -> String? {
    for group in listing.groups where !isFolded(group.location) {
      if let new = group.inactive.first(where: { !shownBefore.contains($0.rowKey) }) {
        return inactiveRowID(new.rowKey)
      }
    }
    return nil
  }

  /// The row a change of level keeps in view, if the new level lists it: the selected
  /// session's, else the nearest listed ancestor, its microspace's.
  nonisolated static func anchorRow(
    for info: HarnessSessionInfo?, in listing: Listing
  ) -> String? {
    guard let info else { return nil }
    if listing.groups.contains(where: {
      $0.sessions.contains { $0.session == info.session }
        || $0.attachedAgents.contains { $0.session == info.session }
    }) {
      return sessionRowID(info.session)
    }
    if listing.groups.contains(where: { $0.location == info.location }) {
      return microspaceRowID(info.location)
    }
    return nil
  }

  /// The agent this list treats as selected (Selected lists it alone; backlog 042437): the
  /// iPad's detail column's, else the phone's last agent screen's (`selectedSession`).
  private func selection(on harness: HarnessConnection) -> HarnessSessionID? {
    if actions.isSplit, case .agent(let shown)? = actions.selected, shown.pairingID == harness.id {
      return harness.sessions.contains { $0.session == shown.session } ? shown.session : nil
    }
    return state.selectedSession(on: harness)
  }

  /// After the hidden line's tap: the newly shown agents, not the selection, are brought into
  /// view, since the footer sits above the services groups and they would be off screen.
  private func showNewlyShown(
    _ shownBefore: Set<String>, on harness: HarnessConnection, _ proxy: ScrollViewProxy
  ) {
    Task {
      try? await Task.sleep(for: .milliseconds(100))  // the new level is laid out
      let listing = Self.listing(
        of: harness, view: state.filter(window: ref.pairingID), scratchOnly: scratchOnly, stored: stored,
        selected: selection(on: harness), showsIdle: state.showsIdle(window: ref.pairingID))
      let window = ref.pairingID
      guard
        let id = Self.firstNewlyShown(
          in: listing, shownBefore: shownBefore, isFolded: { state.isFolded($0, window: window) })
      else { return }
      withAnimation { proxy.scrollTo(id, anchor: .center) }
    }
  }

  private func keepSelectionInView(on harness: HarnessConnection, _ proxy: ScrollViewProxy) {
    let chosen = selection(on: harness)
    let selected = harness.sessions.first { $0.session == chosen }
    let listing = Self.listing(
      of: harness, view: state.filter(window: ref.pairingID), scratchOnly: scratchOnly, stored: stored,
      selected: chosen, showsIdle: state.showsIdle(window: ref.pairingID))
    guard let id = Self.anchorRow(for: selected, in: listing) else { return }
    Task {
      try? await Task.sleep(for: .milliseconds(100))  // the new level is laid out
      proxy.scrollTo(id, anchor: .center)
    }
  }

  var body: some View {
    Group {
      if let harness = entry?.reader ?? state.harness(ref.pairingID) {
        list(harness)
          .sheet(item: $newMicrospace) { start in
            NewMicrospaceSheet(harness: harness, start: start) { location in
              showMade(location, on: harness)
            }
          }
          .overlay(alignment: .bottom) {
            if let deletion = harness.deletion {
              DeletionNotice(text: deletion.text)
                .task(id: deletion.id) {
                  try? await Task.sleep(for: .seconds(4))
                  harness.clearDeletion(deletion.id)
                }
            }
          }
          .animation(.default, value: harness.deletion)
          .overlay(alignment: .bottom) {
            if let renameNote {
              DeletionNotice(
                text: renameNote.text, systemImage: "pencil", identifier: "rename-notice"
              )
              .task(id: renameNote.id) {
                try? await Task.sleep(for: .seconds(4))
                if self.renameNote?.id == renameNote.id { self.renameNote = nil }
              }
            }
          }
          .animation(.default, value: renameNote)
      } else {
        ContentUnavailableView("Not Paired", systemImage: "rectangle.on.rectangle.slash")
      }
    }
    .restartAlerts(restartFlow)
    .alert(
      "Couldn't do that", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
    .confirmationDialog(
      "Stop this agent?", isPresented: Binding(
        get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
      titleVisibility: .visible, presenting: stopping
    ) { info in
      Button(AgentStopItem.stopNow.title, role: .destructive) { stop(info) }
    } message: { info in
      Text(
        info.kind == HarnessKinds.agent
          ? "It stops for everyone watching it, the Mac included."
          : "It stops for everyone watching it, the Mac included. The file stays open.")
    }
    .confirmationDialog(
      deleting?.title ?? "Move the agent to the Bin?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      titleVisibility: .visible, presenting: deleting
    ) { target in
      Button("Move to Bin", role: .destructive) { delete(target) }
    } message: { target in
      Text(target.message)
    }
    .alert(
      renaming?.title ?? "Rename Agent",
      isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
      presenting: renaming
    ) { target in
      TextField("Name", text: $renameText)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityIdentifier("rename-field")
      Button("Rename") { rename(target, to: renameText) }
        .disabled(!RenameTarget.canName(renameText))
      Button("Cancel", role: .cancel) {}
    } message: { target in
      Text(target.message)
    }
  }

  @ViewBuilder private func list(_ harness: HarnessConnection) -> some View {
    ScrollViewReader { proxy in
    List {
      if judder.noSafeAreaBar, isRoot, entry == nil {
        usageStripLink(harness).buttonStyle(.plain)
      }
      if let line = entry?.line {
        // No window of the Mac is connected: said, not an error (the rows are as last listed).
        Section {
          Label(line, systemImage: "wifi.exclamationmark")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("scratch-offline-line")
        }
      } else if !harness.status.isOnline {
        Section {
          // FXMacroscope restarting through its nanovisor: said so, not as an error.
          let note = WindowCard.note(harness: harness, nanovisor: state.nanovisor(of: harness))
          Label(
            note ?? harness.status.explanation,
            systemImage: note == nil ? "wifi.exclamationmark" : "arrow.clockwise")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      let view = state.filter(window: ref.pairingID)
      let listing = Self.listing(
        of: harness, view: view, scratchOnly: scratchOnly, stored: stored, selected: selection(on: harness),
        showsIdle: state.showsIdle(window: ref.pairingID))
      let _ = idleTick  // a linger's end lists the list again
      let groups = listing.groups
      // The filter bar is not a row here: see `.safeAreaInset` below. The usage gauge that
      // headed the list is on the Providers screen now (the Providers row, below).
      // The audit log's warnings above everything (arch's audit log design, "Keeping it
      // beyond the agents' reach"): the red banner when the log was altered.
      // An alarm held stays in sight even when the harness stops listing `audit` (a
      // downgrade, or a log turned off).
      if entry == nil, harness.servesAudit || !harness.audit.alarms.isEmpty,
        AuditWarnings.hasAny(harness)
      {
        Section {
          AuditWarnings(harness: harness)
        }
      }
      // A panel per top-level item (harmonise isos-2): its first row is the item itself, a
      // microspace or a folder, with the Mac's tree inside it; no header text, but Scratch's.
      if notes {
        notesList(listing, on: harness)
      } else if let level {
        // One level per screen (070313): an agent's contents or a folder's rows, under the
        // screen's large title; no trail of the levels above (091655: the back button and its
        // long press name them, as in Files).
        if let agent = level.agent {
          agentSections(agent, on: harness)
        } else {
          levelSection(level, listing: listing, view: view, on: harness)
        }
      } else {
        // The macrospace's Macromail and Resuming, in one list above the first microspace, only
        // while they have news (145158); otherwise they stay with the services, last.
        let news = newsRows(view: view, on: harness)
        if !news.isEmpty {
          Section {
            ForEach(news, id: \.self) { serviceRow($0, on: harness) }
          }
        }
        // A heading per microspace over its list, flat: the folders it sits in are no rows here
        // (145158; the Mac's tree is the sidebar, the phone's is the stack).
        ForEach(Self.listPanels(groups)) { panel in
          ForEach(panel.rows) { row in
            if case .microspace(let group) = row.item {
              microspaceSection(
                group, scratchHeading: panel.scratchHeading && row.id == panel.id, view: view,
                on: harness)
            }
          }
        }
      }
      if isRoot { notesSection(listing, on: harness) }
      if isRoot, harness.status.isOnline && groups.isEmpty {
        if view != .allFiles && !Self.listing(of: harness, view: .allFiles, scratchOnly: scratchOnly, stored: stored).groups.isEmpty {
          // The next filter with rows: All Agents (it lists every microspace, so in practice
          // always), else All Files.
          let next: AgentFilter =
            view < .all
              && !Self.listing(of: harness, view: .all, scratchOnly: scratchOnly, stored: stored).groups.isEmpty
            ? .all : .allFiles
          if view == .attention {
            NothingRunning(
              next: next, title: "Nothing needs you", caption: "No agent needs you."
            ) { state.setFilter(next, window: ref.pairingID) }
          } else if view == .active, !state.showsIdle(window: ref.pairingID),
            !Self.listing(
              of: harness, view: .active, scratchOnly: scratchOnly, stored: stored, showsIdle: true
            ).groups.isEmpty
          {
            // Empty only because idle agents are hidden: say so, and offer them (154511).
            NothingRunning(
              next: next, caption: "Idle agents are hidden.",
              show: { state.setFilter(next, window: ref.pairingID) },
              showIdle: { state.setShowsIdle(true, window: ref.pairingID) })
          } else {
            NothingRunning(next: next) { state.setFilter(next, window: ref.pairingID) }
          }
        } else if entry != nil {
          Text("No scratch agents yet.")
            .foregroundStyle(.secondary)
        } else {
          Text(
            harness.folders.items != nil
              ? (harness.anonymous
                ? "No folders are in this window." : "No microspaces are in this window.")
              : "No agents are active in this window."
          )
          .foregroundStyle(.secondary)
        }
      }
      // A tap shows them: the filter turns from Active to All Agents (arch backlog
      // 20261127085750; harmonise isos-5); the count is the inactive agents Active leaves out.
      if isRoot, view == .active, listing.hidden > 0 {
        Button {
          shownBeforeHiddenTap = Self.inactiveKeys(listing)
          state.setFilter(.all, window: ref.pairingID)
        } label: {
          Text(HarnessRowText.inactiveHidden(listing.hidden))
            .font(.footnote)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("inactive-hidden")
        .accessibilityHint("Shows inactive agents")
      }
      // The services groups, last (item 230657), in `ServicesGroup.listed`'s order.
      if isRoot {
        ForEach(ServicesGroup.listed, id: \.self) { group in
          let news = newsRows(view: view, on: harness)
          servicesSection(
            group, rows: serviceRows(group, view: view, on: harness).filter { !news.contains($0) },
            on: harness)
        }
      }
    }
    .onChange(of: harness.folders.items) { _, _ in scrollToMade(on: harness, proxy) }
    .onChange(of: madeMicrospace) { _, _ in scrollToMade(on: harness, proxy) }
    .onChange(of: state.filter(window: ref.pairingID)) { _, _ in
      if let before = shownBeforeHiddenTap {
        shownBeforeHiddenTap = nil
        showNewlyShown(before, on: harness, proxy)
      } else {
        keepSelectionInView(on: harness, proxy)
      }
    }
    // A switcher card whose only attention is mail: its microspace's own row, shown.
    .onChange(of: state.revealMicrospace, initial: true) { _, reveal in
      guard let reveal, reveal.window == ref.pairingID else { return }
      state.revealMicrospace = nil
      madeMicrospace = reveal.location
    }
    }
    .overlay {
      if starting { ProgressView("Starting…") }
    }
    .task { await harness.conversations.refresh() }
    // A level screen opens its level (`nav-open`) as it shows (145158), once its key is known
    // (a deep link's folder learns it as the level above loads). Keyed on the key, not the
    // tree's version: a screen Back is popping would open its level again as the close
    // changed the tree (`RootView`'s `levelScreens` closes it).
    .task(
      id: "\(level?.hashValue ?? 0)\(level.flatMap { harness.levelKey(for: $0) } ?? "")\(state.showsHidden(window: ref.pairingID))"
    ) {
      guard let level, let key = harness.levelKey(for: level) else { return }
      harness.openLevel(key, showsHidden: state.showsHidden(window: ref.pairingID))
    }
    // The Notes row's notes, listed again as the sessions on notes come and go (a note made
    // on the Mac opens its editor there).
    .task(id: Self.notesKey(of: harness, scratchOnly: scratchOnly)) {
      await Self.refreshNotes(of: harness, scratchOnly: scratchOnly)
    }
    // An idle agent leaves Active once it has rested `AgentFilter.idleLinger` (154511): list
    // again when the next linger ends.
    .task(id: harness.nextIdleLingerEnd()) {
      guard let end = harness.nextIdleLingerEnd() else { return }
      try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow) + 0.2))
      if !Task.isCancelled { idleTick += 1 }
    }
    .refreshable {
      async let list: Void = harness.refreshList()
      async let conversations = harness.conversations.refresh()
      async let folders = harness.folders.refresh()
      async let notes: Void = Self.refreshNotes(of: harness, scratchOnly: scratchOnly)
      // The hub scans for agent packages again (`rescan`), where it offers it: a lost
      // agent's file found, a copy seen; the sessions it refreshes come as events.
      async let scan: Void = harness.rescanMicrospaces()
      _ = await (list, conversations, folders, notes, scan)
    }
    // The plain system title (091655), as Files has it: no swatch before the name. As a
    // `.principal` item it left the large-title row empty; as a `.largeTitle` item iOS 26
    // left it out of the accessibility tree. The band behind the filter bar shows the colour.
    .toolbar {
      // The one filter (144916): the top level and folder levels, not an agent's screen or Notes.
      if !notes && level?.agent == nil {
        ToolbarItem(placement: .topBarTrailing) {
          Menu("Filter", systemImage: "line.3.horizontal.decrease.circle") {
            Picker("Show", selection: state.filterBinding(window: ref.pairingID)) {
              ForEach(AgentFilter.phoneFilters, id: \.self) { filter in
                Text(filter.phoneTitle).tag(filter)
              }
            }
            // As the Mac's View > Show Idle Agents (154511, 003050). The title stays put: a
            // ticked toggle titled "Hide" would read backwards, as Show Hidden Files does.
            Toggle("Show Idle Agents", isOn: state.showsIdleBinding(window: ref.pairingID))
              .accessibilityIdentifier("show-idle-agents")
          }
          .accessibilityIdentifier("level-filter")
          // The label carries the filter too ("Filter, Active agents"): a toolbar Menu's
          // button kept the identifier but not the value in the bundle's UI run (144916).
          .accessibilityLabel("Filter, \(state.filter(window: ref.pairingID).phoneTitle)")
          .accessibilityValue(state.filter(window: ref.pairingID).phoneTitle)
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Menu("Window Options", systemImage: "ellipsis.circle") {
          if notes {
            newScratchNoteButton(on: harness)
          } else if level == nil {
            newScratchButton(on: harness)
            if Self.isScratchHere(harness, scratchOnly: scratchOnly) {
              newScratchNoteButton(on: harness)
            }
            if entry == nil {
              newMicrospaceButton(in: nil, on: harness)
            }
          }
          // The phone's twins of the Mac's View › Show Hidden Files (per window, harmonise
          // isos-5) and Show Services (for every window): checkmark items. A Scratch entry has
          // no services to show.
          Divider()
          Toggle("Show Hidden Files", isOn: state.showsHiddenBinding(window: ref.pairingID))
            .accessibilityIdentifier("show-hidden-files")
          if isRoot, entry == nil {
            Toggle(
              "Show Services",
              isOn: Binding(
                get: { state.showsServices }, set: { state.setShowsServices($0) }))
          }
        }
      }
    }
    // The filter bar sits outside the List, pinned above it. As a row it was in the very list
    // each level swaps (new sections, rows loading in, then `keepSelectionInView`'s scroll), so
    // the List reloaded and recycled its cell and the segments' text flickered (17 Nov).
    // Out here it is only redrawn when its own filter changes. Since harmonise isos-4, the
    // Mac's filters in a segmented picker.
    // A level screen has a Filter button in its toolbar instead (145158).
    // The top is one piece (034711, design `2026-12-10-034711-isos-screen-top-design.md`): the
    // row is a `safeAreaBar`, pinned under the toolbar with the toolbar's own look, and the
    // window colour fills it only once the large title has collapsed, as it does the toolbar.
    // The flag flips at two points, not one, and the inset is read only at rest (145432), so
    // the title's collapse can't feed back into the flag.
    .onScrollGeometryChange(for: [CGFloat].self) {
      [$0.contentOffset.y.rounded(), $0.contentInsets.top.rounded()]
    } action: { _, new in
      let offset = new[0]
      let liveInset = new[1]
      if !titleCollapsed, offset + liveInset <= 1, restInset != liveInset { restInset = liveInset }
      let collapsed = Self.titleCollapsed(
        offset: offset, restInset: restInset, previous: titleCollapsed)
      if collapsed != titleCollapsed, !judder.flagFrozen { titleCollapsed = collapsed }
      TitleJudderDiagnostics.log.info(
        TitleJudderDiagnostics.line(
          screen: isRoot ? "root" : (notes ? "notes" : level?.title ?? "entry"),
          previousOffset: lastLoggedOffset, offset: offset, liveInset: liveInset,
          restInset: restInset, collapsed: collapsed, filterPull: filterPull, switches: judder))
      lastLoggedOffset = offset
    }
    // A pull past the top moves the row down with the list, as the search row does in Files
    // (034711): pinned in the safe area it stayed put while the large title bounced down past it.
    .onScrollGeometryChange(for: CGFloat.self) {
      max(0, -($0.contentOffset.y + $0.contentInsets.top))
    } action: { _, pull in
      filterPull = pull
    }
    .diagnosticSafeAreaBar(applies: !judder.noSafeAreaBar) {
      if isRoot, entry == nil {
        // The usage strip (022955) is the bar's only row (144916: the filter pill is gone, the
        // Filter menu has its place); it is the window's figures, so a Scratch entry has none.
        usageStripLink(harness)
        // Plain: outside a List the link tints its label (and the row's chevron) with the accent.
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .modifier(
          WindowColorBand(
            color: harness.windowColor,
            titleCollapsed: titleCollapsed)
        )
        .offset(y: judder.pullHeldAtZero ? 0 : filterPull)
      }
    }
    .navigationTitle(
      notes ? "Notes" : level?.title ?? (entry != nil ? ScratchEntry.title : harness.name))
    // Every screen's name is a large title below the bar, in one place (091655, as Files and
    // Settings): it shrinks into the bar as the list scrolls.
    .navigationBarTitleDisplayMode(.large)
    // The macrospace screen's bar in the window's colour, as the screens below have it
    // (`RootView`), once the title has shrunk into it: shown at rest, it hid the title.
    .windowColorBar(
      window: isRoot && entry == nil ? ref.pairingID : nil, largeTitle: true)
    .onAppear { judder = TitleJudderDiagnostics.current() }
  }

  /// The usage strip's link, in the safe-area bar or (switch C, 145432) the list's first row.
  @ViewBuilder private func usageStripLink(_ harness: HarnessConnection) -> some View {
    DetailLink(.providers(HarnessProvidersRef(pairingID: harness.id))) {
      UsageStripView(
        limits: state.usageLimits, providerReports: state.providerReportsUsageLimits,
        spends: state.usageSpends, accounts: state.claudeAccounts,
        emergency: harness.emergencyStatus)
    }
  }

  /// How much further in each directory level under a microspace sits.
  nonisolated static let depthStep: CGFloat = 16

  /// One stop in a microspace's rows: its root's sessions (depth 0, no heading), then each
  /// subdirectory a session's row is in, and those on the way to one, depth first in name
  /// order (`WorkdirTree`, the Mac's rule: a directory shows only while something is in it
  /// or below it). Each agent has one row, never a ghost: in its package's folder, as maha's
  /// outline places it (`place(_:outline:)`; 153922).
  struct Placement: Identifiable, Equatable {
    /// The directory's path relative to the microspace; empty for the root.
    let id: String
    /// The directory's own name; nil for the root.
    let heading: String?
    /// 0 at the root, 1 for a directory directly under it.
    let depth: Int
    var sessions: [HarnessSessionInfo]
  }

  /// Where `session`'s row shows inside its microspace: its package's folder, from the
  /// outline, which maha places by the package alone (153922). Nil is the microspace root,
  /// also for a session the outline doesn't hold yet. The summary places nothing: no home,
  /// no working directory.
  nonisolated static func place(_ session: HarnessSessionID, outline: NavSections?) -> String? {
    outline?.sessionFolders[session]
  }

  /// The rows by directory: `at` gives each session's directory (a working directory, or a
  /// tree key from `place(_:)`; nil or `.` for the root).
  nonisolated static func placement(
    of sessions: [HarnessSessionInfo], at place: (HarnessSessionInfo) -> String?
  ) -> [Placement] {
    let placed = sessions.map { (info: $0, at: WorkdirTree.key(place($0))) }
    func here(_ path: String?) -> [HarnessSessionInfo] {
      placed.filter { $0.at == path }.map(\.info)
    }
    var result = [Placement(id: "", heading: nil, depth: 0, sessions: here(nil))]
    func walk(_ nodes: [WorkdirTree.Node], depth: Int) {
      for node in nodes {
        result.append(
          Placement(id: node.path, heading: node.name, depth: depth, sessions: here(node.path)))
        walk(node.children, depth: depth + 1)
      }
    }
    walk(WorkdirTree.nodes(workdirs: placed.map(\.at)), depth: 1)
    return result
  }

  /// A services group's section (arch's isos harmonise design, isos-6; item 031111): a plain
  /// section heading, its title alone, then its rows. No icon, no roll-up (each row shows its
  /// own state) and no fold. Not drawn when it has no rows.
  @ViewBuilder private func servicesSection(
    _ group: ServicesGroup, rows: [ServicesGroup.Row], on harness: HarnessConnection
  ) -> some View {
    if !rows.isEmpty {
      Section {
        ForEach(rows, id: \.self) { row in
          serviceRow(row, on: harness)
        }
      } header: {
        ListHeading(title: group.title)
          .accessibilityIdentifier(group.identifier)
      }
      .headerProminence(.increased)
    }
  }

  /// The Macroservices rows with news: Macromail while the mover holds mail, Resuming while the
  /// queue lists anything. They move above the first microspace (D4).
  private func newsRows(view: AgentFilter, on harness: HarnessConnection) -> [ServicesGroup.Row] {
    Self.newsRows(
      of: serviceRows(.macrospace, view: view, on: harness), held: harness.heldMailCount)
  }

  nonisolated static func newsRows(of rows: [ServicesGroup.Row], held: Int?)
    -> [ServicesGroup.Row]
  {
    rows.filter { $0 == .resuming || ($0 == .macromail && (held ?? 0) > 0) }
  }

  /// A group's rows: Omniservices' Pacer, Audit trail and Providers (svc-isos-1, arch's
  /// services groups design); Macroservices' Macromail and Resuming (svc-isos-2), none when it
  /// has neither (an anonymous window with nothing to resume). None for a Scratch entry, nor
  /// with Show Services off (the sidebar rows design).
  private func serviceRows(
    _ group: ServicesGroup, view: AgentFilter, on harness: HarnessConnection
  ) -> [ServicesGroup.Row] {
    switch group {
    case .top:
      ServicesGroup.topRows(
        scratch: entry != nil, servesAudit: harness.servesAudit, view: view,
        shown: state.showsServices)
    case .macrospace:
      ServicesGroup.macrospaceRows(
        scratch: entry != nil, anonymous: harness.anonymous,
        resuming: ResumeStripContent(harness.resumeQueue) != nil, view: view,
        shown: state.showsServices)
    }
  }

  private func providersRow(on harness: HarnessConnection) -> ProvidersRow {
    ProvidersRowView.row(
      accounts: state.claudeAccounts, limits: state.usageLimits,
      emergency: harness.emergencyStatus)
  }

  /// One service's row in its group.
  @ViewBuilder private func serviceRow(_ row: ServicesGroup.Row, on harness: HarnessConnection)
    -> some View
  {
    switch row {
    case .pacer:
      // The Pacer (arch's `docs/2026-11-29-pacer-entity-design.md`): always there, anonymous
      // too ("Don't hide what is usually there"), its long-press menu the Pace menu. The
      // row's words follow the pacer's events, not the clock; the screen's tick.
      let pane = harness.pacerPane(
        limits: state.usageLimits, spends: state.usageSpends, now: .now)
      DetailLink(.pacer(HarnessPacerRef(pairingID: harness.id))) {
        PacerRowView(pane: pane, state: PacerRowView.state(harness.pacing))
      }
      .contextMenu {
        PaceMenuItems.items(pane, policy: harness.pacing?.policy) { harness.setPacing($0) }
      }
      .accessibilityIdentifier("pacer-row")
    case .audit:
      // The Audit trail (arch's audit trail design, "Both apps: one entry"): one row in place
      // of Reports and the Audit log, badged with what is new since either app last opened it.
      DetailLink(.audit(HarnessAuditRef(pairingID: harness.id))) {
        AuditRow(
          state: AuditRow.state(
            kept: harness.servesAudit, alarms: harness.audit.alarms,
            chain: harness.audit.chain, unseen: harness.audit.unseen),
          unseen: harness.audit.unseen)
      }
      .accessibilityIdentifier("audit-row")
    case .providers:
      // Providers (arch's `docs/2026-11-29-providers-item-design.md`): the active account and
      // the window that limits it, or the window's agents on the emergency provider; always
      // there, anonymous too, greyed with no figures.
      DetailLink(.providers(HarnessProvidersRef(pairingID: harness.id))) {
        ProvidersRowView(row: providersRow(on: harness))
      }
      .accessibilityIdentifier("providers-row")
    case .macromail:
      // The window's Macromail (arch's phone-mail design): the macrospace's own; an
      // anonymous window has none (`ServicesGroup.macrospaceRows`).
      DetailLink(.macromail(HarnessMacromailRef(pairingID: harness.id))) {
        MacromailRow(state: harness.macromailState)
      }
      .accessibilityIdentifier("macromail-row")
    case .resuming:
      // The harness's resume queue after a relaunch (arch's resume design, "The Mac and the
      // phone"; backlog 110447): one Resuming entry opening its own view; only while the
      // queue lists anything; a Scratch entry's backing harness keeps it to its own window.
      if let resume = ResumeStripContent(harness.resumeQueue) {
        DetailLink(.resuming(HarnessResumeRef(pairingID: harness.id))) {
          ResumingRow(state: resume.state)
        }
        .accessibilityIdentifier("resuming-row")
      }
    }
  }

  /// A microspace's section on the macrospace screen (145158): its heading, then one rounded
  /// list of all its rows (070313 dropped the five-row preview and its "Show all").
  /// A scratch microspace's first carries the Scratch heading and its New Scratch button.
  @ViewBuilder private func microspaceSection(
    _ group: LocationGroup, scratchHeading: Bool, view: AgentFilter, on harness: HarnessConnection
  ) -> some View {
    let showsHidden = state.showsHidden(window: ref.pairingID)
    Section {
      let top = HarnessLevelRef(
        pairingID: ref.pairingID, location: group.location, key: nil, path: "",
        title: HarnessLocation.heading(
          group.location, folder: group.folder, macrospace: harness.name
        ).name)
      levelRows(group, level: top, view: view, limit: nil, on: harness)
    } header: {
      VStack(alignment: .leading, spacing: 4) {
        if scratchHeading {
          HStack {
            ListHeading(title: "Scratch")
              .accessibilityIdentifier("folder:" + Self.scratchID)
            Spacer()
            newScratchButton(on: harness)
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .accessibilityIdentifier("new-scratch-section")
          }
        }
        microspaceHeading(group, on: harness)
          .task(id: "\(view.rawValue)\(showsHidden)\(harness.outline != nil)") {
            harness.showLevel(
              microspace: group.location, shown: view.showsFileTree, showsHidden: showsHidden)
          }
      }
    }
    // The Files app's section heading (091655): larger, bold, the primary colour.
    .headerProminence(.increased)
  }

  /// A microspace's heading: its name over the list, as a section heading of the Files app
  /// (091655): its own casing, the section's increased prominence, no icon; then its + menu.
  /// VoiceOver still reads its roll-up (navigation states isos-3): Starting, then Unknown
  /// while the harness hasn't listed its agents (`shown`); each row shows its own state.
  @ViewBuilder private func microspaceHeading(_ group: LocationGroup, on harness: HarnessConnection)
    -> some View
  {
    let heading = HarnessLocation.heading(
      group.location, folder: group.folder, macrospace: harness.name)
    let rollUp =
      Self.isMacrospace(heading)
      ? Self.macrospaceShown(of: harness) : Self.shown(group.state, unlisted: harness.unlisted())
    HStack(spacing: 8) {
      Text(heading.name)
        .textCase(nil)
        .lineLimit(1).truncationMode(.middle)
        .accessibilityLabel("\(heading.name), \(rollUp.words)")
        .accessibilityIdentifier("microspace:" + group.location)
        .contentShape(Rectangle())
        .contextMenu {
          microspaceMenu(group, on: harness)
        }
        .layoutPriority(1)
      Spacer(minLength: 8)
      if group.location != Self.root || harness.anonymous {
        Menu("New Agent", systemImage: "plus.circle") {
          ForEach([NewSessionKind.agent]) { kind in
            Button(kind.title, systemImage: kind.systemImage) {
              start(kind, at: group.location)
            }
          }
          newMicrospaceButton(in: Self.parentFolder(of: group.location), on: harness)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(starting || !harness.status.isOnline)
        .accessibilityLabel("New Agent in \(heading.name)")
      }
    }
    .id(Self.microspaceRowID(group.location))
  }

  /// A microspace heading's long-press menu, in the Mac's groups (harmonise isos-7): New Agent
  /// (as its + menu), then New Microspace. Each only when it can act (D1, 231939); the +
  /// menu keeps them greyed, as a menu bar does.
  @ViewBuilder private func microspaceMenu(_ group: LocationGroup, on harness: HarnessConnection)
    -> some View
  {
    if group.location != Self.root || harness.anonymous, !starting, harness.status.isOnline {
      Section {
        Button(NewSessionKind.agent.title, systemImage: NewSessionKind.agent.systemImage) {
          start(.agent, at: group.location)
        }
      }
    }
    Section {
      newMicrospaceButton(
        in: Self.parentFolder(of: group.location), on: harness, hidingGreyed: true)
    }
  }

  /// The folder a microspace sits in (nil at the macrospace's root): where New Microspace…
  /// starts its browser, so the menu of the folder row that 145158 removed lives on its
  /// microspaces' headings.
  nonisolated static func parentFolder(of location: String) -> String? {
    let parent = (location as NSString).deletingLastPathComponent
    return parent.isEmpty || parent == "." || parent == "/" ? nil : parent
  }

  nonisolated static func microspaceRowID(_ location: String) -> String {
    "microspace-row:" + location
  }

  /// A level screen's rows (145158): the microspace's or the folder's, as the macrospace
  /// screen's list shows them, all of them. A level whose microspace the filter no longer
  /// lists says so.
  @ViewBuilder private func levelSection(
    _ level: HarnessLevelRef, listing: Listing, view: AgentFilter, on harness: HarnessConnection
  ) -> some View {
    if let group = listing.groups.first(where: { $0.location == level.location }) {
      Section {
        levelRows(group, level: level, view: view, limit: nil, on: harness)
      }
    } else if harness.status.isOnline {
      Section {
        Text(
          view == .allFiles
            ? "Nothing is here."
            : view == .attention
              ? "Nothing here needs you." : "No \(view.phoneTitle.lowercased()) here."
        )
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("level-empty")
      }
    }
  }

  /// An agent's screen (070313), one level as the Files app has it: its conversation first
  /// (what a tap on its row opened before), then its shells and its reminders, each a section
  /// of its own (`agentScreenSections`). The agents it started are not listed here (013930):
  /// they are rows of their own in the folder's list. An agent that has ended says so.
  @ViewBuilder private func agentSections(
    _ session: HarnessSessionID, on harness: HarnessConnection
  ) -> some View {
    if let info = harness.sessions.first(where: { $0.session == session }) {
      let summary = harness.summary(session)
      Section {
        DetailLink(.agent(HarnessSessionRef(pairingID: harness.id, session: session))) {
          Label("Conversation", systemImage: "text.bubble")
        }
        .accessibilityIdentifier("agent-conversation")
      }
      let sections = Self.agentScreenSections(
        shells: !ShellCommandPresentation.agentShells(summary).isEmpty,
        reminders: !harness.reminders(forStamp: summary?.conversation).isEmpty)
      if sections.contains(.shells) {
        Section("Shells") {
          shellRows(session, on: harness)
        }
      }
      if sections.contains(.reminders) {
        Section("Reminders") {
          reminderRows(
            stamp: summary?.conversation, location: summary?.microspace ?? info.location,
            on: harness)
        }
      }
    } else {
      Section {
        Text("This agent has ended.")
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("agent-ended")
      }
    }
  }

  /// The sections of a running agent's screen, in order: only its own things, never other
  /// agents (013930: a chevron that listed the agents it started read as a list "below" it).
  enum AgentScreenSection: Equatable { case conversation, shells, reminders }

  nonisolated static func agentScreenSections(shells: Bool, reminders: Bool)
    -> [AgentScreenSection]
  {
    [.conversation] + (shells ? [.shells] : []) + (reminders ? [.reminders] : [])
  }

  /// What `level` of `group` lists in `view`, at most `limit` rows (nil: all): in the file views
  /// the folder's agents, files and folders, one level; in the others a flat list of every agent
  /// of the microspace, which has no folders to push.
  @ViewBuilder private func levelRows(
    _ group: LocationGroup, level: HarnessLevelRef, view: AgentFilter, limit: Int?,
    on harness: HarnessConnection
  ) -> some View {
    let content = Self.levelContent(
      group, path: level.path, view: view, outline: harness.outline,
      treeRows: view.showsFileTree ? fileTreeRows(group, level: level, on: harness) : [],
      sharedScratch: group.location == Self.sharedScratch(of: harness, scratchOnly: scratchOnly),
      limit: limit)
    contents(group, content: content, on: harness)
    if view.showsFileTree {
      tree(group, level: level, content: content, on: harness)
    }
  }

  /// A folder's row on a level screen: its icon in the roll-up of the agents under it, its name
  /// and a › that pushes the folder's own screen.
  @ViewBuilder private func folderLink(
    name: String, path: String, key: String, in level: HarnessLevelRef, hidden: Bool,
    on harness: HarnessConnection
  ) -> some View {
    let rollUp = Self.shown(
      Self.folderRollUp(
        location: level.location, path: path, sessions: harness.sessions,
        summaries: harness.summaries, outline: harness.outline),
      unlisted: harness.unlisted())
    NavigationLink(value: level.folder(name: name, path: path, key: key)) {
      HStack(spacing: 8) {
        HeadingIconView(icon: .symbol("folder"), textStyle: .body, look: rollUp.look)
          .frame(width: indent)
        Text(name).lineLimit(1).truncationMode(.middle)
          .layoutPriority(1)
        Spacer(minLength: 8)
      }
    }
    .opacity(hidden ? Self.hiddenOpacity : 1)
    .accessibilityLabel("\(name), folder, \(rollUp.words)")
    .accessibilityIdentifier("browse-folder:\(level.location):\(path)")
  }

  /// What the agents under the folder `path` of a microspace put into its roll-up: the highest
  /// state of their rows and their shells (`rollUpLevels`), Off with none. Files carry none.
  nonisolated static func folderRollUp(
    location: String, path: String, sessions: [HarnessSessionInfo],
    summaries: [HarnessSessionID: HarnessSessionSummary], outline: NavSections? = nil
  ) -> NavState {
    let levels = sessions
      .filter { $0.location == location && DrillRows.isUnder(Self.place($0.session, outline: outline), folder: path) }
      .flatMap { rollUpLevels($0, summary: summaries[$0.session] ?? $0.summary) }
    return NavRollUp.highest(levels: levels)
  }

  /// A folder's fold key: never a microspace's location, which is its own.
  nonisolated static func folderFoldKey(_ path: String) -> String {
    "folder:" + path
  }

  nonisolated static func folderRowID(_ path: String) -> String {
    "folder-row:" + path
  }

  /// New Microspace… (fx-macroharness 1.6.0), as the Mac's File menu and its root and
  /// folder rows' menus: the folder browser from `location` (nil: the macrospace's root).
  /// A macrospace's window only: an anonymous harness has no macrospace, and no mail.
  @ViewBuilder private func newMicrospaceButton(
    in location: String?, on harness: HarnessConnection, hidingGreyed: Bool = false
  ) -> some View {
    if !harness.anonymous, !(hidingGreyed && !harness.status.isOnline) {
      Button("New Microspace…", systemImage: "plus.rectangle.on.folder") {
        newMicrospace = NewMicrospaceStart(location: location)
      }
      .disabled(!harness.status.isOnline)
    }
  }

  /// New Scratch (fx-macroharness 1.92.0): a microspace belonging to no project, made by
  /// the harness with its agent started; its screen opens with the keyboard up. Listed
  /// last, under Scratch.
  private func newScratchButton(on harness: HarnessConnection) -> some View {
    Button("New Scratch Agent", systemImage: "square.and.pencil") { newScratch(on: harness) }
      .disabled(starting || !(entry?.canMakeNew ?? harness.status.isOnline))
      .accessibilityLabel("New Scratch Agent")
  }

  /// New Scratch Note (isos-9; fx-macroharness 1.145.0's `scratch-note-new`): an empty
  /// markdown note in the shared scratch microspace's `notes/`, opened in the phone's
  /// editor; the Notes row lists it. Only in the scratch window, and only where the harness
  /// offers editors.
  private func newScratchNoteButton(on harness: HarnessConnection) -> some View {
    Button("New Scratch Note", systemImage: "note.text.badge.plus") { newScratchNote(on: harness) }
      .disabled(starting || !harness.status.isOnline || !harness.offersEditors)
      .accessibilityIdentifier("new-scratch-note")
  }

  private func newScratchNote(on harness: HarnessConnection) {
    guard !starting else { return }
    starting = true
    Task {
      let result = await harness.newScratchNote()
      starting = false
      switch result {
      case .success(let session):
        actions.openDetail(.editor(HarnessEditorRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = failure.message
      }
    }
  }

  /// Whether `harness`'s list here is the scratch window's (or a Scratch entry's).
  static func isScratchHere(_ harness: HarnessConnection, scratchOnly: Bool) -> Bool {
    scratchOnly
      || isScratchWindow(
        root: harness.root, folders: harness.folders.items ?? [], anonymous: harness.anonymous)
  }

  /// The shared scratch microspace's location, in the scratch window (or a Scratch entry).
  static func sharedScratch(of harness: HarnessConnection, scratchOnly: Bool) -> String? {
    guard isScratchHere(harness, scratchOnly: scratchOnly) else { return nil }
    return ScratchNotes.sharedLocation(
      scratchRows: (harness.folders.items ?? []).filter(\.scratch).map(\.location))
  }

  /// Lists the Notes row's notes again, in the scratch window.
  static func refreshNotes(of harness: HarnessConnection, scratchOnly: Bool) async {
    guard let shared = sharedScratch(of: harness, scratchOnly: scratchOnly) else { return }
    await harness.refreshScratchNotes(in: shared)
  }

  /// What the notes are listed again for: the shared microspace, and the file sessions
  /// (a new note's editor among them).
  static func notesKey(of harness: HarnessConnection, scratchOnly: Bool) -> String {
    guard let shared = sharedScratch(of: harness, scratchOnly: scratchOnly) else { return "" }
    let files = harness.sessions
      .filter { $0.kind == HarnessKinds.editor || $0.kind == HarnessKinds.viewer }
      .map(\.session).sorted()
    return ([shared] + files).joined(separator: "|")
  }

  /// One note in the Notes row: its file's name, and its sessions when it is open.
  struct NoteRow: Identifiable, Equatable {
    let name: String
    var open: [ViewerEntry] = []
    var id: String { name }
    /// Its path in the shared scratch microspace.
    var path: String { ScratchNotes.folderName + "/" + name }
  }

  /// The Notes row's notes: the notes folder's files and the notes open in a session
  /// (one just made may not be listed yet), newest first (`ScratchNotes.ordered`).
  nonisolated static func noteRows(files: [HarnessDirEntry], open: [ViewerEntry]) -> [NoteRow] {
    var listed: [String: ScratchNotes.Listed] = [:]
    for file in files { listed[file.name] = ScratchNotes.Listed(name: file.name, modified: file.modified) }
    for entry in open where listed[entry.name] == nil {
      listed[entry.name] = ScratchNotes.Listed(name: entry.name, created: nil)
    }
    return ScratchNotes.ordered(Array(listed.values)).map { note in
      NoteRow(name: note.name, open: open.filter { $0.name == note.name })
    }
  }

  /// The scratch window's Notes row (isos-9; FXMacroscope's macs-6), after the microspaces:
  /// its chevron pushes the Notes screen (083040: nothing folds open inside a group). Hidden
  /// while there are no notes.
  @ViewBuilder private func notesSection(_ listing: Listing, on harness: HarnessConnection)
    -> some View
  {
    let rows =
      listing.sharedScratch == nil
      ? [] : Self.noteRows(files: harness.scratchNotes, open: listing.notes)
    if listing.sharedScratch != nil, !rows.isEmpty {
      Section {
        NavigationLink(value: ScratchNotesRef(pairingID: ref.pairingID)) {
          HStack(spacing: 8) {
            Image(systemName: "note.text")
              .font(.body)
              .foregroundStyle(.secondary)
              .frame(width: indent)
            Text("Notes")
            Spacer(minLength: 4)
          }
        }
        .accessibilityLabel("Notes, \(rows.count) \(rows.count == 1 ? "note" : "notes")")
        .accessibilityIdentifier("scratch-notes")
      }
    }
  }

  /// The Notes screen's rows: the shared scratch microspace's notes, newest first, each
  /// titled by its first line while it is open in the phone's editor, else by its time; a tap
  /// opens it.
  @ViewBuilder private func notesList(_ listing: Listing, on harness: HarnessConnection)
    -> some View
  {
    let rows =
      listing.sharedScratch == nil
      ? [] : Self.noteRows(files: harness.scratchNotes, open: listing.notes)
    if let shared = listing.sharedScratch, !rows.isEmpty {
      Section {
        ForEach(rows) { row in
          Button {
            openFile(row.path, in: shared, on: harness)
          } label: {
            ScratchNoteRow(title: noteTitle(row, on: harness), open: !row.open.isEmpty)
          }
          .buttonStyle(.plain)
          .disabled(openingFiles.contains("\(shared):\(row.path)"))
          .accessibilityIdentifier("scratch-note:\(row.name)")
        }
      }
    } else {
      Text("No notes.")
        .foregroundStyle(.secondary)
    }
  }

  /// A note's title: its first line while the phone's editor holds its text (live as it is
  /// typed: the document's `rev` is observed), else its time, else its name.
  private func noteTitle(_ row: NoteRow, on harness: HarnessConnection) -> String {
    let document = row.open.lazy.compactMap { harness.editors[$0.info.session]?.document }
      .first { $0.hasText }
    var firstLine: String?
    if let document {
      _ = document.rev
      let storage = document.storage
      firstLine = ScratchNotes.title(
        firstLineOf: storage.substring(
          with: NSRange(location: 0, length: min(storage.length, ScratchNotes.titleReadLimit))))
    }
    return ScratchNotes.rowTitle(name: row.name, firstLine: firstLine)
  }

  private func newScratch(on window: HarnessConnection) {
    guard !starting else { return }
    // In a Scratch entry the agent is made through its backing window (never another: with none
    // connected the button is off). From another window it is made in the Mac's Scratch window,
    // its own or the entry, and shown there (20 Nov: scratch belongs only there).
    let harness: HarnessConnection
    if let entry {
      guard let backing = entry.backing else { return }
      harness = backing
    } else if let target = state.scratchTarget(onMac: window.macID), target.windowID != ref.pairingID {
      actions.newScratchInScratchWindow()
      return
    } else {
      harness = window
    }
    starting = true
    Task {
      let result = await harness.newScratch()
      starting = false
      switch result {
      case .success(let session):
        let made = HarnessSessionRef(pairingID: harness.id, session: session)
        state.focusComposerOn = made
        actions.openSession(made)
      case .failure(let failure):
        self.failure = failure.message
      }
    }
  }

  /// A microspace was made, or is to be shown (`AppState.revealMicrospace`): its row is
  /// shown (Active, which leaves out a microspace with nothing in it, gives way to All
  /// Files) and scrolled to once listed.
  private func showMade(_ location: String, on harness: HarnessConnection) {
    if state.filter(window: ref.pairingID) == .active {
      state.setFilter(.allFiles, window: ref.pairingID)
    }
    madeMicrospace = location
  }

  private func scrollToMade(on harness: HarnessConnection, _ proxy: ScrollViewProxy) {
    guard let location = madeMicrospace,
      Self.listing(
        of: harness, view: state.filter(window: ref.pairingID), scratchOnly: scratchOnly, stored: stored,
        selected: selection(on: harness), showsIdle: state.showsIdle(window: ref.pairingID)
      ).groups
        .contains(where: { $0.location == location })
    else { return }
    madeMicrospace = nil
    Task {
      try? await Task.sleep(for: .milliseconds(100))  // its row is laid out
      withAnimation { proxy.scrollTo(Self.microspaceRowID(location), anchor: .center) }
    }
  }

  /// The rows a level lists besides the tree's folders and files (145158): `LevelContent`'s
  /// mail, sessions, viewers, files, stand-ins and inactive conversations.
  struct LevelContent: Equatable {
    var mail: [MailMark] = []
    var sessions: [HarnessSessionInfo] = []
    var viewers: [ViewerEntry] = []
    var files: [ViewerEntry] = []
    /// The closed files with agents that the level's tree doesn't list (`placingClosedFiles`).
    var standIns: [ViewerEntry] = []
    var inactive: [HarnessConversation] = []
    /// The level's folders and files, as the hub lists them.
    var tree: [NavFileTree.Row] = []
    /// The closed files the tree lists, by path: their agents go under the tree's row (142248).
    var inTree: [String: ViewerEntry] = [:]
  }

  /// What the level at `path` of `group` lists in `view`, at most `limit` rows, spent in the
  /// order they are drawn (nil: all). The file views list the folder's own: the agents whose
  /// package is in it, its files and folders; the microspace's mail and inactive agents go at
  /// its root. The other views have no folders: every agent of the microspace in one list.
  nonisolated static func levelContent(
    _ group: LocationGroup, path: String, view: AgentFilter, outline: NavSections?,
    treeRows: [NavFileTree.Row], sharedScratch: Bool, limit: Int?
  ) -> LevelContent {
    let folders = view.showsFileTree
    let atRoot = path.isEmpty
    func here(_ folder: String?) -> Bool { !folders || (folder ?? "") == path }
    var budget = DrillRows.Budget(limit)
    var content = LevelContent()
    content.mail = budget.take(atRoot ? group.mail : [])
    content.sessions = budget.take(
      group.sessions.filter {
        !folders || DrillRows.sits(place($0.session, outline: outline), at: path)
      })
    content.viewers = budget.take(group.viewers.filter { here($0.folder) })
    content.files = budget.take(group.files.filter { here($0.folder) })
    let rows = Self.treeRows(treeRows, sharedScratch: sharedScratch)
    let placed = placingClosedFiles(group.closedFiles.filter { here($0.folder) }, treeRows: rows)
    content.standIns = budget.take(placed.standIns)
    content.inactive = budget.take(atRoot ? group.inactive : [])
    content.tree = budget.take(rows)
    content.inTree = placed.inTree
    return content
  }

  /// What a level holds, as rows: its mail, sessions, viewers and inactive conversations.
  @ViewBuilder private func contents(
    _ group: LocationGroup, content: LevelContent, on harness: HarnessConnection
  ) -> some View {
    let standIns = content.standIns
    ForEach(content.mail, id: \.key) { mark in
      HarnessMailRow(
        key: mark.key, waiting: mark.waiting, conversations: harness.conversations.items ?? [])
    }
    ForEach(content.sessions, id: \.session) { info in
      row(info, on: harness)
    }
    ForEach(content.viewers) { viewer in
      DetailLink(
        .viewer(HarnessViewerRef(pairingID: harness.id, session: viewer.info.session))
      ) {
        HarnessViewerRow(viewer: viewer)
      }
      .swipeActions(edge: .leading) { closeSwipe(viewer.info) }
      .contextMenu { fileMenu(viewer.info, on: harness) }
      attachedRow(viewer, on: harness)
    }
    ForEach(content.files) { file in
      if harness.offersEditors && file.info.kind == HarnessKinds.editor {
        DetailLink(
          .editor(HarnessEditorRef(pairingID: harness.id, session: file.info.session))
        ) {
          HarnessFileSessionRow(file: file, opens: true)
        }
        .swipeActions(edge: .leading) { closeSwipe(file.info) }
        .contextMenu { fileMenu(file.info, on: harness) }
        attachedRow(file, on: harness)
      } else {
        // Not opened here, but closed from here as any file's row is.
        HarnessFileSessionRow(file: file)
          .swipeActions(edge: .leading) { closeSwipe(file.info) }
          .contextMenu { fileMenu(file.info, on: harness) }
        attachedRow(file, on: harness)
      }
    }
    // A file with an attached agent and no view open (item 084222): its row opens the file's
    // view, as a tree's file row does, and its agent is a row of the level after it (083040:
    // no child rows). A file the tree lists has no such row: its agent follows the tree's row
    // (142248).
    ForEach(standIns) { file in
      Button {
        openFile(file.path, in: group.location, on: harness)
      } label: {
        HStack(spacing: RowColumns.spacing) {
          HarnessViewerRow(viewer: file, closed: true)
          RowChevron(shown: !actions.isSplit)
        }
      }
      .buttonStyle(.plain)
      .disabled(!harness.status.isOnline)
      attachedRow(file, on: harness)
    }
    // Keyed by the stamp, which a rename keeps (the suite rule), not the directory name; a
    // copy, which shares its original's stamp, by its own id (`rowKey`).
    ForEach(content.inactive, id: \.rowKey) { conversation in
      inactiveRow(conversation, on: harness)
        .id(Self.inactiveRowID(conversation.rowKey))
    }
  }

  /// An inactive conversation's row, flush with the level's other rows (083040): a tap resumes
  /// it and pushes its agent's screen. `title` names an attached agent's (034800).
  @ViewBuilder private func inactiveRow(
    _ conversation: HarnessConversation, on harness: HarnessConnection, title: String? = nil
  ) -> some View {
    Button {
      resume(conversation)
    } label: {
      HStack(spacing: RowColumns.spacing) {
        HarnessInactiveRow(
          conversation: conversation, title: title,
          recipientMark: harness.recipientMark(
            conversation: conversation.stamp, location: conversation.location),
          colour: harness.agentColor(conversation: conversation.stamp))
          .frame(maxWidth: .infinity, alignment: .leading)
        RowChevron()  // resumed, it pushes its agent's screen as a running agent's row does
      }
    }
    .buttonStyle(.plain)
    .disabled(starting || !harness.status.isOnline || showsStored)
    .swipeActions(edge: .trailing) {
      if !showsStored {
        Button(AgentMenuItem.moveToBin.title, role: .destructive) {
          deleting = Self.binTarget(conversation)
        }
        if harness.canRenameAgents {
          renameButton(RenameTarget.forInactive(conversation), on: harness)
            .tint(.indigo)
        }
      }
    }
    .contextMenu {
      if !showsStored { inactiveMenu(conversation, on: harness) }
    }
    // Its reminders are on its agent's screen, not under its row (083040).
  }

  /// What an inactive agent's row can do now, for `AgentMenuPlan.inactive` (a plain function:
  /// assignments can't sit in a view builder).
  private func inactiveFacts(
    _ conversation: HarnessConversation, on harness: HarnessConnection
  ) -> AgentMenuPlan.Inactive {
    let online = harness.status.isOnline
    var facts = AgentMenuPlan.Inactive()
    facts.canStart = !starting && online
    facts.stopsThatApply = Set(
      AgentStopItem.items(canStopAgents: harness.canStopAgents).filter {
        online && $0.appliesWhileInactive(to: conversation.stop)
      })
    if online {  // offline, a tap would fail: left out like the rest
      facts.receiveMail = ReceiveMailItem(
        mark: harness.recipientMark(
          conversation: conversation.id, location: conversation.location),
        hasConversation: true, hasMail: harness.hasMail(at: conversation.location))
    }
    facts.canRename = online && harness.canRenameAgents
    facts.canMoveToBin = online
    facts.canArchive =
      harness.canArchiveAgents && Self.canArchive(conversation, online: online)
    return facts
  }

  /// An inactive agent's long-press menu: an agent's menu (`AgentMenuItem`), as a running
  /// one's, with Start live (it resumes the agent, as a tap on the row does) and Carry On
  /// live for a stopped one; the rest of the run group and Keep Awake are greyed.
  @ViewBuilder private func inactiveMenu(
    _ conversation: HarnessConversation, on harness: HarnessConnection
  ) -> some View {
    // A lost, copied or clashing package's notice, read-only, as a running agent's
    // (D5: Attach… and Detach are the Mac's).
    if let notice = conversation.packageNotice {
      Section {
        Text(HarnessRowText.noticeWords(notice))
      }
    }
    // Only what can act now (D1, 231939; `AgentMenuPlan.inactive`).
    let facts = inactiveFacts(conversation, on: harness)
    let mail = facts.receiveMail
    let plan = AgentMenuPlan.inactive(facts)
    Section {
      if plan.contains(.start) { menuButton(.start) { resume(conversation) } }
      if plan.contains(.stopAfterTurn) { inactiveStop(.stopAfterTurn, conversation, on: harness) }
      if plan.contains(.carryOn) { inactiveStop(.carryOn, conversation, on: harness) }
      if plan.contains(.stopNow) { inactiveStop(.stopNow, conversation, on: harness) }
    }
    if plan.contains(.receiveMail) {
      Section {
        receiveMailItem(
          mail, conversation: conversation.id, at: conversation.location, on: harness)
      }
    }
    if plan.contains(.rename) {
      Section {
        renameButton(RenameTarget.forInactive(conversation), on: harness)
      }
    }
    Section {
      if plan.contains(.moveToBin) {
        menuButton(.moveToBin, role: .destructive) { deleting = Self.binTarget(conversation) }
      }
      if plan.contains(.archive) { archiveButton(conversation, on: harness) }
    }
  }

  /// A stop item on an inactive agent: only Carry On acts.
  private func inactiveStop(
    _ item: AgentStopItem, _ conversation: HarnessConversation, on harness: HarnessConnection
  ) -> some View {
    menuButton(AgentMenuItem(item)) {
      guard item == .carryOn else { return }
      Task {
        if let refusal = await harness.carryOn(conversation) {
          failure = HarnessRowText.couldNot("let it carry on", refusal)
        }
      }
    }
  }

  /// What Move to Bin on an inactive agent asks about; a file's agent's says the file stays.
  private static func binTarget(_ conversation: HarnessConversation) -> ConversationTarget {
    ConversationTarget(
      id: conversation.id, location: conversation.location, name: conversation.short,
      isFile: conversation.about != nil)
  }

  /// An agent menu's item, in the Mac's words (`AgentMenuItem`).
  private func menuButton(
    _ item: AgentMenuItem, role: ButtonRole? = nil, action: @escaping () -> Void
  ) -> some View {
    Button(item.title, systemImage: item.systemImage, role: role, action: action)
  }

  /// Rename… for a folder agent's conversation, live or inactive: greyed until the hub
  /// offers it (`canRenameAgents`) and while offline.
  @ViewBuilder private func renameButton(_ target: RenameTarget?, on harness: HarnessConnection)
    -> some View
  {
    Button(AgentMenuItem.rename.title, systemImage: AgentMenuItem.rename.systemImage) {
      guard let target else { return }
      renameText = target.prefill
      renaming = target
    }
    .disabled(target == nil || !harness.canRenameAgents || !harness.status.isOnline)
  }

  /// Archive, last in an inactive agent's menu (item 042951): the harness moves its package
  /// into `z_archive/`, with no asking first (it can be brought back), and the row goes.
  /// Shown only when the hub offers it; greyed while it can't be archived (`canArchive`).
  @ViewBuilder private func archiveButton(
    _ conversation: HarnessConversation, on harness: HarnessConnection
  ) -> some View {
    if harness.canArchiveAgents, Self.canArchive(conversation, online: harness.status.isOnline) {
      menuButton(.archive) {
        Task {
          if let refusal = await harness.archiveConversation(
            conversation.id, at: conversation.location)
          {
            failure = HarnessRowText.couldNot("archive it", refusal)
          }
        }
      }
    }
  }

  /// Whether Archive is live for an inactive agent: not while it runs (here, or in a MICA
  /// outside this harness), not for a copy of a package (the harness refuses one), and not
  /// while offline.
  nonisolated static func canArchive(_ conversation: HarnessConversation, online: Bool) -> Bool {
    online && conversation.session == nil && !conversation.activeElsewhere && !conversation.copy
  }

  /// A live agent row's Rename target (nil until MICA names its conversation).
  private func renameTarget(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> RenameTarget?
  {
    RenameTarget.forSession(
      info, summary: harness.summary(info.session), among: harness.conversations.items,
      code: harness.mailCode(at: info.location))
  }

  /// Swipe right on an agent session: Stop, asking first.
  @ViewBuilder private func stopSwipe(_ info: HarnessSessionInfo) -> some View {
    Button("Stop") { stopping = info }
      .tint(.orange)
  }

  /// Swipe right on a file's row (a viewer or an editor): Close, with no asking first: it
  /// loses nothing, the file stays (`HarnessConnection.close`, the hub's `stop`).
  @ViewBuilder private func closeSwipe(_ info: HarnessSessionInfo) -> some View {
    Button("Close") { close(info) }
      .tint(.orange)
  }

  /// Swipe left on an agent session: Move to Bin its agent, asking first; not offered
  /// while the session's conversation isn't known yet. A file's row has none (harmonise
  /// isos-7): its agent's own row has it.
  @ViewBuilder private func deleteSwipe(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> some View
  {
    if let target = binTarget(info, on: harness) {
      Button(AgentMenuItem.moveToBin.title, role: .destructive) { deleting = target }
    }
    if info.kind == HarnessKinds.agent, harness.canRenameAgents,
      let rename = renameTarget(info, on: harness)
    {
      renameButton(rename, on: harness)
        .tint(.indigo)
    }
  }

  /// What Move to Bin on a session's row asks about (`deleteTarget`); a file's agent's (its
  /// summary names the file it is `about`) says the file stays.
  private func binTarget(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> ConversationTarget?
  {
    let summary = harness.summary(info.session)
    return Self.deleteTarget(
      for: summary?.conversation, at: info.location, among: harness.conversations.items,
      file: summary?.about != nil)
  }

  /// What Move to Bin on a session's row asks about: the conversation the session's
  /// summary names (a stamp, which the harness accepts as it does a directory name), called
  /// by its display name when the list has it, else by no name (never the stamp).
  nonisolated static func deleteTarget(
    for stamp: String?, at location: String, among conversations: [HarnessConversation]?,
    file: Bool = false
  ) -> ConversationTarget? {
    guard let stamp else { return nil }
    let known = HarnessRowText.listed(stamp, at: location, among: conversations)
    return ConversationTarget(
      id: known?.id ?? stamp, location: location, name: known.map(HarnessRowText.displayName) ?? "", isFile: file)
  }

  /// An agent a swipe asked to move to the Bin (the hub's `delete-conversation`, which
  /// moves its package to the Bin since fx-macroharness 1.178.0; the Finder's Put Back
  /// brings it back). The words match the Mac's (item 084233).
  struct ConversationTarget: Equatable, Identifiable {
    let id: String
    let location: String
    let name: String
    /// A file's agent's conversation (a viewer's or an editor's row): the file stays, but
    /// an open file closes, as the hub ends the session running the conversation first.
    var isFile = false

    /// The question: "Move “tabs” to the Bin?" (a file's: "Move the agent for “notes” to
    /// the Bin?"), or "Move the agent to the Bin?" with no name known.
    var title: String {
      if name.isEmpty { return "Move the agent to the Bin?" }
      return isFile ? "Move the agent for “\(name)” to the Bin?" : "Move “\(name)” to the Bin?"
    }

    /// The question's words under its title.
    var message: String {
      isFile
        ? "It stops if it is active, and goes to the Bin with its conversation. The file stays, and closes if it’s open. The Finder’s Put Back brings it back."
        : "It stops if it is active, and goes to the Bin with its conversation and files. The Finder’s Put Back brings it back."
    }
  }

  /// A level's folders and files, from the harness's levels (`NavFileTree`): a folder pushes
  /// its own screen; a refused folder is a greyed line with the reason; the rows past the hub's
  /// cap are one "and N more" line; hidden rows are dimmed. `content` is `levelContent`.
  @ViewBuilder private func tree(
    _ group: LocationGroup, level: HarnessLevelRef, content: LevelContent,
    on harness: HarnessConnection
  ) -> some View {
    // Every row one item of the level, flush with the folders (083040): no lead, and nothing
    // under a row.
    ForEach(content.tree) { row in
      switch row.kind {
      case .folder(let name, let path, let key, _, _):
        folderLink(
          name: name, path: path, key: key, in: level, hidden: row.hidden, on: harness)
      case .file(let name, let path):
        fileRow(name: name, path: path, link: row.link, group, on: harness)
          .opacity(row.hidden ? Self.hiddenOpacity : 1)
        // A closed file's agents, rows of the level after it (142248; 083040: not children).
        if let file = content.inTree[path] {
          attachedRow(file, on: harness)
        }
      case .more(let count, let path):
        Text(NavFileTree.moreLabel(count))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("browse-more:\(group.location):\(path)")
      case .denied(let reason, let path):
        Label(reason, systemImage: "lock")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("browse-message:\(group.location):\(path)")
      }
    }
  }

  /// How a hidden row (a dot file, an ignored path) is dimmed.
  nonisolated static let hiddenOpacity = 0.5

  /// The tree's rows at `level` of `group`, one level, as the hub lists them.
  private func fileTreeRows(
    _ group: LocationGroup, level: HarnessLevelRef, on harness: HarnessConnection
  ) -> [NavFileTree.Row] {
    guard let key = harness.levelKey(for: level) else { return [] }
    return harness.fileTreeLevel(key: key, path: level.path)
  }

  /// The closed files with attached agents (`LocationGroup.closedFiles`), placed beside the
  /// tree (item 142248): one the tree lists has its agents under the tree's row for it, by
  /// path (`inTree`); the rest keep a stand-in row of their own (`standIns`). One row per file.
  nonisolated static func placingClosedFiles(
    _ closedFiles: [ViewerEntry], treeRows: [NavFileTree.Row]
  ) -> (inTree: [String: ViewerEntry], standIns: [ViewerEntry]) {
    let listed = Set(
      treeRows.compactMap { row -> String? in
        if case .file(_, let path) = row.kind { path } else { nil }
      })
    var inTree: [String: ViewerEntry] = [:]
    var standIns: [ViewerEntry] = []
    for file in closedFiles {
      if listed.contains(file.path) { inTree[file.path] = file } else { standIns.append(file) }
    }
    return (inTree, standIns)
  }

  /// A tree's file row: a tap opens the file.
  @ViewBuilder private func fileRow(
    name: String, path: String, link: NavLink?, _ group: LocationGroup,
    on harness: HarnessConnection
  ) -> some View {
    let key = "\(group.location):\(path)"
    let line = link.flatMap { shownLinks.contains(key) ? NavFileTree.linkLine($0) : nil }
    Button {
      // A link's tap shows where it leads (item 084229), never a viewer's refusal.
      if link != nil {
        withAnimation {
          if shownLinks.contains(key) { shownLinks.remove(key) } else { shownLinks.insert(key) }
        }
      } else {
        openFile(path, in: group.location, on: harness)
      }
    } label: {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(name)
            .lineLimit(1)
            .truncationMode(.middle)
          if let line {
            Text(line)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(3)
              .truncationMode(.middle)
          }
        }
      } icon: {
        Image(systemName: NavFileTree.fileSymbol(link: link))
          .overlay(alignment: .bottomTrailing) {
            if link != nil {
              Image(systemName: NavFileTree.linkBadge)
                .font(.system(size: 8, weight: .heavy))
                .offset(x: 3, y: 2)
            }
          }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(link == nil && !harness.status.isOnline)
    .accessibilityLabel(link == nil ? name : "\(name), link")
    .accessibilityValue(line ?? "")
    .accessibilityHint(link == nil ? "" : "Shows where it leads")
    .accessibilityIdentifier("browse-file:\(group.location):\(path)")
    .overlay(alignment: .trailing) {
      if openingFiles.contains("\(group.location):\(path)") {
        HStack(spacing: 6) {
          Text("Opening…").font(.footnote).foregroundStyle(.secondary)
          ProgressView().controlSize(.small)
        }
        .accessibilityIdentifier("browse-opening:\(group.location):\(path)")
      }
    }
  }

  /// A microspace's file tree as it is drawn: the shared scratch microspace's leaves out its
  /// notes folder and what is in it, which the Notes row lists (isos-9, as the Mac does).
  nonisolated static func treeRows(_ rows: [NavFileTree.Row], sharedScratch: Bool) -> [NavFileTree.Row] {
    guard sharedScratch else { return rows }
    // A `more` or `denied` line carries its folder's path: one under `notes/` goes too.
    return rows.filter { !ScratchNotes.isInNotesFolder(path: $0.path) }
  }

  /// Opens a file of the tree (its session, with the file's conversation under it) in a
  /// viewer, every file, as on the Mac (harmonise isos-8); the viewer's Options has Edit.
  private func openFile(_ path: String, in location: String, on harness: HarnessConnection) {
    let key = "\(location):\(path)"
    guard openingFiles.insert(key).inserted else { return }
    Task {
      defer { openingFiles.remove(key) }
      switch await harness.openViewer(location: location, path: path) {
      case .success(let session):
        actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = failure.message
      }
    }
  }

  /// What one session puts into its microspace's roll-up (fx-agents-arch's navigation states
  /// design, "Microspace and Macrospace", isos-3): its agent's state and its shells' (only
  /// shells are workers), as the agent states design draws them. An agent with no
  /// summary yet is Starting, as its row. A terminal counts as Working while it runs or
  /// idles, as under item 125130 (arch, 1 Dec); with no summary yet, or paused, it puts in
  /// nothing, as a file's view does (an attached agent is an agent session, item 084222).
  nonisolated static func rollUpLevels(
    _ info: HarnessSessionInfo, summary: HarnessSessionSummary?
  ) -> [(StateLevel2, Bool)] {
    if info.kind == HarnessKinds.terminal {
      guard let summary, HarnessRowText.terminalStatus(summary) != .paused else { return [] }
      return [(.working, false)]
    }
    guard info.kind == HarnessKinds.agent else { return [] }
    let agent = summary?.agentStatus ?? .starting
    let shells = (summary?.shells ?? []).map(\.workerStatus)
    return [(agent.level2(sessionRuns: true), agent.waitingOnYou)]
      + shells.map { ($0.level2, $0.waitingOnYou) }
  }

  /// What an agent with no session here puts into its microspace's roll-up: the state its off
  /// row draws (`RowIconState.inactiveRow`), which is Off unless it waits on the user or runs
  /// elsewhere.
  nonisolated static func rollUpLevels(_ conversation: HarnessConversation) -> [(StateLevel2, Bool)] {
    let status = HarnessRowText.inactiveState(conversation)
    return [(status.level2(sessionRuns: false), status.waitingOnYou)]
  }

  /// The macrospace's roll-up: everything in its microspaces (every agent, with its shells),
  /// its Mailer and its Resumer, whatever the view lists. The Pacer, the Auditor and
  /// the Providers sit outside it, so they don't count.
  nonisolated static func macrospaceState(
    sessions: [HarnessSessionInfo], summaries: [HarnessSessionID: HarnessSessionSummary],
    inactive: [HarnessConversation], macromail: NavState?, resuming: NavState?
  ) -> NavState {
    let levels =
      sessions.flatMap { rollUpLevels($0, summary: summaries[$0.session] ?? $0.summary) }
      + inactive.flatMap { rollUpLevels($0) }
    let rows = [macromail, resuming].compactMap { $0 }.map { ($0.level2, $0.waitingOnYou) }
    return NavRollUp.highest(levels: levels + rows)
  }

  /// Whether a heading is the macrospace's own: the root of a macrospace's window.
  nonisolated static func isMacrospace(_ heading: HarnessLocation.Heading) -> Bool {
    if case .macrospace = heading.icon { return true }
    return false
  }

  /// The macrospace's roll-up from what the phone knows of `harness`: its Macromail as the
  /// list reads it (`macromailState`), and its Resuming while the strip shows.
  static func macrospaceState(of harness: HarnessConnection) -> NavState {
    let rows = macrospaceRows(of: harness)
    return macrospaceState(
      sessions: harness.sessions, summaries: harness.summaries,
      inactive: harness.inactiveConversations, macromail: rows.macromail, resuming: rows.resuming)
  }

  /// The macrospace's own rows that count in its roll-up: its Macromail as the list reads it
  /// (none for an anonymous harness), and its Resuming while the strip shows.
  static func macrospaceRows(of harness: HarnessConnection)
    -> (macromail: NavState?, resuming: NavState?)
  {
    (
      macromail: harness.anonymous ? nil : harness.macromailState,
      resuming: ResumeStripContent(harness.resumeQueue)?.state
    )
  }

  /// The macrospace's roll-up as its heading and the switcher show it (`macrospaceShown`).
  static func macrospaceShown(of harness: HarnessConnection) -> NavState {
    let rows = macrospaceRows(of: harness)
    return macrospaceShown(
      macrospaceState(of: harness), rows: [rows.macromail, rows.resuming].compactMap { $0 },
      unlisted: harness.unlisted())
  }

  /// A microspace's roll-up as shown (roll-up looks isos-2, 074106; scopekit's
  /// `NavRollUp.microspace`): while the harness hasn't listed its agents, `unlisted` (Starting,
  /// then Unknown; `HarnessConnection.unlisted`), never Off, which would say all is off.
  nonisolated static func shown(_ state: NavState, unlisted: NavState?) -> NavState {
    unlisted ?? state
  }

  /// The macrospace's roll-up as shown (isos-2, 074106; `NavRollUp.macrospace`, as the Mac's):
  /// listed, its own `state`; unlisted, the sessions held from the last stream don't count, so
  /// its parts are `unlisted` (for every microspace) and its own `rows` (Macromail, Resuming):
  /// Starting unless one of those works or waits on the user, or Unknown.
  nonisolated static func macrospaceShown(
    _ state: NavState, rows: [NavState], unlisted: NavState?
  ) -> NavState {
    guard let unlisted else { return state }
    return NavRollUp.macrospace(parts: [unlisted] + rows, unlisted: unlisted)
  }

  /// A section's heading as it reads (`HarnessLocation.heading`): an anonymous harness's
  /// folder by its name, the root by the macrospace's, else the path (`scopes / fx-a`).
  nonisolated static func sectionTitle(
    _ location: String, folder: HarnessMicrospace?, macrospace: String = ""
  ) -> String {
    HarnessLocation.heading(location, folder: folder, macrospace: macrospace).text
  }

  /// An anonymous harness's folder's icon, as the Mac's sidebar: `folder` for a plain
  /// folder (no `.microspace/`), else the microspace's `cube`.
  nonisolated static func folderSymbol(plain: Bool) -> String {
    plain ? HarnessLocation.folderSymbol : HarnessLocation.microspaceSymbol
  }

  /// An agent's reminders, on its screen (083040: never under its row), soonest first, flush;
  /// a tap opens the reminder's detail. By the agent's conversation stamp, which a rename
  /// keeps; `location` is the microspace a Cancel names.
  private func reminderRows(
    stamp: String?, location: String, on harness: HarnessConnection
  ) -> some View {
    ForEach(harness.reminders(forStamp: stamp)) { prompt in
      DetailLink(
        .reminder(
          HarnessReminderRef(
            pairingID: harness.id, microspace: location, stamp: prompt.stamp, id: prompt.id))
      ) {
        HarnessReminderRow(prompt: prompt, reminderState: harness.reminderState(prompt))
      }
      .accessibilityIdentifier(ReminderLook.rowID(stamp: prompt.stamp, id: prompt.id))
      .contextMenu {
        Section(prompt.shownLabel) {
          Button("Copy Prompt", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = prompt.shownPrompt
          }
        }
      }
    }
  }

  /// An agent's shells, on its screen (083040: never under its row), each its own row, flush;
  /// a tap opens that shell's screen (arch backlog 20261127085858). Every shell, idle ones too:
  /// the filter bar does not hide any here (013930).
  private func shellRows(_ session: HarnessSessionID, on harness: HarnessConnection)
    -> some View
  {
    let summary = harness.summary(session)
    let ref = HarnessSessionRef(pairingID: harness.id, session: session)
    return ForEach(
      ShellCommandPresentation.agentShells(summary)
    ) { shell in
      DetailLink(.shell(HarnessShellTarget(ref: ref, shell: shell.name))) {
        HarnessShellRow(
          shell: shell, kick: CogKick.shell(shell, harness: harness, session: session))
      }
      .accessibilityIdentifier("shell-row:\(session):\(shell.name)")
      .contextMenu {
        // The command, off the row (arch item 20261128054502): the phone's tooltip.
        if let text = ShellCommandPresentation.commandText(shell) {
          Section(text) {
            Button("Copy Command", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
          }
        }
      }
    }
  }

  /// A file's attached agents (item 084222), each named by its package folder like any agent
  /// (153922): rows of the level after the file's, flush, as any agent's (083040: inside a
  /// group every row is one item of its level; its shells and reminders are on its screen).
  @ViewBuilder private func attachedRow(_ file: ViewerEntry, on harness: HarnessConnection) -> some View {
    ForEach(file.agents, id: \.session) { agent in
      row(agent, on: harness)
    }
    // One not running (034800): a tap resumes it, as its inactive row would.
    ForEach(file.inactiveAgents, id: \.rowKey) { conversation in
      inactiveRow(conversation, on: harness)
    }
  }

  /// A session's row, flush with the level's folder rows (083040: its icon in the same column as
  /// theirs). An agent's pushes its own screen (070313: one level per screen; nothing expands in
  /// place), whose first row opens its conversation.
  @ViewBuilder private func row(
    _ info: HarnessSessionInfo, on harness: HarnessConnection, title: String? = nil
  ) -> some View {
    if info.kind == HarnessKinds.agent {
      let summary = harness.summary(info.session)
      let agentLevel = HarnessLevelRef.agent(
        info.session,
        title: title
          ?? HarnessRowText.rowTitle(info, summary, among: harness.conversations.items),
        pairingID: harness.id, location: info.location,
        path: state.filter(window: harness.id).showsFileTree
          ? DrillRows.level(of: Self.place(info.session, outline: harness.outline)) : "")
      NavigationLink(value: agentLevel) {
        // Its › in the chevron column, as `DetailLink`'s rows have it, so the columns line up.
        HStack(spacing: RowColumns.spacing) {
          HarnessAgentRow(
            info: info, summary: summary,
            title: title
              ?? HarnessRowText.rowTitle(info, summary, among: harness.conversations.items),
            lastActive: harness.lastActive(info.session),
            recipientMark: harness.recipientMark(
              conversation: summary?.conversation, location: info.location),
            kick: CogKick(harness: harness, session: info.session),
            colour: harness.agentColor(conversation: summary?.conversation))
            .frame(maxWidth: .infinity, alignment: .leading)
          Color.clear.frame(width: 44, height: 1)  // the conversation button's place, below
          RowChevron()
        }
      }
      .navigationLinkIndicatorVisibility(.hidden)
      // One tap to the conversation (item 093928); Back returns to the screen the bubble was
      // on, not the agent's screen (133858, the user, 10 Dec). It sits over the row, not in the
      // link's label, where the link would take its tap.
      .overlay {
        HStack(spacing: RowColumns.spacing) {
          // The state icon does what the bubble does (041820, the user, 11 Dec): the same tap
          // and the same Back. A clear button over the icon; the bubble speaks for both.
          Button {
            actions.openSession(HarnessSessionRef(pairingID: harness.id, session: info.session))
          } label: {
            Color.clear
              .frame(width: Self.iconTapWidth, height: Self.iconTapHeight)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          // The bubble already says "open the conversation": a second button read each row twice (050316).
          .accessibilityHidden(true)
          Spacer(minLength: 0).allowsHitTesting(false)
          Button {
            actions.openSession(HarnessSessionRef(pairingID: harness.id, session: info.session))
          } label: {
            Image(systemName: "bubble.left")
              .frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("Open conversation")
          .accessibilityIdentifier("agent-row-conversation")
          RowChevron(shown: false)
        }
      }
      .id(Self.sessionRowID(info.session))
      .swipeActions(edge: .leading) { stopSwipe(info) }
      .swipeActions(edge: .trailing) { deleteSwipe(info, on: harness) }
      .contextMenu { sessionMenu(info, on: harness) }
    } else {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(Self.otherTitle(kind: info.kind))
          Text(Self.otherDetail(info, harness.summary(info.session)))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      } icon: {
        Image(systemName: "tray.2")
      }
      .foregroundStyle(.secondary)
    }
  }

  /// A session row's long-press menu, an agent's menu (`AgentMenuItem`) in the Mac's words,
  /// order and groups (harmonise isos-7), listing only what can act now (D1, 231939; the
  /// Mac's right-click menu does; a screen's Options keeps its greyed items, as the menu bar):
  /// - Restart (after the Mac's question while it runs; the phone is the new session's first
  ///   watcher, so it opens, as a session started here does), one of Sleep or Wake
  ///   (`sleepItems`), the stop items (`stopItems`);
  /// - New Shell and New Unsandboxed Shell while the agent can open one;
  /// - Keep Awake, a checkmark, for an agent whose MICA offers it (a shell has none), and
  ///   Receive Mail;
  /// - an agent's Rename…, then its Move to Bin.
  @ViewBuilder private func sessionMenu(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> some View
  {
    // A lost, copied or clashing agent's notice, read-only: what it is and what to do on the
    // Mac. A lost one's Attach… and Detach are the Mac's (D5 of the one kind of agent design),
    // which drops Look Again; the pull to refresh still rescans.
    if let notice = harness.summary(info.session)?.packageNotice {
      Section {
        Text(HarnessRowText.noticeWords(notice))
      }
    }
    // Only what can act now (D1, 231939; as the Mac's right-click menu): no Start for a
    // running session, no Archive (it runs), and an item that doesn't apply is left out.
    let facts = runningFacts(info, on: harness)
    let plan = AgentMenuPlan.running(facts)
    // New Shell and New Unsandboxed Shell come first, as the Mac's `new` group (the
    // unsandboxed one is its own item, since touch has no ⌥).
    Section {
      if plan.contains(.newShell) {
        menuButton(.newShell) { openShell(info, sandboxed: true, on: harness) }
      }
      if plan.contains(.newUnsandboxedShell) {
        menuButton(.newUnsandboxedShell) { openShell(info, sandboxed: false, on: harness) }
      }
    }
    Section {
      if plan.contains(.restart) { restartItem(info, on: harness) }
      sleepItems(plan, info, on: harness)
      stopItems(plan, info, on: harness)
    }
    Section {
      if plan.contains(.keepAwake) {
        KeepAwakeItem(staysAwake: harness.staysAwake(info.session)) { keepAwake in
          Task {
            if let refusal = await harness.setStayAwake(info.session, on: keepAwake) {
              failure = HarnessRowText.couldNot("change whether it sleeps", refusal)
            }
          }
        }
      }
      if plan.contains(.receiveMail) { receiveMailItem(facts.receiveMail, info: info, on: harness) }
    }
    if plan.contains(.rename) {
      Section {
        renameButton(renameTarget(info, on: harness), on: harness)
      }
    }
    if plan.contains(.moveToBin), let target = binTarget(info, on: harness) {
      Section {
        menuButton(.moveToBin, role: .destructive) { deleting = target }
      }
    }
  }

  /// What a running session's row can do now, for `AgentMenuPlan.running`.
  private func runningFacts(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> AgentMenuPlan.Running
  {
    let session = info.session
    var facts = AgentMenuPlan.Running()
    facts.isAgent = info.kind == HarnessKinds.agent
    facts.restartInFlight = restartFlow.inFlight
    facts.ending = harness.agentEnding(session) != nil
    facts.canRestart = canRestart(info, on: harness)
    facts.resumes = harness.canResume(session)
    facts.paused = harness.isPausedAgent(session)
    facts.canPause = harness.canPause(session)
    facts.canUnpause = harness.canUnpause(session)
    facts.stopsThatApply = Set(
      harness.stopItems(session).filter { harness.stopItemApplies($0, session) })
    facts.canOpenShell = harness.canOpenShell(session, sandboxed: true)
    facts.canOpenUnsandboxedShell = harness.canOpenShell(session, sandboxed: false)
    facts.canStayAwake = harness.canStayAwake(session)
    // Offline, a tap would fail: left out like the rest (and a ticked row has nothing to do).
    if harness.status.isOnline {
      facts.receiveMail = ReceiveMailItem(
        mark: harness.recipientMark(
          conversation: harness.summary(session)?.conversation, location: info.location),
        hasConversation: harness.summary(session)?.conversation != nil,
        hasMail: harness.hasMail(at: info.location))
    }
    facts.canRename =
      renameTarget(info, on: harness) != nil && harness.canRenameAgents
      && harness.status.isOnline
    facts.canMoveToBin = binTarget(info, on: harness) != nil
    return facts
  }

  /// New Shell or New Unsandboxed Shell: the session's next shell, through its input.
  private func openShell(_ info: HarnessSessionInfo, sandboxed: Bool, on harness: HarnessConnection) {
    harness.openShell(info.session, sandboxed: sandboxed)
  }

  /// Receive Mail, as the Mac's (D3, 231939): a tick on the microspace's recipient by hand
  /// (nominated), a dash on one that is so by default (followed), an envelope otherwise. A
  /// tap nominates the agent; on a ticked row it does nothing, so it shows greyed. It shows
  /// only when it can act, or is ticked (the Mac's `showsOnRow`).
  @ViewBuilder private func receiveMailItem(
    _ item: ReceiveMailItem, conversation: String?, at location: String,
    on harness: HarnessConnection
  ) -> some View {
    Button(AgentMenuItem.receiveMail.title, systemImage: item.symbol) {
      guard let conversation, item.enabled else { return }
      Task {
        if let refusal = await harness.nominate(conversation, at: location) {
          failure = HarnessRowText.couldNot("make it the mail recipient", refusal)
        }
      }
    }
    .disabled(!item.enabled)
    .accessibilityValue(item.accessibilityValue)
  }

  /// Receive Mail on a running session's row.
  @ViewBuilder private func receiveMailItem(
    _ item: ReceiveMailItem, info: HarnessSessionInfo, on harness: HarnessConnection
  ) -> some View {
    receiveMailItem(
      item, conversation: harness.summary(info.session)?.conversation, at: info.location,
      on: harness)
  }

  /// Sleep or Wake, the one that can act (D1, 231939; `AgentMenuPlan.sleepItem`): Sleep is
  /// the harness's `pause` (an agent idle at its prompt with nothing queued and not kept
  /// awake, a terminal not asleep); Wake is for an asleep terminal or agent (an agent's live
  /// when the harness and its MICA take it).
  @ViewBuilder private func sleepItems(
    _ plan: [AgentMenuItem], _ info: HarnessSessionInfo, on harness: HarnessConnection
  ) -> some View {
    if plan.contains(.sleep) {
      menuButton(.sleep) {
        Task {
          if let refusal = await harness.pause(info.session) {
            failure = HarnessRowText.couldNot("put it to sleep", refusal)
          }
        }
      }
    }
    if plan.contains(.wake) {
      menuButton(.wake) {
        guard waking.insert(info.session).inserted else { return }
        Task {
          defer { waking.remove(info.session) }
          let refusal: String?
          if harness.canResume(info.session) {
            refusal = await harness.resume(info.session)
          } else {
            refusal = await harness.unpause(info.session)
          }
          if let refusal { failure = HarnessRowText.couldNot("wake it", refusal) }
        }
      }
    }
  }

  /// Restart: after the Mac's question while it runs, it opens the new session.
  private func restartItem(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> some View
  {
    menuButton(.restart) {
      guard let target = harness.restartTarget(info.session) else { return }
      let summary = harness.summary(info.session)
      let isAgent = info.kind == HarnessKinds.agent
      restartFlow.begin(
        target,
        title: isAgent
          ? HarnessRowText.title(info, summary) : HarnessRowText.terminalTitle(info, summary),
        status: isAgent
          ? HarnessRowText.status(summary) : .working,
        on: harness
      ) { session in
        if isAgent {
          actions.openSession(HarnessSessionRef(pairingID: harness.id, session: session))
        }
      }
    }
  }

  /// An agent's stop items (`AgentStopItem.items`, as the Mac's), each only when it applies
  /// (`AgentMenuPlan`): Stop Now asks first, as Stop did; Stop After This Turn and Carry On
  /// go at once, the row's state following in the summary.
  @ViewBuilder private func stopItems(
    _ plan: [AgentMenuItem], _ info: HarnessSessionInfo, on harness: HarnessConnection
  ) -> some View {
    if plan.contains(.stopAfterTurn) { stopButton(.stopAfterTurn, info, on: harness) }
    if plan.contains(.carryOn) { stopButton(.carryOn, info, on: harness) }
    if plan.contains(.stopNow) {
      Button(
        AgentStopItem.stopNow.title, systemImage: AgentStopItem.stopNow.systemImage,
        role: .destructive
      ) { stopping = info }
    }
  }

  private func stopButton(
    _ item: AgentStopItem, _ info: HarnessSessionInfo, on harness: HarnessConnection
  ) -> some View {
    Button(item.title, systemImage: item.systemImage) {
      Task {
        let stop = item == .stopAfterTurn
        if let refusal = await harness.setStopAfterTurn(stop, for: info.session) {
          failure = HarnessRowText.couldNot(
            stop ? "stop it after this turn" : "let it carry on", refusal)
        }
      }
    }
  }

  /// A file's row's long-press menu: Close, as the row's swipe. Its agent, if one is
  /// attached, has its own row and menu (item 084222).
  @ViewBuilder private func fileMenu(_ info: HarnessSessionInfo, on harness: HarnessConnection)
    -> some View
  {
    Button(
      info.kind == HarnessKinds.editor ? "Close Editor" : "Close Viewer", systemImage: "xmark",
      role: .destructive
    ) { close(info) }
  }

  /// Whether an agent's Restart can go: in place where the hub offers it (no conversation
  /// needed from here), else by resuming its conversation, which must be known.
  private func canRestart(_ info: HarnessSessionInfo, on harness: HarnessConnection) -> Bool {
    guard let target = harness.restartTarget(info.session) else { return false }
    return harness.canRestartInPlace(target) || target.conversation != nil
  }

  /// A kind the phone doesn't open, named in words: never its raw kind and session id
  /// ("resume s2"). A kind the phone has no words for reads as its name made readable
  /// ("some-kind": "Some kind"; "Unknown" when empty).
  nonisolated static func otherTitle(kind: String) -> String {
    switch kind {
    case HarnessKinds.resume: return "Resume queue"
    case HarnessKinds.audit: return "Auditor"
    case HarnessKinds.mover: return "Macromail mover"
    case HarnessKinds.editor: return "File editor"
    case HarnessKinds.viewer: return "File viewer"
    case HarnessKinds.terminal: return "Terminal"
    case HarnessKinds.agent: return "Agent"
    default:
      let words = kind.replacingOccurrences(of: "-", with: " ")
        .replacingOccurrences(of: "_", with: " ")
        .trimmingCharacters(in: .whitespaces)
      guard let first = words.first else { return "Unknown" }
      return first.uppercased() + words.dropFirst()
    }
  }

  /// A kind the phone doesn't open.
  private static func otherDetail(_ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?) -> String {
    "Not on the phone yet"
  }

  struct MailMark: Equatable {
    let key: HarnessMailKey
    let waiting: HarnessMailWaiting
  }

  /// One section of a window's list: a microspace (or, in the "(no macrospace)" window, a
  /// folder) and what the view lists in it.
  struct LocationGroup: Identifiable, Equatable {
    let location: String
    /// The folder, in an anonymous harness's list.
    var folder: HarnessMicrospace?
    /// A scratch microspace (listed last, under Scratch).
    var isScratch: Bool { folder?.scratch == true }
    var mail: [MailMark] = []
    var sessions: [HarnessSessionInfo] = []
    /// The viewers of this microspace's files, by file name.
    var viewers: [ViewerEntry] = []
    /// The sessions on this microspace's files the phone can't open (an editor), by
    /// file name: a greyed-out row each, after the viewers.
    var files: [ViewerEntry] = []
    var inactive: [HarnessConversation] = []
    /// The files with an attached agent but no view open (item 084222), by file name: a row
    /// each, after the file sessions, its `agents` under it.
    var closedFiles: [ViewerEntry] = []
    /// Its roll-up (navigation states isos-3): the highest state of its agents and their
    /// shells (`rollUpLevels`), whatever the view lists; Off with none.
    var state = NavRollUp.highest(levels: [])
    var id: String { location }

    /// Something the view lists is in it: the Sessions view lists only such sections.
    var holdsListed: Bool {
      !mail.isEmpty || !sessions.isEmpty || !viewers.isEmpty || !files.isEmpty || !inactive.isEmpty
        || !closedFiles.isEmpty
    }

    /// The agents listed under their files' rows rather than in `sessions`.
    var attachedAgents: [HarnessSessionInfo] {
      (viewers + files + closedFiles).flatMap(\.agents)
    }
  }

  /// A viewer session as its row shows it; in `closedFiles`, a file with no view open,
  /// `info` its first agent's.
  struct ViewerEntry: Identifiable, Equatable {
    let info: HarnessSessionInfo
    /// Its file, relative to its microspace's root.
    let path: String
    /// The file isn't there (the viewer waits for it).
    var missing = false
    /// The running agents attached to the file (item 084222), each a child row under the
    /// file's: more than one when a package was copied (a copy keeps its `about`).
    var agents: [HarnessSessionInfo] = []
    /// The attached agents not running (034800), child rows after `agents`: an inactive
    /// conversation whose `about` is the file. A closed file with only these has a stand-in
    /// `info` (`closedFileInfo`), since no session stands for it.
    var inactiveAgents: [HarnessConversation] = []
    var id: String { info.session }

    /// The stand-in session of a closed file with no running agent: kind `file`, an id no
    /// session has, so the row keeps its own identity.
    nonisolated static func closedFileInfo(path: String, location: String) -> HarnessSessionInfo {
      HarnessSessionInfo(session: "file:" + path, kind: "file", location: location, watchers: 0)
    }

    var name: String { (path as NSString).lastPathComponent }
    /// The file's folder within its microspace; nil at the root.
    var folder: String? {
      let folder = (path as NSString).deletingLastPathComponent
      return folder.isEmpty ? nil : folder
    }
  }

  /// A window's list as its view shows it: the sections, and how many inactive
  /// conversations the view hides.
  struct Listing: Equatable {
    var groups: [LocationGroup]
    var hidden: Int
    /// The shared scratch microspace (its absolute location), in the scratch window and a
    /// Scratch entry: the home of the Notes row's notes (isos-9). Nil elsewhere.
    var sharedScratch: String? = nil
    /// The sessions (editors and viewers) on its notes, by file name: under the Notes row,
    /// not their microspace's, so each shows once.
    var notes: [ViewerEntry] = []
  }

  /// One row of a panel's tree (harmonise isos-2): a folder or a microspace, `depth` levels
  /// in, under the folders and microspaces whose fold keys are `parents`, outermost first.
  struct TreeRow: Identifiable, Equatable {
    enum Item: Equatable {
      /// A folder that is no listed microspace: its path from the macrospace's root and its
      /// own name.
      case folder(path: String, name: String)
      case microspace(LocationGroup)
    }
    let item: Item
    let depth: Int
    let parents: [String]
    var id: String {
      switch item {
      case .folder(let path, _): HarnessScreen.folderFoldKey(path)
      case .microspace(let group): group.id
      }
    }
  }

  /// One panel of a window's list (harmonise isos-2; the Mac's tree): a top-level item, a
  /// microspace or a folder, as its first row, and everything under it as rows beneath. The
  /// scratch microspaces have a panel each, the first headed Scratch.
  struct ListPanel: Identifiable, Equatable {
    var rows: [TreeRow]
    /// The first scratch panel: headed Scratch, with its New Scratch button.
    var scratchHeading = false
    var id: String { rows.first?.id ?? "" }
  }

  /// The scratch heading's id (`folder:(scratch)`), as the folders' were.
  nonisolated static let scratchID = "(scratch)"

  /// The listing's microspaces as the Mac's tree, a panel per top-level item: the
  /// macrospace's own row first, then the listing's order (maha's outline, depth first in
  /// Finder's order). Each folder on a microspace's path is a row, once, unless it is itself a
  /// listed microspace, which then holds the rows under it; an absolute location (anonymous,
  /// scratch) has no folders. The scratch microspaces come last.
  nonisolated static func listPanels(_ groups: [LocationGroup]) -> [ListPanel] {
    let listed = Set(groups.map(\.location))
    let ordered =
      groups.filter { !$0.isScratch && $0.location == Self.root }
      + groups.filter { !$0.isScratch && $0.location != Self.root }
    var panels: [ListPanel] = []
    var panelOf: [String: Int] = [:]  // a top-level folder's or microspace's panel
    var seenFolders: Set<String> = []
    for group in ordered {
      let folders =
        group.location.hasPrefix("/") || group.location == Self.root
        ? [] : HarnessLocation.heading(group.location, folder: nil, macrospace: "").folders
      let top = folders.first ?? group.location
      let index: Int
      if let known = panelOf[top] {
        index = known
      } else {
        index = panels.count
        panels.append(ListPanel(rows: []))
        panelOf[top] = index
      }
      var parents: [String] = []
      for depth in folders.indices {
        let path = folders[...depth].joined(separator: "/")
        if listed.contains(path) {
          parents.append(path)  // a microspace holding this one: its row is the folder's
          continue
        }
        let key = Self.folderFoldKey(path)
        if seenFolders.insert(path).inserted {
          panels[index].rows.append(
            TreeRow(item: .folder(path: path, name: folders[depth]), depth: depth, parents: parents))
        }
        parents.append(key)
      }
      panels[index].rows.append(
        TreeRow(item: .microspace(group), depth: folders.count, parents: parents))
    }
    for (index, group) in groups.filter(\.isScratch).enumerated() {
      panels.append(
        ListPanel(
          rows: [TreeRow(item: .microspace(group), depth: 0, parents: [])],
          scratchHeading: index == 0))
    }
    return panels
  }

  /// What `harness`'s list shows in `view`: the screen's, and the switcher card's miniature.
  static func listing(
    of harness: HarnessConnection, view: AgentFilter, scratchOnly: Bool = false,
    stored: StoredScratchRows? = nil, selected: HarnessSessionID? = nil, showsIdle: Bool = false
  ) -> Listing {
    let anonymous: Bool = harness.anonymous
    let mail: [HarnessMailKey: HarnessMailWaiting] = anonymous ? [:] : harness.mail.waiting
    // A Scratch entry whose reader has not listed yet shows the rows last listed (074814),
    // not tappable: they are no session of the reader's. The live listing replaces them.
    if scratchOnly, harness.folders.items == nil, let stored {
      return Self.listing(
        sessions: [], summaries: [:], mail: [:], inactive: stored.conversations,
        folders: stored.microspaces, anonymous: anonymous, root: harness.root, view: view,
        scratchOnly: true, reminders: [], selected: selected, outline: nil)
    }
    let folders: [HarnessMicrospace] = harness.folders.items ?? []
    let stamps = harness.summaries.values.compactMap(\.conversation)
      + harness.sessions.compactMap { $0.summary?.conversation }
      + harness.inactiveConversations.map(\.stamp)
    let reminders = Set(stamps.filter { harness.hasReminders(stamp: $0) })
    AppLog.logAgentList(harness.inactiveConversations)
    // The rows scopekit's one rule lists over the harness's tree, with this app's facts (082752).
    let idle = harness.idleSessions()
    let listedKeys = harness.outline.map { outline in
      harness.navTree.listedKeys(
        view,
        facts: Self.navFacts(
          sessions: harness.sessions, summaries: harness.summaries,
          inactive: harness.inactiveConversations, outline: outline, selected: selected,
          reminders: reminders, idle: idle),
        showsIdle: showsIdle)
    }
    return Self.listing(
      sessions: harness.sessions, summaries: harness.summaries,
      mail: mail, inactive: harness.inactiveConversations,
      folders: folders, anonymous: anonymous, root: harness.root, view: view,
      scratchOnly: scratchOnly, reminders: reminders, selected: selected, outline: harness.outline,
      showsIdle: showsIdle, idle: idle, listedKeys: listedKeys)
  }

  /// The facts scopekit's `listedKeys` asks of the app, one source for both kinds of agent
  /// node: a running agent's from its summary (`conversation(running:)`), an inactive one's from
  /// its listing entry (`NavFacts.inactive`). A node of neither has no facts.
  nonisolated static func navFacts(
    sessions: [HarnessSessionInfo], summaries: [HarnessSessionID: HarnessSessionSummary],
    inactive: [HarnessConversation], outline: NavSections, selected: HarnessSessionID?,
    reminders: Set<String>, idle: Set<HarnessSessionID>
  ) -> NavFacts {
    let running = Dictionary(sessions.map { ($0.session, $0) }, uniquingKeysWith: { first, _ in first })
    var stopped: [String: HarnessConversation] = [:]
    for conversation in inactive {
      if let key = outline.agentKey(id: conversation.id, at: conversation.location) {
        stopped[key] = stopped[key] ?? conversation
      }
    }
    return NavFacts(
      agent: { node in
        if let session = node.session, let info = running[session] {
          return Self.conversation(
            running: info, summaries, isSelected: session == selected, reminders: reminders,
            isIdle: idle.contains(session))
        }
        if let conversation = stopped[node.key] {
          return NavFacts.inactive(
            conversation, selected: false, hasReminders: reminders.contains(conversation.stamp))
        }
        return AgentFilter.Conversation(isRunning: false)
      },
      isSelected: { node in node.session != nil && node.session == selected })
  }

  /// Finder's order for names (scopekit's `NavOrder.natural`, the one order of the tree: The user,
  /// 4 Dec): `item 2` before `item 10`, case aside.
  nonisolated static func naturalPrecedes(_ a: String, _ b: String) -> Bool {
    NavOrder.natural(a, b) == .orderedAscending
  }

  /// Locations in Finder's order, folder by folder, so `tools` and `tools/extra` come before
  /// `tools-x`; equal ones (by that order) by their text.
  nonisolated static func locationPrecedes(_ a: String, _ b: String) -> Bool {
    let x = a.split(separator: "/").map(String.init)
    let y = b.split(separator: "/").map(String.init)
    if x.lexicographicallyPrecedes(y, by: naturalPrecedes) { return true }
    if y.lexicographicallyPrecedes(x, by: naturalPrecedes) { return false }
    return a < b
  }

  /// Whether the window whose macrospace is at `root` is the scratch macrospace's own (the user,
  /// 20 Nov: scratch belongs only there). Every harness lists the scratch microspaces, as
  /// `scratch` rows by absolute location, so the window is the one whose root directly holds
  /// one. Never an anonymous window, which serves no macrospace.
  nonisolated static func isScratchWindow(
    root: String?, folders: [HarnessMicrospace], anonymous: Bool
  ) -> Bool {
    scratchWindowIndex(windows: [(root, anonymous)], scratchRows: folders) != nil
  }

  /// Which of the windows (their roots, and whether anonymous) is the scratch macrospace's
  /// own, from the scratch rows any of them serves (all of them serve the same): the first
  /// whose root directly holds a scratch row's folder. Nil when none does, or when no scratch
  /// microspace is known yet.
  nonisolated static func scratchWindowIndex(
    windows: [(root: String?, anonymous: Bool)], scratchRows: [HarnessMicrospace]
  ) -> Int? {
    let parents = Set(
      scratchRows.filter(\.scratch).map { ($0.location as NSString).deletingLastPathComponent })
    return windows.firstIndex { window in
      guard !window.anonymous, let root = window.root, !root.isEmpty else { return false }
      let base = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
      return parents.contains(base)
    }
  }

  /// The same, among the windows of one Mac (`mac`, a `HarnessConnection.macID`) alone: the
  /// scratch macrospace is one per machine, so another Mac's window with the same root is not
  /// it. The index is into `windows`.
  nonisolated static func scratchWindowIndex(
    windows: [(root: String?, anonymous: Bool, mac: String)], scratchRows: [HarnessMicrospace],
    onMac mac: String
  ) -> Int? {
    let indices = windows.indices.filter { windows[$0].mac == mac }
    let found = scratchWindowIndex(
      windows: indices.map { (windows[$0].root, windows[$0].anonymous) }, scratchRows: scratchRows)
    return found.map { indices[$0] }
  }

  /// A macrospace's root, as a location.
  nonisolated static let root = "."

  /// The sessions, mail marks and inactive conversations by location, as the filter lists
  /// them (MacsSharedCore's `AgentFilter`, the Mac's rule; harmonise isos-5), in order of
  /// location.
  /// The mover isn't listed, and a macrospace's root has no section of its own (the user,
  /// 12 Nov: "it's just confusing"), unless something listed is there: it holds no
  /// microspace's sessions, only the mover's.
  /// Sessions and mail are always listed, except a paused session in Active: an agent
  /// unless it has mail or asks for something, a terminal labelled paused
  /// (`AgentFilter.lists`); its microspace keeps its row in the other filters. An inactive
  /// conversation in All Agents and All Files; in Active when it is red (Failed, or Held with
  /// mail), has mail, or is active elsewhere; in Attention only when red
  /// (`NavFacts.inactive`, 082752). A viewer is listed in its file's microspace, which its
  /// summary names (`microspace`), not at its session's location (the file's folder, which
  /// needn't be a microspace); one with no summary yet has no place, so waits for it. So is
  /// a session on a file the phone doesn't open (an editor, or a later kind whose summary
  /// names a `path` and `microspace`), in `files`. Every location the window knows of has a section (each
  /// of `folders`, the harness's list of the window's microspaces, plus any with sessions,
  /// mail or conversations the list hasn't caught up with). A microspace is in All Agents and
  /// All Files, and so is a folder holding one; in Active only one with something
  /// listed (an idle microspace drops, and a folder holding only idle ones with it), and any
  /// other folder only with something listed, or at All Files, where it holds its files
  /// (`AgentFilter.listsContainer`). Only All Files lists a file's view or editor, which has
  /// no agent (`AgentFilter.listsFile`; item 155950), unless it is selected. An agent with a
  /// reminder (its conversation's stamp in `reminders`) is listed in every filter but
  /// Selected, running or not (`AgentFilter.active`); an idle or asleep one with only a
  /// reminder is listed only when `showsIdle` is on (000132). Its microspace and
  /// folders follow it, as for any listed agent. Only an anonymous harness's sections keep their
  /// folder, for its name and icon; a macrospace's are headed by their location.
  /// `selected` is the agent the list treats as selected: Active keeps it asleep, and
  /// Selected lists it alone, under its microspace and folders, with no shells, files, mail,
  /// notes or hidden count (backlog 042437).
  nonisolated static func listing(
    sessions: [HarnessSessionInfo],
    summaries: [HarnessSessionID: HarnessSessionSummary] = [:],
    mail: [HarnessMailKey: HarnessMailWaiting],
    inactive: [HarnessConversation], folders: [HarnessMicrospace], anonymous: Bool,
    root: String? = nil, view: AgentFilter, scratchOnly: Bool = false,
    reminders: Set<String> = [], selected: HarnessSessionID? = nil, outline: NavSections? = nil,
    showsIdle: Bool = false, idle: Set<HarnessSessionID> = [], listedKeys: Set<String>? = nil
  ) -> Listing {
    // The outline (isos-5), when the harness sends one, says which microspace each agent sits
    // in and the agents' order; without one, the summaries' locations and starred first.
    func sessionLocation(_ info: HarnessSessionInfo) -> String {
      outline?.sessionLocations[info.session] ?? info.location
    }
    func conversationLocation(_ conversation: HarnessConversation) -> String {
      outline?.agentPlace(id: conversation.id, at: conversation.location)?.microspace
        ?? conversation.location
    }
    // Scratch microspaces belong to the scratch macrospace's own window only (macs 1.146.0
    // and 1.154.3): every other window, anonymous or not, leaves out the harness's scratch
    // rows, and what is at their locations. In the scratch window the harness lists each
    // twice, by walking its root (relative location, the folder's name) and as a scratch row
    // (absolute location, title); the row is the one shown, and it takes what the relative
    // one would have had.
    let scratchRows = folders.filter(\.scratch)
    let scratchWindow = Self.isScratchWindow(root: root, folders: folders, anonymous: anonymous)
    var scratchPlace: [String: String] = [:]  // the walk's relative location -> the row's
    var hiddenLocations: Set<String> = []
    let shown: [HarnessMicrospace]
    if scratchOnly {
      // A Scratch entry (no shared window of the Mac is its own scratch window): only the
      // scratch rows, and what is at their locations, from whichever harness backs it.
      shown = scratchRows
    } else if scratchWindow {
      for row in scratchRows {
        let name = (row.location as NSString).lastPathComponent
        if scratchPlace[name] == nil { scratchPlace[name] = row.location }
      }
      shown = folders.filter { $0.scratch || scratchPlace[$0.location] == nil }
    } else {
      hiddenLocations = Set(scratchRows.map(\.location))
      shown = folders.filter { !$0.scratch }
    }
    func place(_ location: String) -> String { scratchPlace[location] ?? location }
    let sharedScratch =
      scratchOnly || scratchWindow
      ? ScratchNotes.sharedLocation(scratchRows: scratchRows.map(\.location)) : nil
    var notes: [ViewerEntry] = []
    /// A session on a note: kept for the Notes row.
    func isNote(_ microspace: String, _ path: String) -> Bool {
      sharedScratch != nil && place(microspace) == sharedScratch && ScratchNotes.isNote(path: path)
    }
    var byLocation: [String: LocationGroup] = [:]
    for folder in shown {
      byLocation[folder.location] = LocationGroup(
        location: folder.location, folder: anonymous || folder.scratch ? folder : nil)
    }
    for info in sessions.sorted(by: {
      HarnessConnection.order($0.session) < HarnessConnection.order($1.session)
    }) {
      if view == .selected && info.session != selected { continue }  // the selected agent alone
      if info.kind == HarnessKinds.viewer {
        let summary = summaries[info.session] ?? info.summary
        guard let microspace = summary?.microspace, let path = summary?.path else { continue }
        if isNote(microspace, path) {
          notes.append(
            ViewerEntry(
              info: info, path: path, missing: summary?.state == ViewerState.missing.rawValue))
          continue
        }
        // A view has no agent, so only All Files lists it, or the selected one (item 155950);
        // an attached agent has its own row, under its file's.
        if !view.listsFile(isSelected: info.session == selected) { continue }
        byLocation[place(microspace), default: LocationGroup(location: place(microspace))].viewers
          .append(
          ViewerEntry(
            info: info, path: path, missing: summary?.state == ViewerState.missing.rawValue))
        continue
      }
      if info.kind == HarnessKinds.mover { continue }  // not shown (12 Nov)
      // An older harness still serves Reports: not a session, and no longer shown.
      if info.kind == HarnessKinds.reports { continue }
      if info.kind == HarnessKinds.resume { continue }  // the resume strip, not a session
      if info.kind == HarnessKinds.audit { continue }  // the Audit trail row, not a session
      // No terminal rows, as on the Mac: a terminal is reached through its folder session.
      if info.kind == HarnessKinds.terminal { continue }
      // A file's session the phone doesn't open (an `editor`, fx-macroharness 1.90.0, or a
      // later kind with a file): in its file's microspace, as a viewer, since its location
      // is the file's folder; an editor waits for its summary, as a viewer does.
      if info.kind != HarnessKinds.agent && info.kind != HarnessKinds.terminal {
        let summary = summaries[info.session] ?? info.summary
        if let microspace = summary?.microspace, let path = summary?.path {
          if isNote(microspace, path) {
            notes.append(ViewerEntry(info: info, path: path))
            continue
          }
          if !view.listsFile(isSelected: info.session == selected) { continue }  // as a viewer
          byLocation[place(microspace), default: LocationGroup(location: place(microspace))].files
            .append(ViewerEntry(info: info, path: path))
          continue
        }
        if info.kind == HarnessKinds.editor { continue }
      }
      let at = place(sessionLocation(info))
      var group = byLocation[at, default: LocationGroup(location: at)]
      // The tree's rule (`listedKeys`) when the outline holds the agent, else the same rule
      // on its facts.
      let listed: Bool
      if let listedKeys, let key = outline?.sessionKeys[info.session] {
        listed = listedKeys.contains(key)
      } else {
        listed = view.lists(
          Self.conversation(
            running: info, summaries, isSelected: info.session == selected, reminders: reminders,
            isIdle: idle.contains(info.session)),
          showsIdle: showsIdle)
      }
      if listed { group.sessions.append(info) }
      byLocation[at] = group
    }
    func byName(_ a: ViewerEntry, _ b: ViewerEntry) -> Bool {
      switch NavOrder.natural(a.name, b.name) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame:
        (a.path, HarnessConnection.order(a.info.session))
          < (b.path, HarnessConnection.order(b.info.session))
      }
    }
    for location in byLocation.keys {
      if (byLocation[location]?.viewers.count ?? 0) > 1 { byLocation[location]?.viewers.sort(by: byName) }
      if (byLocation[location]?.files.count ?? 0) > 1 { byLocation[location]?.files.sort(by: byName) }
    }
    // An attached agent is a child row under its file's row (item 084222, as the Mac's
    // macs-13): under the file's view or editor when one is open, else under a row of the
    // closed file in its own microspace. A lost one (no file) keeps a row of its own, and
    // Selected lists the selected agent alone.
    /// Puts an attached agent under its file's open view (a viewer first, then an editor) in
    /// its own microspace's section, or one its location names (`AttachedAgent`); every
    /// agent of one file under the one view.
    func nestUnderView(
      path: String, from location: String, agentAt agentLocation: String,
      _ add: (inout ViewerEntry) -> Void
    ) -> Bool {
      let places = [location] + byLocation.keys.sorted().filter {
        $0 != location && AttachedAgent.sameMicrospace(agentLocation, $0)
      }
      for at in places {
        if let index = byLocation[at]?.viewers.firstIndex(where: { $0.path == path }) {
          add(&byLocation[at]!.viewers[index])
          return true
        }
        if let index = byLocation[at]?.files.firstIndex(where: { $0.path == path }) {
          add(&byLocation[at]!.files[index])
          return true
        }
      }
      return false
    }
    if view != .selected {
      for location in byLocation.keys.sorted() {
        guard let group = byLocation[location] else { continue }
        var kept: [HarnessSessionInfo] = []
        for info in group.sessions {
          let summary = summaries[info.session] ?? info.summary
          guard info.kind == HarnessKinds.agent, let path = summary?.attachedFilePath,
            summary?.packageNotice != .lost
          else {
            kept.append(info)
            continue
          }
          if nestUnderView(path: path, from: location, agentAt: info.location, { $0.agents.append(info) }) {
            continue
          }
          // One closed-file row per file, however many agents it has.
          if let index = byLocation[location]?.closedFiles.firstIndex(where: { $0.path == path }) {
            byLocation[location]?.closedFiles[index].agents.append(info)
          } else {
            byLocation[location]?.closedFiles.append(ViewerEntry(info: info, path: path, agents: [info]))
          }
        }
        byLocation[location]?.sessions = kept
      }
    }
    // Starred agents first in their group, in their usual order (scopekit 7.2.0's shared
    // rule; arch backlog 20261124063355). A file's view has no agent, so no star: an
    // attached agent's star is on its own row (item 084222).
    func starred(_ info: HarnessSessionInfo) -> Bool {
      (summaries[info.session] ?? info.summary)?.agentIsStarred == true
    }
    // With the outline, its order instead: one Finder order, nothing first (4 Dec).
    for location in byLocation.keys {
      guard var group = byLocation[location] else { continue }
      if let outline {
        group.sessions = NavSections.ordered(group.sessions) { outline.sessionRanks[$0.session] }
      } else {
        group.sessions = HarnessStarred.starredFirst(group.sessions, isStarred: starred)
      }
      byLocation[location] = group
    }
    let marks = mail.sorted {
      ($0.key.microspace, $0.key.conversation ?? "") < ($1.key.microspace, $1.key.conversation ?? "")
    }
    for (key, waiting) in marks where view != .selected {
      byLocation[place(key.microspace), default: LocationGroup(location: place(key.microspace))].mail
        .append(MailMark(key: key, waiting: waiting))
    }
    var hidden = 0
    for conversation in inactive {  // newest first, as listed
      let at = place(conversationLocation(conversation))
      if byLocation[at] == nil { byLocation[at] = LocationGroup(location: at) }
      // One rule with the Mac's: a failed or held agent is red, so Active and Attention list
      // it, and mail counts (scopekit's `NavFacts.inactive`; 082752).
      let facts = NavFacts.inactive(
        conversation, selected: false, hasReminders: reminders.contains(conversation.stamp))
      let listed: Bool
      if let listedKeys, let key = outline?.agentKey(id: conversation.id, at: conversation.location) {
        listed = listedKeys.contains(key)
      } else {
        listed = view.lists(facts, showsIdle: showsIdle)
      }
      guard listed else {
        if view != .selected { hidden += 1 }
        continue
      }
      // An attached agent not running is a child row under its file's row too (034800: it
      // listed as a row of its own, named for the file, and the file showed no agent); a lost
      // one keeps its own row.
      if view != .selected, let path = AttachedAgent.file(of: conversation) {
        let add: (inout ViewerEntry) -> Void = { $0.inactiveAgents.append(conversation) }
        if nestUnderView(path: path, from: at, agentAt: conversation.location, add) { continue }
        // Only its star lists it under Active: no closed file row is brought in for it
        // (175648; the plain rule of 232647).
        var unstarred = facts
        unstarred.isStarred = false
        if view == .active, !view.lists(unstarred) {
          hidden += 1
          continue
        }
        if let index = byLocation[at]?.closedFiles.firstIndex(where: { $0.path == path }) {
          byLocation[at]?.closedFiles[index].inactiveAgents.append(conversation)
        } else {
          byLocation[at]?.closedFiles.append(
            ViewerEntry(
              info: ViewerEntry.closedFileInfo(path: path, location: at), path: path,
              inactiveAgents: [conversation]))
        }
        continue
      }
      byLocation[at]?.inactive.append(conversation)
    }
    for location in byLocation.keys where (byLocation[location]?.closedFiles.count ?? 0) > 1 {
      byLocation[location]?.closedFiles.sort(by: byName)
    }
    // Each section's roll-up (isos-3): every agent and terminal in it, with its shells, listed
    // or not; a file's agent in its file's microspace.
    var levels: [String: [(StateLevel2, Bool)]] = [:]
    for info in sessions {
      let summary = summaries[info.session] ?? info.summary
      let found = Self.rollUpLevels(info, summary: summary)
      guard !found.isEmpty,
        let at = info.kind == HarnessKinds.viewer || info.kind == HarnessKinds.editor
          ? summary?.microspace : sessionLocation(info)
      else { continue }
      levels[place(at), default: []] += found
    }
    for conversation in inactive {
      levels[place(conversationLocation(conversation)), default: []] += Self.rollUpLevels(conversation)
    }
    for (location, found) in levels where byLocation[location] != nil {
      byLocation[location]?.state = NavRollUp.highest(levels: found)
    }
    for location in byLocation.keys {
      guard let inactive = byLocation[location]?.inactive, inactive.count > 1 else { continue }
      if let outline {
        byLocation[location]?.inactive = NavSections.ordered(inactive) {
          outline.agentPlace(id: $0.id, at: $0.location)?.place.rank
        }
      } else {
        byLocation[location]?.inactive = HarnessStarred.starredFirst(inactive, isStarred: \.isStarred)
      }
    }
    // A microspace is listed in every filter but Active and Selected, and so is a folder
    // holding one; they list only what holds something listed. At All Files a folder holds its
    // files, which list (`holdingListedFile`).
    let microspaces = shown.filter { !$0.plain }.map(\.location)
    let scratchLocations = Set(scratchRows.map(\.location))
    let listed = byLocation.values.filter { group in
      (!scratchOnly || scratchLocations.contains(group.location))
        && !hiddenLocations.contains(group.location)
        && view.listsContainer(
          holdingListed: group.holdsListed,
          holdingMicrospace: microspaces.contains { Self.holds(group.location, $0) },
          isMicrospace: microspaces.contains(group.location),
          holdingListedFile: view.showsFileTree)
        && (anonymous || group.location != Self.root || group.holdsListed)
    }
    guard anonymous else {
      return Listing(
        groups: listed.sorted {
          $0.isScratch != $1.isScratch ? !$0.isScratch : Self.locationPrecedes($0.location, $1.location)
        },
        hidden: hidden, sharedScratch: sharedScratch, notes: notes)
    }
    // Absolute locations sort by their folders' names, as the Mac lists them.
    func key(_ group: LocationGroup) -> (Int, String, String) {
      (
        group.isScratch ? 1 : 0, sectionTitle(group.location, folder: group.folder).lowercased(),
        group.location
      )
    }
    return Listing(
      groups: listed.sorted { key($0) < key($1) }, hidden: hidden, sharedScratch: sharedScratch,
      notes: notes)
  }

  /// Whether the folder at `location` is above `other` (not the same one): the root holds
  /// every relative location; any other folder those under its path.
  nonisolated static func holds(_ location: String, _ other: String) -> Bool {
    if location == other { return false }
    if location == root { return !other.hasPrefix("/") }
    return other.hasPrefix(location.hasSuffix("/") ? location : location + "/")
  }

  /// A running session as the views' rule sees it. An agent: paused, and asking (waiting
  /// for the user or for an approval), from its summary's state; with mail, from its summary.
  /// A terminal: paused when its summary's label says so. Any other kind: just running.
  /// An agent whose conversation's stamp is in `reminders` has a reminder. `isIdle` is the
  /// harness's `idleSessions()`: idle past `AgentFilter.idleLinger` (154511).
  nonisolated static func conversation(
    running info: HarnessSessionInfo, _ summaries: [HarnessSessionID: HarnessSessionSummary],
    isSelected: Bool = false, reminders: Set<String> = [], isIdle: Bool = false
  ) -> AgentFilter.Conversation {
    let summary = summaries[info.session] ?? info.summary
    guard info.kind == HarnessKinds.agent else {
      return AgentFilter.Conversation(
        isRunning: true, isSelected: isSelected,
        isPaused: info.kind == HarnessKinds.terminal && summary?.paused == true)
    }
    let status = HarnessRowText.status(summary)
    return AgentFilter.Conversation(
      isRunning: true, hasMail: (summary?.mail ?? 0) > 0, isSelected: isSelected,
      isPaused: status == .paused,
      isAsking: status == .waiting || status == .approval || summary?.needsAttention == true,
      hasReminders: summary?.conversation.map(reminders.contains) ?? false,
      isIdle: isIdle, waitingOnYou: summary?.agentStatus.waitingOnYou ?? false,
      isStarred: summary?.isStarred ?? false)
  }

  /// Resumes an inactive conversation in a new agent session and pushes its agent's screen
  /// (083040: its conversation, shells and reminders, as a running agent's row pushes); one a
  /// MICA outside this window holds can't be, so say why.
  private func resume(_ conversation: HarnessConversation) {
    guard let harness = state.harness(ref.pairingID), !starting else { return }
    if conversation.activeElsewhere {
      failure = HarnessRowText.activeElsewhere(conversation)
      return
    }
    starting = true
    Task {
      let result = await harness.resume(conversation)
      starting = false
      switch result {
      case .success(let session):
        actions.openLevel(
          HarnessLevelRef.agent(
            session, title: HarnessRowText.inactiveTitle(conversation), pairingID: harness.id,
            location: conversation.location,
            path: state.filter(window: harness.id).showsFileTree ? level?.path ?? "" : ""))
      case .failure(let failure):
        self.failure = failure.message
      }
    }
  }

  private func start(_ kind: NewSessionKind, at location: String) {
    guard let harness = state.harness(ref.pairingID), !starting else { return }
    starting = true
    Task {
      let result = await harness.startAgent(at: location)
      starting = false
      switch result {
      case .success(let session):
        actions.openSession(HarnessSessionRef(pairingID: harness.id, session: session))
      case .failure(let failure):
        self.failure = failure.message
      }
    }
  }

  private func delete(_ target: ConversationTarget) {
    guard let harness = state.harness(ref.pairingID) else { return }
    Task {
      if let text = await harness.deleteConversation(target.id, at: target.location) {
        failure = text
      }
    }
  }

  /// Sends the rename: a pending one says so under the list; a refusal brings the alert
  /// back with the harness's words and the name as typed.
  private func rename(_ target: RenameTarget, to name: String) {
    guard let harness = state.harness(ref.pairingID) else { return }
    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    Task {
      switch await harness.renameConversation(target.stamp, at: target.location, to: typed) {
      case .renamed: break
      case .pending: renameNote = RenameNote(text: RenameOutcome.pendingNote)
      case .refused(let text):
        var again = target
        again.refusal = text
        // Let the first alert finish going before the second comes.
        try? await Task.sleep(for: .milliseconds(300))
        renameText = typed
        renaming = again
      }
    }
  }

  /// A note shown under the list after a pending rename; a new one restarts its timer.
  struct RenameNote: Equatable {
    let id = UUID()
    let text: String
  }

  private func stop(_ info: HarnessSessionInfo) {
    guard let harness = state.harness(ref.pairingID) else { return }
    Task {
      if let text = await harness.stop(info.session) { failure = text }
    }
  }

  /// Closes a file's session (its viewer or editor), never only its agent.
  private func close(_ info: HarnessSessionInfo) {
    guard let harness = state.harness(ref.pairingID) else { return }
    Task {
      if let text = await harness.close(info.session) { failure = text }
    }
  }
}

/// A plain section heading in the window's list, no icon: the services groups' headings
/// (isos-6) and Scratch's. Its own casing, in the section's style: the Files app's heading
/// where the section has `.headerProminence(.increased)` (091655), as a microspace's has.
struct ListHeading: View {
  let title: String

  var body: some View {
    Text(title)
      .textCase(nil)
      .accessibilityAddTraits(.isHeader)
  }
}

/// A section's heading (10 Nov): the Mac sidebar's icon, then the path from the
/// macrospace's root, the folders above grey and the name bold. Too long, it loses its
/// start (`…fx-isoscope`), so the name always shows.
struct SectionHeading: View {
  let heading: HarnessLocation.Heading

  var body: some View {
    HStack(spacing: 6) {
      HeadingIconView(icon: heading.icon, textStyle: .body, scale: .small)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.path(heading))
        .lineLimit(1)
        .truncationMode(.head)
    }
    .textCase(nil)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(heading.text)
    .accessibilityAddTraits(.isHeader)
  }

  /// The path, styled: each folder and separator grey, the name bold in the primary
  /// colour.
  static func path(_ heading: HarnessLocation.Heading) -> AttributedString {
    var path = AttributedString()
    for folder in heading.folders {
      var part = AttributedString(folder + HarnessLocation.Heading.separator)
      part.foregroundColor = .secondary
      path += part
    }
    var name = AttributedString(heading.name)
    name.foregroundColor = .primary
    name.inlinePresentationIntent = .stronglyEmphasized
    return path + name
  }
}

/// One row of a window's list, drawn as the Mac's sidebar row (FXMacroscope's
/// `SessionRow`, v1.30.6; the user, 10 Nov): on the left the agent's state icon (scopekit's
/// sparkle in its state's look, pulsing while it works; isos-3, item 184507, as the Mac's
/// row leads with it) and the name (the row sits at the agent's home in the tree; where it
/// works away from home is a small line under the name, `workingIn`); on the right the
/// fixed slots (`RowSlot`, item 023946): background commands, mail, and the time since it
/// was last active, each keeping its width when empty, then the status column left empty,
/// so the captions line up with a file row's, whose
/// agent's sparkle sits there. An inactive row (`quiet`) is the Mac's ghost row: its name
/// grey and italic, its icon at half strength only when stopped. The mail slot shows a bare
/// envelope for unread mail (1.105.0, the user, 15 Nov: the number added nothing; its count
/// only in what a screen reader says), else the mail receiver's outlined envelope
/// (`mailSymbol`; MacsSharedCore's `MailRecipientMark` says the rest, as the Mac's).
struct HarnessSidebarRow: View {
  let title: String
  var emphasised = false
  var mail: Int? = nil
  /// The conversation is its microspace's mail recipient: nominated or followed.
  var recipientMark: MailRecipientMark? = nil
  var lastActive: Date? = nil
  let status: SessionStatusKind
  /// Who started the agent and for what (`HarnessRowText.startedBy`), when another agent
  /// did: a small line under the name. Nil draws the row as it was.
  var startedBy: String? = nil
  /// The agent's own progress (`set-progress`, scki 6.24.1): the bar alone on the small
  /// second line, before `startedBy`, dimmed once it is stale; its words are on the agent's
  /// own screen (23 Nov; arch backlog 20261123040919), and in the row's spoken
  /// label. A label with no total draws nothing here. Nil draws no bar.
  var progress: HarnessAgentProgress? = nil
  /// Where the agent works, from its home (`HarnessRowText.workingIn`, item 102545:
  /// `./src/views`, `$/docs/plans`): a small line of its own under the name, as the phone has
  /// no columns for the Mac's Working In; cut in the middle to fit
  /// (`HarnessRowText.workingInCuts`). Nil, at home, draws no line.
  var workingIn: String? = nil
  /// What a screen reader says for the whole row.
  let label: String
  /// The open ask's notification was dismissed on some device (`HarnessRowText.isDismissed`):
  /// a small crossed-out bell; the ask still waits, so the name stays bolder.
  var dismissed = false
  /// How many background commands the agent's shells hold
  /// (`HarnessSessionSummary.backgroundCommandCount`): a small gear and the number; none
  /// at 0.
  var background = 0
  /// The agent is starred (`/star` in it; arch backlog 20261124063355): a small star after
  /// the name. Set by asking the agent, so the row has no menu item for it.
  var starred = false
  /// The agent stays awake (`/stay-awake-on`; isos-2, item 013528): a small quiet cup after
  /// the star, as the Mac's.
  var staysAwake = false
  /// A limited agent's words (`HarnessRowText.limitWords`: "Limited · until 18:20"), first
  /// on the small second line, in the status's orange; nil draws the row as it was.
  var limit: String? = nil
  /// A held, stopped or stopping agent's words (`HarnessRowText.noteWords`: "Waiting for a
  /// slot", "Held"), first on the small second line, in the neutral secondary tone; nil
  /// draws the row as it was.
  var note: String? = nil
  /// The agent runs on its microspace's emergency provider (em-isos-1): a small red
  /// `emergency` badge after the name.
  var emergency = false
  /// Where its icon reads its kick: the session's last output tick (item 131522); nil
  /// never spins.
  var kick: CogKick? = nil
  /// What its icon stands for (`RowIconState.agentRow`: the summary's `status`, else the
  /// fallback; `inactiveRow` for an off row); nil draws `status` alone.
  var icon: RowIconState? = nil
  /// An inactive agent's row (the Mac's `isQuiet` and `isItalic`): the name grey and
  /// italic.
  var quiet = false
  /// An agent's row in a list (013635): the icon, the name, and nothing else, so the name
  /// isn't cut short; the chat button and the chevron are the list's. What the row says to a
  /// screen reader stays whole.
  var minimal = false
  /// The agent's own colour (item 091521): a small round swatch of it at full strength after
  /// the name, so the colour is known before the agent is opened. Nil draws none.
  var colour: WindowColor.Name? = nil
  /// Told each slot's frame, in global coordinates, as it is laid out: for the tests that
  /// check the slots line up. Nil measures nothing.
  var slotFrames: ((RowSlot, CGRect) -> Void)? = nil

  /// The leading icon's state: `icon`, else the status's own.
  var leadingIcon: RowIconState { icon ?? .agent(AgentStatus(kind: status)) }
  /// The leading icon's strength: half for an inactive row whose icon is filled (today only
  /// a stopped one), as the Mac's `fadesIcon` (`isQuiet && fill != .outline`); an outline
  /// is faint enough.
  var iconOpacity: Double { quiet && leadingIcon.look().fill != .outline ? 0.5 : 1 }

  /// The mark of a dismissed notification.
  static let dismissedSymbol = "bell.slash"
  /// The mark of a starred agent.
  static let starSymbol = "star.fill"

  /// A small mark after the name.
  enum NameMark: Equatable, Hashable {
    case staysAwake, emergency, dismissed, star
    /// An envelope (`mailSymbol`): filled for mail waiting, outlined for the mail receiver.
    case mail(String)
  }

  /// The marks after the name, in order: the cup, the envelope, the star last, as the Mac's
  /// (104832; 034448). `mailSymbols` are given only where the row has no mail slot: the Mac
  /// draws the receiver's outline and the waiting mail's filled envelope as two marks.
  nonisolated static func nameMarks(
    starred: Bool, staysAwake: Bool = false, emergency: Bool = false, dismissed: Bool = false,
    mailSymbols: [String] = []
  ) -> [NameMark] {
    [staysAwake ? NameMark.staysAwake : nil]
      .compactMap { $0 }
      + mailSymbols.map { NameMark.mail($0) }
      + [emergency ? NameMark.emergency : nil, dismissed ? .dismissed : nil, starred ? .star : nil]
      .compactMap { $0 }
  }

  /// The marks this row draws after its name. A minimal agent row (013635) has no mail slot,
  /// no badge and no time, so the cup, the envelope, the emergency badge and the star come
  /// after the name, as FXMacroscope's (034448); the dismissed bell stays with the full rows.
  var shownMarks: [NameMark] {
    Self.nameMarks(
      starred: starred, staysAwake: staysAwake, emergency: emergency,
      dismissed: dismissed && !minimal,
      mailSymbols: minimal ? mailMarkSymbols : [])
  }

  /// The envelopes after a minimal row's name: the receiver's outline, then the filled one
  /// for waiting mail; both at once, as the Mac's.
  var mailMarkSymbols: [String] {
    [recipientMark == nil ? nil : MailRecipientMark.followed.symbol, (mail ?? 0) > 0 ? Self.unreadMailSymbol : nil]
      .compactMap { $0 }
  }

  /// How many lines an agent row's name may take: two, so a long name wraps (120153, 013635)
  /// while its marks keep their place after it.
  static let minimalTitleLines = 2
  /// At an accessibility text size the marks go under the name: beside it, with the scaled icon
  /// column, they made the row wider than the screen (a coord-* name at the largest size).
  @Environment(\.dynamicTypeSize) private var typeSize

  @ViewBuilder private var marksContent: some View {
    ForEach(shownMarks, id: \.self) { mark in
      switch mark {
      case .staysAwake: StaysAwakeMark()
      case .mail(let symbol):
        Image(systemName: symbol)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .layoutPriority(2)
          .accessibilityIdentifier("mail-mark")
      case .emergency: EmergencyBadge().accessibilityIdentifier("emergency-mark")
      case .dismissed:
        Image(systemName: Self.dismissedSymbol)
          .font(.caption)
          .foregroundStyle(.secondary)
          .layoutPriority(2)
      case .star: StarMark()
      }
    }
  }
  /// The tree's icon column at the default text size: the state icon in it, as
  /// large against its name as Finder's medium sidebar icon (isos-8, arch item
  /// 20261127044935; `044935-nav-icons-spec.md`'s "isos's tree").
  static let iconColumn: CGFloat = 28
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = Self.iconColumn

  var body: some View {
    // A 10 s tick, as the Mac's: the time shows no seconds.
    TimelineView(.periodic(from: .now, by: 10)) { context in
      HStack(spacing: 8) {
        StateIcon(inColumn: true, row: leadingIcon, kick: kick)
          .opacity(iconOpacity)
          .frame(width: iconColumn)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).lineLimit(minimal ? Self.minimalTitleLines : 1).truncationMode(.tail)
            // At an accessibility size one long word ("analysis") is wider than the row's
            // room beside the scaled icon; shrinking it keeps the row inside the screen.
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.5 : 1)
            .fontWeight(emphasised ? .semibold : .medium)
            .italic(quiet)
            .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.foreground))
          if let workingIn, !minimal {
            // The first cut that fits; the last, `$/…/plans`, is cut further by the label.
            ViewThatFits(in: .horizontal) {
              ForEach(HarnessRowText.workingInCuts(workingIn), id: \.self) { cut in
                Text(cut).lineLimit(1).truncationMode(.middle)
              }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("row-working-in")
          }
          if !minimal,
            progress?.fraction != nil || startedBy != nil || limit != nil || note != nil
          {
            HStack(spacing: 4) {
              if let limit {
                Text(limit)
                  .lineLimit(1)
                  .foregroundStyle(status.color)
                  .layoutPriority(1)
                  .accessibilityIdentifier("row-limit")
              } else if let note {
                Text(note)
                  .lineLimit(1)
                  .layoutPriority(1)
                  .accessibilityIdentifier("row-note")
              }
              if let progress, progress.fraction != nil {
                AgentProgressBar(
                  fraction: progress.fraction, text: progress.spoken,
                  stale: progress.isStale(now: context.date))
              }
              if let startedBy {
                Text(startedBy)
                  .lineLimit(1)
                  .truncationMode(.tail)
              }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          if typeSize.isAccessibilitySize, !shownMarks.isEmpty {
            MarksFlow { marksContent }
          }
        }
        .layoutPriority(1)
        if !typeSize.isAccessibilitySize { marksContent }
        Spacer(minLength: 4)
        if let colour { AgentSwatch(name: colour) }
        if !minimal {
        HStack(spacing: RowSlot.spacing) {
          ZStack {
            if background > 0 {
              HStack(spacing: 2) {
                Image(systemName: ShellCommandPresentation.badgeSymbol)
                Text("\(background)").monospacedDigit()
              }
              .fixedSize()
              .accessibilityIdentifier("background-badge")
            }
          }
          .rowSlot(.background)
          .reportingFrame(of: .background, to: slotFrames)
          ZStack { mailMark }
            .rowSlot(.mail)
            .reportingFrame(of: .mail, to: slotFrames)
          ZStack {
            if let time = HarnessRowText.shownTime(lastActive, status: status, now: context.date) {
              Text(time).monospacedDigit()
            }
          }
          .rowSlot(.time)
          .reportingFrame(of: .time, to: slotFrames)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .layoutPriority(2)
        // Empty, as the microspace row's where it has no +, so the captions line up.
        Color.clear.frame(height: 1).trailingColumn(.status)
        }
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
      // Inside the tick, so a progress going stale is heard as it is drawn dimmed.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Self.label(
          label, recipientMark: recipientMark,
          stale: progress?.staleWordsWhenStale(now: context.date),
          dismissed: dismissed, background: background, starred: starred, staysAwake: staysAwake,
          emergency: emergency))
    }
  }

  /// The mail slot's mark (`mailSymbol`); the receiver's help still says whether the user
  /// nominated it.
  @ViewBuilder private var mailMark: some View {
    if let symbol = Self.mailSymbol(mail: mail, recipient: recipientMark) {
      if let recipientMark, symbol != Self.unreadMailSymbol {
        Image(systemName: symbol).help(recipientMark.help)
      } else {
        Image(systemName: symbol)
      }
    }
  }

  /// The mark of unread mail: a filled envelope.
  nonisolated static let unreadMailSymbol = "envelope.fill"

  /// The mail slot's symbol: a filled envelope for mail it hasn't been told about, else
  /// an outlined one for its microspace's mail receiver, nominated or followed (the Mac
  /// draws both as an outline, keeping the filled one for waiting mail), else nil.
  nonisolated static func mailSymbol(mail: Int?, recipient: MailRecipientMark?) -> String? {
    if let mail, mail > 0 { return unreadMailSymbol }
    return recipient == nil ? nil : MailRecipientMark.followed.symbol
  }

  /// What a screen reader says for the row: its own words (which end with the count of
  /// mail, "3 messages of mail", the row drawing a bare envelope), then the mark's, then
  /// "progress not updated for 30 minutes" when its progress is stale.
  nonisolated static func label(
    _ label: String, recipientMark: MailRecipientMark?, stale: String? = nil,
    dismissed: Bool = false, background: Int = 0, starred: Bool = false, staysAwake: Bool = false,
    emergency: Bool = false
  ) -> String {
    [
      label, staysAwake ? StaysAwakeMark.help.lowercased() : nil,
      emergency ? "on the emergency provider" : nil,
      dismissed ? "notification dismissed" : nil, starred ? "starred" : nil,
      recipientMark?.accessibilityLabel, stale.map { "progress " + $0 },
      ShellCommandPresentation.badgeLabel(background),
    ]
    .compactMap { $0 }.joined(separator: ", ")
  }
}

/// A viewer's row: its file's format icon and name, then the file's folder within the
/// microspace, small and grey, when it isn't the root. No status: a viewer has none.
/// Grey while the file is missing. A closed file's row (`closed`, a file whose attached agent
/// runs with no view open; item 084222) looks the same.
struct HarnessViewerRow: View {
  let viewer: HarnessScreen.ViewerEntry
  var closed = false
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = HarnessSidebarRow.iconColumn

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: ViewerPresentation.symbol(ViewerFormat(fileName: viewer.name)))
        .font(.body)
        .foregroundStyle(.secondary)
        .frame(width: iconColumn)
      VStack(alignment: .leading, spacing: 1) {
        Text(viewer.name).lineLimit(1).truncationMode(.middle)
          .fontWeight(.medium)
          .foregroundStyle(viewer.missing ? .secondary : .primary)
      }
      .layoutPriority(1)
      if let folder = viewer.folder {
        Text(folder)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }
      Spacer(minLength: 4)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.label(viewer, closed: closed))
    .accessibilityIdentifier((closed ? "file:" : "viewer:") + viewer.path)
  }

  /// What a screen reader says for the row.
  nonisolated static func label(_ viewer: HarnessScreen.ViewerEntry, closed: Bool = false) -> String {
    ([viewer.name, closed ? "file" : "viewer"] + (viewer.missing ? ["file missing"] : []))
      .joined(separator: ", ")
  }
}

/// A scratch note's row under Notes (isos-9): the note icon, its title (its first line, or
/// its time), and a dot while it is open in a session.
struct ScratchNoteRow: View {
  let title: String
  var open = false
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = HarnessSidebarRow.iconColumn

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "doc.text")
        .font(.body)
        .foregroundStyle(.secondary)
        .frame(width: iconColumn)
      Text(title)
        .fontWeight(.medium)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(1)
      Spacer(minLength: 4)
      if open {
        Image(systemName: "circle.fill")
          .font(.system(size: 7))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
    }
    .padding(.vertical, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.label(title: title, open: open))
  }

  /// What a screen reader says for the row.
  nonisolated static func label(title: String, open: Bool) -> String {
    ([title, "scratch note"] + (open ? ["open"] : [])).joined(separator: ", ")
  }
}

/// The small quiet cup after a stay-awake agent's name, after its star (isos-2, item 013528):
/// the Mac's symbol and words (macs-4's `StaysAwakeMark`).
struct StaysAwakeMark: View {
  nonisolated static let symbol = "cup.and.saucer.fill"
  nonisolated static let help = "Stays awake"

  var body: some View {
    Image(systemName: Self.symbol)
      .font(.caption2)
      .foregroundStyle(.secondary)
      .layoutPriority(2)
      .help(Self.help)
      .accessibilityIdentifier("stays-awake")
  }
}

/// The small yellow star after a starred agent's name (scopekit 7.2.0; backlog 063355).
struct StarMark: View {
  var body: some View {
    Image(systemName: HarnessSidebarRow.starSymbol)
      .font(.caption2)
      .foregroundStyle(.yellow)
      .layoutPriority(2)
      .accessibilityIdentifier("starred")
  }
}

/// A session on a file (an editor, fx-macroharness 1.90.0): the Mac's editor icon, the
/// file's name and folder. Where the harness offers editors (`opens`) the row opens the
/// phone's editor; otherwise (an older hub, or a kind the phone doesn't know) it is greyed
/// out, not hidden, and says "Open on the Mac"; it is not a button then.
struct HarnessFileSessionRow: View {
  let file: HarnessScreen.ViewerEntry
  var opens = false
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = HarnessSidebarRow.iconColumn

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: Self.symbol(file.info.kind))
        .font(.body)
        .frame(width: iconColumn)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 8) {
          Text(file.name)
            .fontWeight(.medium)
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
          if let folder = file.folder {
            Text(folder)
              .font(.caption.monospaced())
              .lineLimit(1)
              .truncationMode(.head)
          }
        }
        if !opens {
          Text(Self.note)
            .font(.caption)
        }
      }
      Spacer(minLength: 4)
    }
    .foregroundStyle(opens ? Color.primary : Color.secondary)
    .padding(.vertical, 2)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(opens ? Self.openLabel(file) : Self.label(file))
    .accessibilityIdentifier("file-session:\(file.path)")
  }

  /// What the row says the phone can't do.
  static let note = "Open on the Mac"

  /// The Mac's editor icon (FXMacroscope's `EditorRowMark.editorSymbol`); a plain
  /// document for a kind the phone doesn't know.
  nonisolated static func symbol(_ kind: String) -> String {
    kind == HarnessKinds.editor ? "square.and.pencil" : "doc"
  }

  /// What a screen reader says for a row that opens the editor: `design.md, editor`.
  nonisolated static func openLabel(_ file: HarnessScreen.ViewerEntry) -> String {
    [file.name, file.info.kind].joined(separator: ", ")
  }

  /// What a screen reader says for the row: `design.md, editor, open on the Mac`.
  nonisolated static func label(_ file: HarnessScreen.ViewerEntry) -> String {
    [file.name, file.info.kind, "open on the Mac"].joined(separator: ", ")
  }
}

/// The small red `emergency` badge on an agent's row and screen (em-isos-1).
struct EmergencyBadge: View {
  var body: some View {
    Text(EmergencyStatus.badge)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .background(Capsule().fill(.red))
      .lineLimit(1)
      .fixedSize()
      .layoutPriority(2)
      .accessibilityIdentifier("emergency-badge")
  }
}

/// An agent session's row, from its summary: the Mac's row (`HarnessSidebarRow`), its
/// name bolder while it waits on the user.
struct HarnessAgentRow: View {
  let info: HarnessSessionInfo
  let summary: HarnessSessionSummary?
  /// Its name instead of `rowTitle`: an attached agent's under its file's row (item 084222).
  var title: String? = nil
  var lastActive: Date? = nil
  var recipientMark: MailRecipientMark? = nil
  /// Where its cog reads its kick, the session's last output tick (item 131522).
  var kick: CogKick? = nil
  /// The agent's own colour (091521), drawn as a swatch on its row.
  var colour: WindowColor.Name? = nil

  var body: some View { sidebarRow }

  /// The row it draws, from the summary (a property, so a test can read what it shows).
  var sidebarRow: HarnessSidebarRow {
    // While the hub restarts or stops the agent (`agent_ending`) the row pulses as working
    // and says so, whatever the agent was doing.
    let ending = HarnessConnection.AgentEnding(summary)
    let status =
      ending != nil
      ? SessionStatusKind.working
      : HarnessRowText.status(summary)
    let limit = HarnessRowText.limitWords(summary, status: status)
    let note = ending == nil ? HarnessRowText.noteWords(summary, status: status) : nil
    return HarnessSidebarRow(
      title: title ?? HarnessRowText.rowTitle(info, summary),
      emphasised: summary?.needsAttention == true, mail: summary?.mail,
      recipientMark: recipientMark, lastActive: lastActive, status: status,
      startedBy: HarnessRowText.startedBy(summary), progress: summary?.progress,
      workingIn: HarnessRowText.workingIn(summary),
      label: HarnessRowText.agentLabel(
        info, summary, words: ending?.words ?? limit ?? note ?? status.words, title: title),
      dismissed: HarnessRowText.isDismissed(summary),
      background: summary?.backgroundCommandCount ?? 0, starred: summary?.agentIsStarred == true,
      staysAwake: summary?.agentStaysAwake == true, limit: limit, note: note,
      emergency: summary?.agentEmergency == true, kick: kick,
      icon: .agentRow(summary), minimal: true, colour: colour)
  }
}

/// A shell under its agent's row (arch's `docs/background-tasks-design.md`, S7): its cog
/// leading the row, as the Mac's (isos-4, item 184507), in its state's look
/// (`RowIconState.shellRow`, agent and worker states design: its `status`, else the fallback
/// from `busy`; its worker's output ticks turn it at half speed; no corner badge when
/// unsandboxed); then the shell's label (`ShellLabelView`, as its bar: `unsandboxed` for `!`,
/// followed by the yellow danger triangle, item 101631: it marks a kind of shell, so it sits
/// after the name, not on the cog's corner, where state goes); then its command's age and
/// state's mark, ticking a
/// minute at a time; the status column stays empty, as an agent's row's (isos-1, arch item
/// 20261128054502: no command text on the row; it's in the VoiceOver label and the row's
/// context menu). An idle shell has no age or mark.
struct HarnessShellRow: View {
  let shell: HarnessShell
  /// The agents' icon column (`HarnessSidebarRow.iconColumn`), so the cog sits as an
  /// agent's sparkle does.
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = HarnessSidebarRow.iconColumn
  /// Where its cog reads its kick: its worker's output ticks; nil never spins.
  var kick: CogKick? = nil
  /// The cog that leads the row, in the shell's state's look.
  var leadingIcon: RowIconState { .shellRow(shell) }
  /// The mark after the name, as its label draws it (`ShellLabelView.dangerMark(_:)`): the
  /// unsandboxed shell's yellow triangle; nil for a sandboxed shell.
  var dangerMark: (symbol: String, tone: StatusTone)? { ShellLabelView.dangerMark(shell.name) }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      HStack(spacing: 8) {
        StateIcon(inColumn: true, row: leadingIcon, kick: kick)
          .frame(width: iconColumn)
          .accessibilityIdentifier("shell-state")
        ShellLabelView(name: shell.name, label: shell.label)
          .font(.caption)
          .layoutPriority(1)
        Spacer(minLength: 4)
        if let command = shell.command {
          ShellCommandStateView(
            command: command, shellStatus: shell.status, now: context.date, inRow: true)
            .layoutPriority(2)
        }
        Color.clear.frame(height: 1).trailingColumn(.status)  // empty, as an agent row's
      }
      .contentShape(Rectangle())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(ShellCommandPresentation.label(shell, now: context.date))
    }
  }
}

/// A conversation no session runs, as the Mac's ghost row (isos-3, item 184507): its name
/// grey and italic, and its sparkle outlined in its listed state (isos-2, agent states
/// design: the listing's `status`, else the fallback), with the lock when a MICA outside
/// this window holds it ("Active in another app"), or the pause disc and "Held" when
/// maha lists a stop on it (item 110258). A lost, copied or clashing package's name has the
/// notice's suffix (`notes.md (lost)`, item 084222).
struct HarnessInactiveRow: View {
  let conversation: HarnessConversation
  /// The name in place of `inactiveTitle`'s: an attached agent's child row's (034800).
  var title: String? = nil
  var recipientMark: MailRecipientMark? = nil
  /// The agent's own colour (091521), drawn as a swatch on its row.
  var colour: WindowColor.Name? = nil

  var body: some View {
    sidebarRow
      .accessibilityIdentifier("inactive:" + conversation.id)
  }

  /// The row it draws (a property, so a test can read what it shows).
  var sidebarRow: HarnessSidebarRow {
    let status = HarnessRowText.inactiveStatus(conversation)
    let title = self.title ?? HarnessRowText.inactiveTitle(conversation)
    return HarnessSidebarRow(
      title: title,
      recipientMark: recipientMark, lastActive: conversation.lastActive, status: status,
      label: [
        title, self.title == nil ? nil : HarnessRowText.attachedTo(conversation),
        HarnessRowText.inactiveDetail(conversation),
      ].compactMap { $0 }.joined(separator: ", "),
      starred: conversation.isStarred, staysAwake: conversation.stayAwake,
      note: HarnessRowText.inactiveNote(conversation),
      emergency: conversation.emergency, icon: .inactiveRow(conversation), quiet: true,
      minimal: true, colour: colour)
  }
}

/// Mail the harness can't post (`mail-waiting`): for a conversation active in another
/// app, or one with no session (stopped, or one wouldn't start). It stays until the
/// harness's `mail-cleared`.
struct HarnessMailRow: View {
  let key: HarnessMailKey
  let waiting: HarnessMailWaiting
  /// The harness's list, for the agent's display name.
  var conversations: [HarnessConversation] = []

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "envelope.badge.fill")
        .foregroundStyle(.orange)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(HarnessRowText.mailTitle(key, among: conversations)).lineLimit(1)
        Text(HarnessRowText.mailDetail(waiting))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("mail-waiting")
  }
}

/// A short notice at the foot of the list that a conversation was deleted (its session
/// ended with it, `conversation-deleted`), gone after a few seconds.
struct DeletionNotice: View {
  let text: String
  var systemImage = "trash"
  var identifier = "deletion-notice"

  var body: some View {
    Label(text, systemImage: systemImage)
      .font(.footnote)
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(.regularMaterial, in: Capsule())
      .padding(.bottom, 12)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .accessibilityIdentifier(identifier)
  }
}

/// Keep Awake, the settings group of both agent menus, as the Mac's (harmonise isos-7): a
/// checkmark item, ticked while the agent is kept awake (`/stay-awake-on`); choosing it
/// flips the setting (`/stay-awake-off` when ticked). The menus grey it where the agent's
/// MICA doesn't offer it (`can_stay_awake`).
struct KeepAwakeItem: View {
  /// The agent is kept awake (the summary's `stay_awake`).
  let staysAwake: Bool
  /// Sets it: true to keep the agent awake, false to let it sleep.
  let choose: (Bool) -> Void

  var body: some View {
    Toggle(
      AgentMenuItem.keepAwake.title, systemImage: AgentMenuItem.keepAwake.systemImage,
      isOn: Binding(
        get: { staysAwake },
        set: { keepAwake in Self.pick(keepAwake, current: staysAwake, choose: choose) }))
  }

  /// A choice of `keepAwake` with `current` set: `choose` is called only for a change, so a
  /// late tap on a stale menu sends nothing.
  nonisolated static func pick(
    _ keepAwake: Bool, current: Bool, choose: (Bool) -> Void
  ) {
    if keepAwake != current { choose(keepAwake) }
  }
}
