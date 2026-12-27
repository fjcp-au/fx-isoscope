import MacsSharedCore
import SwiftUI

/// The switcher, after Safari's tab overview: the Macs and their shared windows, a
/// section per Mac and a card per window with its name, status and waiting count. Tapping a window makes
/// it the current one, which the root shows; "+" adds a window. A Mac whose FXNanovisor
/// answers shows FXMacroscope's state under its name, with a menu to start, stop or
/// restart it (`NanovisorHeader`).
struct WindowSwitcher: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  /// The window on screen, if any, outlined.
  var current: HarnessRef?
  /// Called with the pick; the root opens it in place of what was on screen.
  var onPick: (HarnessRef) -> Void = { _ in }
  /// Called for "+": the root shows the pairing sheet once the switcher is gone.
  var onAdd: () -> Void = {}

  private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 22) {
          ForEach(state.harnessMacs) { mac in
            let nanovisor = state.nanovisor(for: mac)
            VStack(alignment: .leading, spacing: 10) {
              NanovisorHeader(mac: mac, nanovisor: nanovisor)
              LazyVGrid(columns: columns, spacing: 14) {
                ForEach(mac.windows) { harness in
                  Button {
                    onPick(HarnessRef(pairingID: harness.id))
                    dismiss()
                  } label: {
                    WindowCard(
                      harness: harness, isCurrent: current?.pairingID == harness.id,
                      note: WindowCard.note(harness: harness, nanovisor: nanovisor),
                      view: state.filter(window: harness.id),
                      showsIdle: state.showsIdle(window: harness.id),
                      selected: state.selectedSession(on: harness))
                  }
                  .buttonStyle(.plain)
                }
                // The Mac's Scratch window, when none of its shared windows is its own.
                if let scratch = state.scratchEntry(onMac: mac.id) {
                  Button {
                    onPick(HarnessRef(pairingID: scratch.id))
                    dismiss()
                  } label: {
                    WindowCard(
                      harness: scratch.reader, isCurrent: current?.pairingID == scratch.id,
                      note: scratch.backing != nil ? nil : scratch.macName + " isn't connected",
                      view: state.filter(window: scratch.id),
                      selected: state.selectedSession(on: scratch.reader), scratch: scratch)
                  }
                  .buttonStyle(.plain)
                  .accessibilityIdentifier("scratch-window-card")
                }
              }
            }
          }
          if state.harnesses.isEmpty {
            Text("No shared windows yet. Add one with +.")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          // The phone's own agents: always here, with no Mac behind them.
          VStack(alignment: .leading, spacing: 10) {
            Label("On This iPhone", systemImage: "iphone")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.secondary)
              .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 14) {
              Button {
                onPick(HarnessRef(pairingID: NanoAgents.windowID))
                dismiss()
              } label: {
                NanoWindowCard(
                  agents: state.nano, isCurrent: current?.pairingID == NanoAgents.windowID)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("nano-window-card")
            }
          }
        }
        .padding(16)
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle(WindowSwitcher.title(count: state.harnesses.count))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Add a Shared Window", systemImage: "plus") {
            dismiss()
            onAdd()
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
            .fontWeight(.semibold)
        }
      }
    }
  }

  static func title(count: Int) -> String {
    count == 1 ? "1 Shared Window" : "\(count) Shared Windows"
  }
}

/// What the root does for the window's screens: it owns the one navigation stack
/// and the switcher, so a window's stack can be swapped while the switcher covers it.
struct SharedWindowActions {
  /// Shows the window switcher, over whatever is on screen.
  var showSwitcher: @MainActor () -> Void = {}
  /// Pushes a session just started or resumed onto the current window's stack.
  var openSession: @MainActor (HarnessSessionRef) -> Void = { _ in }
  /// Pushes a level screen (083040: a resumed agent's own screen, where its reminders are)
  /// onto the current window's stack: the phone's, or the iPad's sidebar.
  var openLevel: @MainActor (HarnessLevelRef) -> Void = { _ in }
  /// New Scratch Agent from another window: makes the agent through the Mac's scratch window's
  /// own connection, or its Scratch entry's backing window (`AppState.scratchTarget(onMac:)`),
  /// switches to that window and opens it there.
  var newScratchInScratchWindow: @MainActor () -> Void = {}
  /// The iPad's split layout is up: a session opens beside the sidebar (`DetailLink`).
  var isSplit = false
  /// Shows a session: beside the sidebar on the iPad, pushed on the phone.
  var openDetail: @MainActor (DetailRoute) -> Void = { _ in }
  /// Clears the iPad's pane, if it still shows this route.
  var closeDetail: @MainActor (DetailRoute) -> Void = { _ in }
  /// Shows `new` in place of `old`: the iPad's pane, if it still shows `old`, or the
  /// phone's top screen (a restart's new session replacing the one restarted).
  var replaceDetail: @MainActor (_ old: DetailRoute, _ new: DetailRoute) -> Void = { _, _ in }
  /// What the detail pane shows, so its row is highlighted.
  var selected: DetailRoute?
}

extension EnvironmentValues {
  @Entry var sharedWindowActions = SharedWindowActions()
}

