import MacroHarness
import MacsSharedSwiftUI
import SwiftUI

/// The app's frame: the current shared window's screen (`CurrentWindowView`), its
/// sessions pushed on top, the switcher's button (the Macs and their windows) at the top
/// right of every screen, and the gear (settings) at the top left of the main screen (the
/// sidebar's, on the iPad). Each window keeps its own stack (`WindowStacks`). On an iPad
/// at regular width (`SplitLayout`), the same root is a sidebar, and the sessions it opens
/// show beside it; everything else is as on the phone.
struct RootView: View {
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.horizontalSizeClass) private var sizeClass

  /// The phone's stack: the harness sessions' refs.
  @State private var path = NavigationPath()
  /// The iPad's: the sidebar's stack, and the session beside it.
  @State private var sidebarPath = NavigationPath()
  @State private var detail: DetailRoute?
  /// The level screens on the stack (the phone's, or the iPad's sidebar's), whose levels close
  /// as Back pops them (145158).
  @State private var levelScreens = LevelStack()
  @State private var columns = NavigationSplitViewVisibility.all
  @State private var showingSwitcher = false
  @State private var showingSettings = false
  @State private var showingPairing = false
  /// Pairing waits for the switcher to go (one cover or sheet at a time).
  @State private var pairNext = false
  /// Each shared window's place as the user left it, swapped in when it becomes current.
  @State private var stacks = WindowStacks<WindowPlace>()
  /// What to show once a window picked in the switcher is current, when its card has
  /// attention: its list, with the first session asking for the user on top (or, with only
  /// mail waiting, nothing on top). Nil: where the user left it.
  @State private var openOnPick: PickOpen?
  /// A New Scratch in progress (from a quick action, or from another window): a second one
  /// asked meanwhile is ignored, so a double tap makes one agent.
  @State private var makingScratch = false
  /// Why a New Scratch couldn't be made, shown in an alert.
  @State private var scratchFailure: String?
  /// A notification's tap waiting for its window's link (arch → isos 20261121083341): the
  /// banner says why at once ("Can't reach the Mac: is Tailscale on?"), and the agent
  /// opens when the link comes back. Nil when no tap waits, or its window is online.
  @State private var tapWait: UUID?
  /// The tap being opened: a new tap, or Cancel on the banner, stops it.
  @State private var tapTask: Task<Void, Never>?
  /// The levels of a stack built from outside the list, opening one by one (`showDeep`): a new
  /// one, or another window current, stops it.
  @State private var deepTask: Task<Void, Never>?

  private var isSplit: Bool { SplitLayout.applies(sizeClass: sizeClass) }

  /// The Red Alert banner above every pane (item 093440), scopekit's one shared view: shown
  /// while the current window's hub says a Red Alert is on.
  @ViewBuilder private var redAlertBanner: some View {
    if let window = state.currentWindow, let banner = window.redAlertBanner {
      RedAlertBannerView(
        banner: banner,
        letAllGo: { window.pressRedAlert(.letAllGo) },
        end: { window.pressRedAlert(.off) })
    }
  }

  var body: some View {
    layout
      .safeAreaInset(edge: .top, spacing: 0) { redAlertBanner }
      .environment(\.sharedWindowActions, actions)
      // Another window current (a pick, one added, the current one forgotten): its place
      // comes back as it was left, swapped in while the switcher still covers the screen,
      // so nothing pops after it goes (arch backlog 20261108103830).
      .onChange(of: state.currentWindowID) { old, new in
        deepTask?.cancel()
        deepTask = nil
        let wasDeep = !path.isEmpty
        place = stacks.switching(from: old, leaving: place, to: new, empty: WindowPlace())
        let windows = Set(state.harnesses.map(\.id)).union(state.scratchEntries.map(\.id))
          .union([NanoAgents.windowID])
        stacks.keep(only: windows)
        state.filePanes.keep(only: windows)
        if let pick = openOnPick {
          openOnPick = nil
          showOnList(pick.route, wasDeep: wasDeep)
        }
      }
      // The iPad going from full screen to Split View or back: the place carries over.
      .onChange(of: isSplit) { _, split in
        if split {
          sidebarPath = path
          path = NavigationPath()
        } else {
          var stack = sidebarPath
          detail?.append(to: &stack)
          path = stack
          sidebarPath = NavigationPath()
          detail = nil
        }
      }
      // Back pops level screens: their levels close (`nav-close`, 145158). Driven by the
      // stack's count, not by the screens going from view, which a push does too.
      .onChange(of: path) { _, _ in stackChanged() }
      .onChange(of: sidebarPath) { _, _ in stackChanged() }
      .modifier(rootBehaviour)
      .alert(
        "Couldn't make a scratch agent",
        isPresented: Binding(get: { scratchFailure != nil }, set: { _ in scratchFailure = nil })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(scratchFailure ?? "")
      }
      // A notification tapped: its session, on its window.
      .onChange(of: PushCenter.shared.pendingTap, initial: true) { _, tap in
        guard let tap else { return }
        PushCenter.shared.pendingTap = nil
        tapTask?.cancel()
        tapTask = Task { await openTapped(tap) }
      }
      .overlay(alignment: .top) { tapWaitBanner }
      // A nanoagent's finished answer tapped (a local notification): its conversation.
      .onChange(of: PushCenter.shared.pendingNano, initial: true) { _, id in
        guard let id else { return }
        PushCenter.shared.pendingNano = nil
        Task { await openNano(conversation: id) }
      }
      // A Home Screen quick action chosen: a new scratch, or a conversation opened.
      .onChange(of: QuickActionCenter.shared.pending, initial: true) { _, action in
        guard let action else { return }
        QuickActionCenter.shared.pending = nil
        Task { await openQuick(action) }
      }
      // A tap on the Live Activity: the conversation spoken to last; on its mic, dictating.
      .onChange(of: SpeakActivityController.shared.pendingTap, initial: true) { _, tapped in
        guard tapped else { return }
        let live = SpeakActivityController.shared
        live.pendingTap = false
        let dictating = live.tapDictates
        live.tapDictates = false
        Task { await openSpoken(dictating: dictating) }
      }
  }

  /// The phone's one stack, or the iPad's sidebar with the session beside it.
  @ViewBuilder private var layout: some View {
    if isSplit {
      NavigationSplitView(columnVisibility: $columns) {
        NavigationStack(path: $sidebarPath) {
          root
        }
      } detail: {
        NavigationStack {
          if let detail {
            // Its window's colour as its bar, as on the phone (arch backlog 20261127085620).
            detail.screen.windowColorBar(window: detail.window)
          } else {
            DetailPlaceholder()
          }
        }
        // A fresh pane for each session picked.
        .id(detail)
      }
      .navigationSplitViewStyle(.balanced)
    } else {
      NavigationStack(path: $path) {
        root
      }
    }
  }

  /// The root screen with every screen it pushes, and Settings at its top left.
  private var root: some View {
    CurrentWindowView(addWindow: { showingPairing = true }, openSettings: { showingSettings = true })
      .windowSwitcherButton()
      .navigationDestination(for: HarnessLevelRef.self) { level in
        HarnessScreen(ref: HarnessRef(pairingID: level.pairingID), level: level)
          .windowSwitcherButton().windowColorBar(window: level.pairingID, largeTitle: true)
          .onAppear { close(levelScreens.appeared(level, at: levelDepth)) }
      }
      .navigationDestination(for: ScratchNotesRef.self) { notes in
        HarnessScreen(ref: HarnessRef(pairingID: notes.pairingID), notes: true)
          .windowSwitcherButton().windowColorBar(window: notes.pairingID, largeTitle: true)
      }
      .navigationDestination(for: HarnessSessionRef.self) { ref in
        HarnessAgentScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessShellTarget.self) { target in
        HarnessShellScreen(target: target).windowSwitcherButton()
          .windowColorBar(window: target.ref.pairingID)
      }
      .navigationDestination(for: HarnessViewerRef.self) { ref in
        HarnessViewerScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessEditorRef.self) { ref in
        HarnessEditorScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessMacromailRef.self) { ref in
        MacromailScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessPacerRef.self) { ref in
        PacerScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessProvidersRef.self) { ref in
        ProvidersScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessAuditRef.self) { ref in
        AuditScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessResumeRef.self) { ref in
        ResumingScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: HarnessReminderRef.self) { ref in
        ReminderScreen(ref: ref).windowSwitcherButton().windowColorBar(window: ref.pairingID)
      }
      .navigationDestination(for: NanoRef.self) { ref in
        NanoConversationScreen(id: ref.id).windowSwitcherButton()
      }
      .toolbar {
        // Settings at the top left of the main screen, the sidebar's on the iPad
        // (11 Nov).
        ToolbarItem(placement: .topBarLeading) {
          Button("Settings", systemImage: "gearshape") { showingSettings = true }
        }
      }
  }

  /// Where the user is, as one value, to keep per window.
  private var place: WindowPlace {
    get { WindowPlace(path: path, sidebar: sidebarPath, detail: detail, levels: levelScreens) }
    nonmutating set {
      path = newValue.path
      sidebarPath = newValue.sidebar
      detail = newValue.detail
      levelScreens = newValue.levels
    }
  }

  /// How deep the stack that holds the level screens is: the phone's, or the iPad's sidebar's.
  private var levelDepth: Int { isSplit ? sidebarPath.count : path.count }

  /// The stack changed: the level screens deeper than it now were popped, and close.
  private func stackChanged() {
    close(levelScreens.popped(to: levelDepth))
  }

  /// Closes the levels of screens gone from the stack (`nav-close`), deepest first. Every key is
  /// found before any closes: closing a level forgets the folders under it, which a deep
  /// link's levels are found by.
  private func close(_ gone: [HarnessLevelRef]) {
    let keyed = gone.compactMap { level -> (HarnessConnection, String)? in
      guard let harness = state.harness(level.pairingID), let key = harness.levelKey(for: level)
      else { return nil }
      return (harness, key)
    }
    for (harness, key) in keyed { harness.closeLevel(key) }
  }

  private var actions: SharedWindowActions {
    SharedWindowActions(
      showSwitcher: { showingSwitcher = true },
      openSession: { show(.agent($0)) },
      openLevel: { level in
        if isSplit { sidebarPath.append(level) } else { path.append(level) }
      },
      newScratchInScratchWindow: { Task { await openQuick(.newScratch) } },
      isSplit: isSplit,
      openDetail: { show($0) },
      closeDetail: { route in if detail == route { detail = nil } },
      replaceDetail: { old, new in
        if isSplit {
          if detail == old { detail = new }
        } else if !path.isEmpty {
          path.removeLast()
          new.append(to: &path)
        }
      },
      selected: isSplit ? detail : nil)
  }

  /// Opens a session: beside the sidebar on the iPad, pushed on the phone.
  private func show(_ route: DetailRoute) {
    if isSplit {
      detail = route
    } else {
      route.append(to: &path)
    }
  }

  /// The root's tasks and presentations, the same in either layout.
  private var rootBehaviour: RootBehaviour {
    RootBehaviour(
      showingSwitcher: $showingSwitcher, showingSettings: $showingSettings,
      showingPairing: $showingPairing, showDemoScreen: showDemoScreen, open: open,
      afterSwitcher: afterSwitcher, pairNext: { pairNext = true })
  }
}

/// What the root does whatever its layout: the harness streams while active, the nudge,
/// the switcher, settings and pairing.
private struct RootBehaviour: ViewModifier {
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @Binding var showingSwitcher: Bool
  @Binding var showingSettings: Bool
  @Binding var showingPairing: Bool
  let showDemoScreen: () async -> Void
  let open: (HarnessRef) -> Void
  let afterSwitcher: () -> Void
  let pairNext: () -> Void

  /// Waits (up to 15 s) for every harness that's connecting to list its sessions, then
  /// takes away the notifications whose ask has ended (`PushTidy`).
  private func tidyNotifications() async {
    let deadline = ContinuousClock.now + .seconds(15)
    while ContinuousClock.now < deadline,
      state.harnesses.contains(where: { $0.status == .connecting || ($0.status.isOnline && !$0.listedSinceOpen) })
    {
      try? await Task.sleep(for: .milliseconds(500))
      if Task.isCancelled { return }
    }
    await PushCenter.shared.tidy(asking: state.stillAsking, waiting: state.settledAttentionCount)
  }

  func body(content: Content) -> some View {
    content
      .task { await showDemoScreen() }
      // Harness streams are open while the app is active; in the background each harness
      // keeps the phone's sessions for its grace period.
      .onChange(of: scenePhase, initial: true) { _, phase in
        if phase == .active { state.connectHarnesses() } else { state.suspendHarnesses() }
        // `settings.toml`: made, read again (edited in Files meanwhile?), completed, applied.
        if phase == .active { state.preparePhoneSettings() }
        // The long-press menu's recent conversations, as the windows last listed them.
        if phase != .active { QuickActions.update(state) }
        // FXDictate's signals posted while the app was suspended are lost: read its state.
        if phase == .active && !state.isDemo { FXDictateClient.shared.refresh() }
        // Back in front: a nanoagent's answer still waiting out its grace ("Only in the
        // Background") never notifies, so a trip to Working Copy doesn't.
        if phase == .active && !state.isDemo { Task { await NanoNotifier.withdrawPending() } }
        // The Live Activity: started, replaced or updated in front; brought up to date with
        // the lists as the app leaves (`SpeakActivityController`).
        if phase == .active {
          Task { await SpeakActivityController.shared.cameToFront(state) }
        } else {
          Task { await SpeakActivityController.shared.refresh() }
        }
      }
      // The car came or went: the activity says "In the car", or stops saying it.
      .onChange(of: CarPlayConnection.shared.connected) { _, _ in
        Task { await SpeakActivityController.shared.refresh() }
      }
      // Phone notifications: every harness is told this phone's token, and whether to push.
      .onChange(of: PushCenter.shared.token, initial: true) { _, token in
        state.pushChanged(token: token, allowed: PushCenter.shared.allowed)
      }
      // Where a "couldn't answer" note is reported (a demo reset makes a new state).
      .task(id: ObjectIdentifier(state)) { PushCenter.shared.state = state }
      .onChange(of: PushCenter.shared.allowed, initial: true) { _, allowed in
        state.pushChanged(token: PushCenter.shared.token, allowed: allowed)
      }
      // As the app opens: what the system allows now, a fresh token, and the delivered
      // notifications tidied once the harnesses have listed their sessions.
      .task(id: scenePhase) {
        guard scenePhase == .active, !state.isDemo else { return }
        await PushCenter.shared.refresh()
        await tidyNotifications()
      }
      // The icon's badge follows what waits while the app is open (a push sets it while
      // the app is away, and a lost "ended" one would leave it stuck): only once every
      // harness has said, as `tidy` does as the app opens.
      .onChange(of: state.settledAttentionCount) { _, waiting in
        guard scenePhase == .active, !state.isDemo, let waiting else { return }
        Task { await PushCenter.shared.setBadge(waiting) }
      }
      // A nudge when something new starts waiting while the app is open.
      .sensoryFeedback(.warning, trigger: state.attentionCount) { old, new in new > old }
      .fullScreenCover(isPresented: $showingSwitcher, onDismiss: afterSwitcher) {
        WindowSwitcher(
          current: state.currentWindowID.map { HarnessRef(pairingID: $0) },
          onPick: { open($0) },
          onAdd: pairNext)
      }
      .sheet(isPresented: $showingSettings) { SettingsView() }
      .sheet(isPresented: $showingPairing) { PairingSheet() }
  }
}