extension View {
  /// The switcher's button at the top right, the last item there, on every screen, the
  /// root included: a window's screen, a session's transcript or terminal, a viewer. It
  /// asks the root to show the switcher (`sharedWindowActions`).
  func windowSwitcherButton() -> some View {
    modifier(WindowSwitcherButton())
  }
}

private struct WindowSwitcherButton: ViewModifier {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions

  func body(content: Content) -> some View {
    content
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            actions.showSwitcher()
          } label: {
            SwitcherIcon(count: state.harnesses.count, attention: state.attentionCount)
          }
          .accessibilityLabel("Shared Windows")
        }
      }
  }
}

/// A Mac's heading in the switcher: its name, and, when its FXNanovisor answers,
/// FXMacroscope's state and a menu of what makes sense in it, each after a question.
/// Polled every 30 s while shown and the app is in front, every 5 s while an action
/// is under way (item 231937: each poll wakes the radio). No FXNanovisor is normal (it runs only
/// while the user has it open on that Mac), so then a quiet line says why none was found.
struct NanovisorHeader: View {
  let mac: HarnessMacGroup
  let nanovisor: MacNanovisor

  @Environment(\.scenePhase) private var scenePhase
  @State private var asking: NanovisorCommand?
  @State private var failure: String?

  static let pollEvery: Duration = .seconds(5)
  static let idlePollEvery: Duration = .seconds(30)

  /// The wait before the next poll: quick while a command is going, slow otherwise.
  static func pollInterval(busy: Bool) -> Duration { busy ? pollEvery : idlePollEvery }

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 2) {
        Label(mac.name, systemImage: "laptopcomputer")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
          .accessibilityAddTraits(.isHeader)
        if let words = words {
          Text(words.text)
            .font(.caption)
            .foregroundStyle(words.color)
            .accessibilityIdentifier("nanovisor-status")
        } else if let absent = nanovisor.absentWords {
          // Quietly why none was found; a long press says where it looked and what each
          // host answered.
          Text(absent)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .accessibilityIdentifier("nanovisor-absent")
            .contextMenu {
              ForEach(Array(nanovisor.misses.enumerated()), id: \.offset) { _, miss in
                Text("\(miss.host): \(miss.failure.message)")
              }
            }
        }
      }
      Spacer()
      let commands = nanovisor.status?.commands ?? []
      // Greyed out while FXNanovisor isn't found, offers nothing, or is busy with a
      // command, not gone (1.33.0, "grey out, don't hide"); the line beside it says why.
      Menu {
        Section(nanovisor.status?.nanovisorWords ?? "FXNanovisor") {
          ForEach(commands) { command in
            Button(
              command.title, systemImage: command.systemImage,
              role: command.isDestructive ? .destructive : nil
            ) { asking = command }
          }
        }
      } label: {
        Label("FXMacroscope on \(mac.name)", systemImage: "ellipsis.circle")
          .labelStyle(.iconOnly)
          .font(.title3)
      }
      .disabled(nanovisor.reach != .found || commands.isEmpty || nanovisor.sent != nil)
      .accessibilityIdentifier("nanovisor-menu")
    }
    .task(id: scenePhase) {
      while !Task.isCancelled, scenePhase == .active {
        await nanovisor.refresh()
        let busy = nanovisor.isActing
        try? await Task.sleep(for: Self.pollInterval(busy: busy))
      }
    }
    .confirmationDialog(
      asking?.question(mac: mac.name) ?? "",
      isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
      titleVisibility: .visible, presenting: asking
    ) { command in
      Button(command.title, role: command.isDestructive ? .destructive : nil) {
        Task { failure = await nanovisor.perform(command) }
      }
    } message: { command in
      Text(command.warning)
    }
    .alert(
      "Couldn't do that",
      isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
  }

  /// FXMacroscope's state in words, or the command just sent; nothing with no FXNanovisor.
  private var words: (text: String, color: Color)? {
    if let sent = nanovisor.sent, nanovisor.status?.isActing != true {
      return (Self.sentWords(sent), .blue)
    }
    guard nanovisor.reach == .found, let status = nanovisor.status else { return nil }
    let color: Color =
      switch status.tone {
      case .running: .green
      case .stopped: .secondary
      case .acting: .blue
      }
    return (status.words, color)
  }

  static func sentWords(_ command: NanovisorCommand) -> String {
    switch command {
    case .start: "Starting FXMacroscope…"
    case .stop: "Stopping FXMacroscope…"
    case .restart: "Restarting FXMacroscope…"
    }
  }
}

/// One card in the window switcher: the window's status in large, its name, its sessions
/// or why it's not connected, and the orange waiting count in the corner.
struct WindowCard: View {
  let harness: HarnessConnection
  let isCurrent: Bool
  /// Said instead of why it's not connected: FXMacroscope restarting, say.
  var note: String? = nil
  /// The window's filter: the miniature follows its list.
  var view = AgentFilter.standard
  /// Whether Active also lists idle agents (154511).
  var showsIdle = false
  /// The agent its list treats as selected (`AppState.selectedSession`), for Selected's
  /// miniature.
  var selected: String?
  /// A Mac's Scratch entry (`harness` is the window it reads through): its name, its scratch
  /// agents' count and what waits in them, and a miniature of the scratch rows alone.
  var scratch: ScratchEntry?