extension RootView {
  /// A window picked in the switcher becomes the current one (12 Nov; arch → isos
  /// 20261112032934), shown by what its card's dot counts (`pickOpen`): a session asking
  /// for the user opens on top of the window's list, so Back goes to the list; otherwise where
  /// The user left it (the `currentWindow` change swaps its stack in, and a file agent's screen
  /// its pane: `AppState.filePanes`), mail waiting or not (arch backlog 20261121225620). The
  /// current one picked again goes to its root, its list (22 Nov; arch backlog
  /// 20261121202830): `PickOpen.onPick`.
  private func open(_ window: HarnessRef) {
    let pick = state.harness(window.pairingID).flatMap { pickOpen($0) }
    switch PickOpen.onPick(window.pairingID, current: state.currentWindowID, pick: pick) {
    case .list(let route):
      showOnList(route)
    case .switchTo(let open):
      openOnPick = open
      state.chosenWindow = window.pairingID
    }
  }

  /// What a pick of `harness`'s card opens, by its attention: nil for none.
  private func pickOpen(_ harness: HarnessConnection) -> PickOpen? {
    guard harness.status.isOnline else { return nil }
    // The oldest open ask, from the harness's own sessions: the card's dot counts those,
    // whatever the tab, folding or order of the list.
    if let asking = harness.asking.first {
      return .session(.agent(HarnessSessionRef(pairingID: harness.id, session: asking.session)))
    }
    // Mail waiting no longer opens the list (arch backlog 20261121225620): where he was.
    return nil
  }