  /// Lines the miniature shows before "+ N more".
  private static let maxRows = 8

  /// While the Mac's FXMacroscope is being started, stopped or restarted, an offline
  /// window says so rather than showing the dropped connection as an error.
  static func note(harness: HarnessConnection, nanovisor: MacNanovisor?) -> String? {
    guard !harness.status.isOnline, let nanovisor, nanovisor.isActing else { return nil }
    if let status = nanovisor.status, status.isActing { return status.words }
    return nanovisor.sent.map(NanovisorHeader.sentWords)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // The window colour's strip across the miniature's top, as the band heads its
      // screen (arch backlog 20261127085620); none for Scratch, or with no colour.
      VStack(spacing: 0) {
        WindowColorStrip(color: scratch == nil ? harness.windowColor : nil)
        miniature
      }
        .frame(height: 150, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
          RoundedRectangle(cornerRadius: 14)
            .strokeBorder(
              isCurrent ? Color.accentColor : Color(uiColor: .separator),
              lineWidth: isCurrent ? 3 : 0.5)
        }
        .overlay(alignment: .topTrailing) {
          WaitingCount(count: scratch?.attentionCount ?? harness.attentionCount).padding(8)
        }
      HStack(spacing: 4) {
        HarnessWindowIcon(harness: harness)
          .font(.caption)
        // The window colour's swatch before its name, as on the Mac (none for Scratch).
        if scratch == nil {
          WindowColorSwatch(color: harness.windowColor, size: 8)
        }
        Text(scratch == nil ? harness.name : ScratchEntry.title)
          .font(.footnote.weight(.medium))
          .lineLimit(1)
      }
      Text(note ?? scratch?.summaryLine ?? harness.windowSummary)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .opacity(scratch.map { $0.backing != nil } ?? harness.status.isOnline ? 1 : 0.6)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityText)
    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
  }

  /// A small drawing of the window's list, as its view lists it: each folder's and
  /// microspace's name, indented by its depth in the tree, and a dot and title per session,
  /// indented, as many as fit (`WindowMiniature`).
  private var miniature: some View {
    let entries = WindowMiniature.rows(
      HarnessScreen.listing(
        of: harness, view: view, scratchOnly: scratch != nil, stored: scratch?.stored, selected: selected,
        showsIdle: showsIdle),
      summaries: harness.summaries,
      macrospace: harness.name, maxRows: Self.maxRows)
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(entries.shown) { entry in
        miniEntry(entry)
          .padding(.leading, CGFloat(min(entry.depth, 4)) * 6)
      }
      if entries.hidden > 0 {
        Text("+ \(entries.hidden) more")
          .font(.system(size: 9))
          .foregroundStyle(.secondary)
      }
    }
    .padding(10)
  }

  /// One line of the miniature, before its depth's indent.
  @ViewBuilder private func miniEntry(_ entry: WindowMiniature.Row) -> some View {
    switch entry.kind {
    case .folder(let name):
      Label(name, systemImage: "folder")
        .labelStyle(.titleAndIcon)
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
    case .heading(let name):
      Text(name)
        .font(.system(size: 10, weight: .bold))
        .lineLimit(1)
        .truncationMode(.middle)
    case .session(let title, let status):
      miniRow(title) { Circle().fill(status.color).frame(width: 6, height: 6) }
        .padding(.leading, 8)
    case .viewer(let name):
      miniRow(name) { Image(systemName: "doc").font(.system(size: 7)).foregroundStyle(.secondary) }
        .padding(.leading, 8)
    case .file(let name):
      miniRow(name, dimmed: true) {
        Image(systemName: "square.and.pencil").font(.system(size: 7)).foregroundStyle(.secondary)
      }
      .padding(.leading, 8)
    case .inactive(let title):
      miniRow(title, dimmed: true) {
        Circle().strokeBorder(.secondary, lineWidth: 0.5).frame(width: 6, height: 6)
      }
      .padding(.leading, 8)
    }
  }

  private func miniRow(
    _ title: String, dimmed: Bool = false, @ViewBuilder mark: () -> some View
  ) -> some View {
    HStack(spacing: 5) {
      mark().frame(width: 6)
      Text(title)
        .font(.system(size: 10))
        .foregroundStyle(dimmed ? .secondary : .primary)
        .lineLimit(1)
    }
  }

  private var accessibilityText: String {
    var parts = [
      scratch == nil ? harness.name : ScratchEntry.title,
      note ?? scratch?.summaryLine ?? harness.windowSummary,
    ]
    if scratch == nil, let state = HarnessWindowIcon.state(of: harness) { parts.append(state.name) }
    if scratch == nil, let color = harness.windowColor {
      parts.append(WindowColorLook.accessibilityName(color))
    }
    let waiting = scratch?.attentionCount ?? harness.attentionCount
    if waiting > 0 { parts.append("\(waiting) waiting") }
    return parts.joined(separator: ", ")
  }
}