  /// The window's list with `route` (if any) on top: on the phone the stack is the list and
  /// the session; on the iPad the sidebar is the list and the session is beside it.
  ///
  /// With a screen already pushed on the phone, the stack first goes back to the list and
  /// the session is pushed a moment later: set in one go, a stack of one session replaced by
  /// a stack of another kept the screen it showed, and a pick from inside a conversation
  /// changed nothing (15 Nov; arch → isos 20261115055544).
  private func showOnList(_ route: DetailRoute?, wasDeep: Bool? = nil) {
    let wasDeep = wasDeep ?? !path.isEmpty
    path = NavigationPath()
    sidebarPath = NavigationPath()
    detail = nil
    guard let route else { return }
    if wasDeep && !isSplit {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(150))
        showDeep(route)
      }
    } else {
      showDeep(route)
    }
  }

  /// Opens an item from outside the list (a notification, a quick action, the Live Activity):
  /// on the phone the stack is built from the item's place, each level above it first, so
  /// Back climbs the tree a level at a time (145158). An item whose place isn't known yet gets
  /// the microspace's level alone; the iPad has no stack to build.
  private func showDeep(_ route: DetailRoute) {
    deepTask?.cancel()
    deepTask = nil
    guard !isSplit, let session = Self.session(of: route),
      let harness = state.harness(session.pairingID),
      let info = harness.sessions.first(where: { $0.session == session.session }),
      Self.buildsStack(
        location: info.location, window: harness.id,
        scratchWindow: state.scratchWindow(for: harness)?.id,
        scratchLocations: Set(
          state.harnesses.filter { $0.macID == harness.macID }
            .flatMap { ($0.folders.items ?? []).filter(\.scratch).map(\.location) }))
    else {
      show(route)
      return
    }
    let levels = HarnessLevelRef.chain(
      pairingID: session.pairingID, location: info.location,
      microspaceTitle: HarnessLocation.heading(
        info.location, folder: nil, macrospace: harness.name
      ).name,
      place: HarnessScreen.place(session.session, outline: harness.outline))
    let above = path.count
    for (index, level) in levels.enumerated() {
      path.append(level)
      close(levelScreens.stacked(level, at: above + index + 1))
    }
    show(route)
    // Each level opens as the one above it has loaded (a folder's key comes with its parent's
    // level), without waiting for its screen to appear.
    let showsHidden = state.showsHidden(window: session.pairingID)
    // Stops once a level has left the stack (popped by Back), or when a new deep link or a
    // window switch cancels it.
    deepTask = Task { @MainActor in
      for level in levels {
        for _ in 0..<50 {
          if Task.isCancelled { return }
          guard levelScreens.holds(level) else { return }
          if let key = harness.levelKey(for: level) {
            harness.openLevel(key, showsHidden: showsHidden)
            break
          }
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
    }
  }

  /// Whether an item opened from outside the list gets the levels above it: not a scratch
  /// agent's, whose list is the Scratch window's own, not a level of a microspace. Its location
  /// is one of the scratch rows any window of its Mac serves (`scratchLocations`), or its
  /// window is the Mac's scratch window itself.
  nonisolated static func buildsStack(
    location: String, window: UUID, scratchWindow: UUID?, scratchLocations: Set<String>
  ) -> Bool {
    !scratchLocations.contains(location) && scratchWindow != window
  }

  /// The agent session a route is about, for building the stack above it.
  nonisolated static func session(of route: DetailRoute) -> HarnessSessionRef? {
    switch route {
    case .agent(let ref): ref
    case .shell(let target): target.ref
    default: nil
    }
  }

  /// A notification tapped: its harness's window becomes the current one, connected; once
  /// it has listed its sessions, the window's root, with the agent on top if a session
  /// still runs its conversation (`AppState.tapRoute`); none leaves the root, where its
  /// conversation's row is. While the window's link is down, the banner says why at once
  /// and the tap waits for it (`routeForTap`).
  private func openTapped(_ tap: PushPayload) async {
    guard let harness = state.harness(for: tap) else {
      ConnectionLog.record("tap for \(tap.session): no paired window matches")
      return
    }
    showingSwitcher = false
    showingSettings = false
    if state.currentWindow?.id != harness.id {
      state.chosenWindow = harness.id
      // The window's stack swaps in first (`onChange(of: currentWindow)`).
      try? await Task.sleep(for: .milliseconds(100))
    }
    harness.connect()
    ConnectionLog.record(
      "\(harness.name) tap for \(tap.session), conversation \(tap.conversation ?? "none"), "
        + (harness.status.isOnline ? "online" : "not online: \(harness.status.explanation)"))
    tapWait = harness.id
    let route = await routeForTap(tap, on: harness)
    if tapWait == harness.id { tapWait = nil }
    guard !Task.isCancelled else {
      ConnectionLog.record("\(harness.name) tap for \(tap.session) given up")
      return
    }
    switch route {
    case .agent(let ref)?: ConnectionLog.record("\(harness.name) tap opens \(ref.session)")
    case nil: ConnectionLog.record("\(harness.name) tap: no session runs it, the list")
    default: ConnectionLog.record("\(harness.name) tap opens its screen")
    }
    // A scratch agent's tap, with no scratch window shared: the Mac's Scratch card, where
    // its row is, rather than the window that backs it (whose list hides it). On a cold tap
    // the folders (which say what is scratch) may come after the sessions: a moment for them.
    let foldersBy = ContinuousClock.now + .seconds(2)
    while harness.folders.items == nil, ContinuousClock.now < foldersBy, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(100))
    }
    let window = state.tapWindow(tap, on: harness)
    if window != harness.id, state.currentWindowID != window {
      ConnectionLog.record("\(harness.name) tap: a scratch agent, on the Scratch card")
      state.chosenWindow = window
      try? await Task.sleep(for: .milliseconds(100))
    }
    showOnList(route)
  }

  /// The banner of a tap waiting for its window's link: why (`offlineWords`), with Retry
  /// and Cancel; gone once the link is up. Not in the first moment of a fresh connect,
  /// before the first reach check (about a second), which a link that works beats.
  @ViewBuilder private var tapWaitBanner: some View {
    if let id = tapWait, let harness = state.harnesses.first(where: { $0.id == id }),
      harness.status != .connecting || harness.reach != .unknown,
      let words = harness.offlineWords
    {
      HStack(spacing: 10) {
        Image(systemName: "wifi.slash")
        VStack(alignment: .leading, spacing: 2) {
          Text(words).font(.subheadline)
          Text("The notification's agent opens when \(harness.name) is back.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if !harness.status.isRefused {
          Button("Retry") { harness.retryNow() }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        Button("Cancel") {
          tapTask?.cancel()
          tapWait = nil
        }
        .controlSize(.small)
      }
      .padding(12)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      .padding(.horizontal)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("tap.waiting")
    }
  }

  /// A nanoagent's notification tapped: "On this iPhone" becomes the current window, with
  /// the conversation on top of its list (the list alone when it is gone).
  private func openNano(conversation id: String) async {
    showingSwitcher = false
    showingSettings = false
    if !state.showsNano {
      state.chosenWindow = NanoAgents.windowID
      // The window's stack swaps in first (`onChange(of: currentWindowID)`).
      try? await Task.sleep(for: .milliseconds(100))
    }
    showOnList(state.nano.session(id: id) == nil ? nil : .nano(NanoRef(id: id)))
  }

  /// A quick action: its window (the Scratch window of the current window's Mac for a new
  /// scratch, else the conversation's) becomes the current one, connected; once online, a new
  /// scratch is made, or the conversation is shown (its session if running, else resumed).
  /// The Scratch window is the Mac's own scratch window when shared, else its Scratch entry,
  /// through its backing window (the first connected); with none connected nothing is made,
  /// never falling back to the window on screen. What can't be done leaves the window's list; a
  /// new scratch that can't be made says why in an alert. A second new scratch asked while one
  /// is in progress is ignored.
  /// `spoken`: from a tap on the Live Activity; with the window still offline after
  /// `openSpoken`'s wait, the session the list knew opens anyway. `dictating`: from its mic;
  /// the session's composer starts an FXDictate recording once it shows.
  private func openQuick(_ action: QuickAction, spoken: Bool = false, dictating: Bool = false) async {
    let deadline = ContinuousClock.now + .seconds(30)
    var windowID: UUID?
    var harness: HarnessConnection?
    switch action {
    case .newScratch, .newScratchNote:
      guard !makingScratch else { return }
      makingScratch = true
      // The Mac's scratch rows are live only: a cold launch has none until one of its windows
      // has connected, so wait for a target with a window (inside the same 30 s) before using
      // the Scratch window. If none ever connects there is no backing, and nothing is made.
      if let mac = state.scratchQuickMac {
        let windows = state.harnesses.filter { $0.macID == mac }
        for window in windows { window.connect() }
        // Resolved again each round: a Mac with one window warm has its entry at once, but a
        // backing window only once one is connected.
        while state.scratchTarget(onMac: mac)?.harness == nil, !Task.isCancelled,
          ContinuousClock.now < deadline
        {
          try? await Task.sleep(for: .milliseconds(100))
        }
        let target = state.scratchTarget(onMac: mac)
        windowID = target?.windowID
        harness = target?.harness
      }
    case .conversation(let pairing, _):
      harness = state.harness(pairing)
      windowID = harness?.id
    }
    defer { if action.makesScratch { makingScratch = false } }
    guard let windowID, !Task.isCancelled else { return }
    showingSwitcher = false
    showingSettings = false
    if state.currentWindowID != windowID {
      state.chosenWindow = windowID
      try? await Task.sleep(for: .milliseconds(100))
    }
    guard let harness else {
      // A new scratch with no window of its Mac connected: the Scratch window says so.
      let what = action == .newScratchNote ? "note" : "agent"
      scratchFailure = "No window of this Mac is connected, so a new scratch \(what) can't be made."
      return showOnList(nil)
    }
    harness.connect()
    if spoken, !harness.status.isOnline, case .conversation(_, let stamp) = action,
      let known = Self.knownSession(stamp, on: harness)
    {
      // Offline: the words wait in the draft until it's back (S5).
      let ref = HarnessSessionRef(pairingID: harness.id, session: known)
      if dictating { state.dictateComposerOn = ref }
      return showOnList(.agent(ref))
    }
    guard
      let session = await sessionForQuick(
        action, on: harness, until: deadline, isScratchWindow: true)
    else {
      return showOnList(nil)
    }
    if action == .newScratchNote {
      // As the Scratch window's New Note button: the editor opens.
      return showOnList(.editor(HarnessEditorRef(pairingID: harness.id, session: session)))
    }
    let ref = HarnessSessionRef(pairingID: harness.id, session: session)
    if case .newScratch = action { state.focusComposerOn = ref }
    if dictating { state.dictateComposerOn = ref }
    showOnList(.agent(ref))
  }

  /// The agent session the window's list (kept from before) says runs `stamp`, if any.
  private static func knownSession(_ stamp: String, on harness: HarnessConnection) -> HarnessSessionID? {
    if let running = harness.agentSessions.first(where: { harness.summary($0.session)?.conversation == stamp }) {
      return running.session
    }
    let agents = Set(harness.agentSessions.map(\.session))
    return harness.conversations.items?.first { $0.isAgent(stamp: stamp) }?.session.flatMap {
      agents.contains($0) ? $0 : nil
    }
  }

  /// A tap on the Live Activity (S5 of the design): every window connects and the tap waits
  /// (up to `spokenPatience`) for the lists to come afresh, then the conversation spoken to
  /// last (`QuickRecent.newestFirst`) opens as a quick action's does; from the mic
  /// (`dictating`), its composer starts an FXDictate recording (arch backlog 20261127100936).
  /// With no fresh list, the conversation the activity shows; with none known, the list, not
  /// dictating. In the car it opens without dictating.
  private func openSpoken(dictating: Bool) async {
    let dictates = dictating && !CarPlayConnection.shared.connected
    for harness in state.harnesses { harness.connect() }
    let deadline = ContinuousClock.now + Self.spokenPatience
    while ContinuousClock.now < deadline, !Task.isCancelled,
      state.harnesses.contains(where: { Self.awaitsSpokenList($0.status, listed: $0.listedSinceOpen) })
    {
      try? await Task.sleep(for: .milliseconds(100))
    }
    guard !Task.isCancelled else { return }
    let fresh = SpeakActivityPolicy.spokenToLast(state.harnesses.filter { $0.status.isOnline })
    let shown = SpeakActivityController.shared.shown
    let pairing = fresh?.pairing ?? shown?.pairing
    let stamp = fresh?.stamp ?? shown?.stamp
    guard let pairing, let stamp, state.harness(pairing) != nil else { return showOnList(nil) }
    await openQuick(.conversation(pairing: pairing, stamp: stamp), spoken: true, dictating: dictates)
  }

  /// How long a tap on the Live Activity waits for the windows' lists.
  static let spokenPatience: Duration = .seconds(5)

  /// Whether a tap on the Live Activity waits for this window: still connecting, coming back
  /// from a dropped stream (the usual state after the Lock Screen), or online but not yet listed.
  static func awaitsSpokenList(_ status: HarnessConnection.Status, listed: Bool) -> Bool {
    switch status {
    case .connecting, .reconnecting: true
    default: status.isOnline && !listed
    }
  }

  /// The session a quick action opens, once the window is online: a new scratch agent's or
  /// scratch note's editor, or the conversation's running one, or one resumed from it. Nil
  /// when it can't be had (offline for 30 s, the conversation gone or held by a MICA
  /// outside, the harness refusing).
  private func sessionForQuick(
    _ action: QuickAction, on harness: HarnessConnection, until deadline: ContinuousClock.Instant,
    isScratchWindow: Bool
  ) async -> HarnessSessionID? {
    while !Task.isCancelled, ContinuousClock.now < deadline {
      guard harness.status.isOnline else {
        try? await Task.sleep(for: .milliseconds(100))
        continue
      }
      switch action {
      case .newScratch:
        switch await harness.newScratch() {
        case .success(let session): return session
        case .failure(let failure):
          scratchFailure = failure.message
          return nil
        }
      case .newScratchNote:
        switch await harness.newScratchNote() {
        case .success(let session): return session
        case .failure(let failure):
          scratchFailure = failure.message
          return nil
        }
      case .conversation(_, let stamp):
        if let running = harness.agentSessions.first(where: {
          harness.summary($0.session)?.conversation == stamp
        }) {
          return running.session
        }
        if let conversation = harness.conversations.items?.first(where: { $0.isAgent(stamp: stamp) }) {
          let agents = Set(harness.agentSessions.map(\.session))
          switch QuickActions.pick(
            session: conversation.session, activeElsewhere: conversation.activeElsewhere,
            isAgentSession: { agents.contains($0) })
          {
          case .open(let session): return session
          case .list: return nil
          case .resume:
            if case .success(let session) = await harness.resume(conversation) { return session }
            return nil
          }
        }
        // The list may be yet to come: wait for it, up to the deadline.
        if harness.conversations.items != nil, harness.listedSinceOpen { return nil }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    guard !Task.isCancelled else { return nil }
    if action.makesScratch {
      scratchFailure =
        isScratchWindow ? "The Scratch window didn't connect." : "The window didn't connect."
    }
    return nil
  }

  /// Waits for the tapped session to be known by a live stream (not the list kept from
  /// before the app was suspended): found at once when online, or gone once the harness has
  /// listed afresh without it. A stream that resumed may never list afresh (it replays only
  /// what was missed), so after a few seconds online the answer is what it has. Offline, it
  /// waits up to `tapPatience` for the link (the banner says why meanwhile), until Cancel,
  /// another tap, or the harness refusing the pairing for good.
  private func routeForTap(_ tap: PushPayload, on harness: HarnessConnection) async -> DetailRoute? {
    let deadline = ContinuousClock.now + Self.tapPatience
    var onlineSince: ContinuousClock.Instant?
    while ContinuousClock.now < deadline, !Task.isCancelled {
      if harness.status.isRefused { return nil }
      guard harness.status.isOnline else {
        onlineSince = nil
        try? await Task.sleep(for: .milliseconds(100))
        continue
      }
      onlineSince = onlineSince ?? .now
      if let route = state.tapRoute(tap, on: harness) { return route }
      if harness.listedSinceOpen || ContinuousClock.now - onlineSince! > .seconds(4) { return nil }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return state.tapRoute(tap, on: harness)
  }

  /// How long a tap waits for its window's link: long enough to turn Tailscale on and come
  /// back to the app.
  static let tapPatience: Duration = .seconds(10 * 60)

  /// SwiftUI shows one sheet or cover at a time: pairing waits for the switcher to go.
  private func afterSwitcher() {
    if pairNext {
      pairNext = false
      showingPairing = true
    }
  }

  /// `FX_DEMO_SCREEN=switcher|session|terminal` with `FX_DEMO` set opens that screen at
  /// launch, so it can be screenshotted without driving the UI: `session` opens the
  /// current window's first agent session, `terminal` its first terminal.
  private func showDemoScreen() async {
    guard state.isDemo, let screen = ProcessInfo.processInfo.environment["FX_DEMO_SCREEN"],
      let window = state.currentWindow
    else { return }
    let deadline = ContinuousClock.now + .seconds(5)
    while !window.listedSinceOpen, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(100))
    }
    switch screen {
    case "switcher":
      showingSwitcher = true
    case "session":
      if let first = window.agentSessions.first {
        show(.agent(HarnessSessionRef(pairingID: window.id, session: first.session)))
      }
    default:
      break
    }
  }
}

/// Safari's tabs button, counting shared windows instead, with an orange dot while
/// anything anywhere is waiting on the user.
struct SwitcherIcon: View {
  let count: Int
  let attention: Int

  var body: some View {
    ZStack {
      Image(systemName: "square.on.square")
        .font(.system(size: 20))
      if count > 0 {
        Text("\(min(count, 99))")
          .font(.system(size: 9, weight: .bold))
          .offset(x: 2.5, y: 2.5)
      }
    }
    .overlay(alignment: .topTrailing) {
      if attention > 0 {
        Circle().fill(.orange).frame(width: 8, height: 8).offset(x: 4, y: -3)
      }
    }
  }
}

/// What a switcher card with attention opens (`RootView.open`): a session asking for
/// The user, on top of the window's list (mail waiting opens nothing: arch backlog
/// 20261121225620).
enum PickOpen: Equatable {
  case session(DetailRoute)

  /// What goes on top of the list.
  var route: DetailRoute? {
    if case .session(let route) = self { route } else { nil }
  }

  /// What a pick in the switcher does.
  enum Destination: Equatable {
    /// The current window: its list (the root), with `route`, if any, on top.
    case list(DetailRoute?)
    /// Another window becomes current, opening as `PickOpen` says (nil: where the user left it).
    case switchTo(PickOpen?)
  }

  /// A pick of `window` in the switcher, with `current` the window shown and `pick` what its
  /// card's attention opens: the current window picked again goes to its list, whatever
  /// was pushed on it (22 Nov; arch backlog 20261121202830).
  static func onPick(_ window: UUID, current: UUID?, pick: PickOpen?) -> Destination {
    current == window ? .list(pick?.route) : .switchTo(pick)
  }
}
