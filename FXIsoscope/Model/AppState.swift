import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import MicroProtocol
import NanoChat
import Observation
import UIKit

/// Names a paired harness's screen (its sessions) for navigation.
struct HarnessRef: Hashable, Sendable {
  var pairingID: UUID
}

/// Names one of a harness's sessions for navigation: its id is the harness's own (`s3`).
struct HarnessSessionRef: Hashable, Sendable {
  var pairingID: UUID
  var session: String
}

/// A viewer session (a read-only view of one file) on a paired harness, for the
/// navigation stack.
struct HarnessViewerRef: Hashable, Sendable {
  var pairingID: UUID
  var session: String
}

/// An editor session (one file's text, read on the phone) on a paired harness, for the
/// navigation stack.
struct HarnessEditorRef: Hashable, Sendable {
  var pairingID: UUID
  var session: String
}

/// What the agent screen, opened on its own, does with the session it was given, by the
/// session's listed kind. Only an agent session (a folder's agent) is watched there: a file's
/// agent lives in its file's viewer or editor session (fx-macroharness's "File sessions"),
/// shown in that file's screen, and attaching the agent screen to it shows no transcript and
/// no gate ("Starting…" for ever) and queues lines the hub refuses ("a viewer session has
/// no queue"). Not listed (yet, or any more): the agent screen, whose attach says what's wrong.
enum AgentScreenTarget: Equatable, Sendable {
  case agent
  /// A file's session: why not, and its own screen.
  case file(String, DetailRoute)
  /// Another kind (a terminal, the mover): why not.
  case other(String)

  static func of(kind: String?, _ ref: HarnessSessionRef) -> AgentScreenTarget {
    switch kind {
    case nil, .some(HarnessKinds.agent):
      .agent
    case .some(HarnessKinds.viewer):
      .file(
        "This is a file's viewer, not an agent: the file's agent is in its viewer.",
        .viewer(HarnessViewerRef(pairingID: ref.pairingID, session: ref.session)))
    case .some(HarnessKinds.editor):
      .file(
        "This is a file's editor, not an agent: the file's agent is with its editor.",
        .editor(HarnessEditorRef(pairingID: ref.pairingID, session: ref.session)))
    case let other?:
      .other("This is a \(other) session, not an agent.")
    }
  }

  /// The button that opens a file session's own screen.
  static func openLabel(_ route: DetailRoute) -> String {
    if case .editor = route { return "Open the Editor" }
    return "Open the Viewer"
  }
}

/// One nano conversation ("On this iPhone") for navigation, by `NanoConversation.id`.
struct NanoRef: Hashable, Sendable {
  var id: String
}

/// An agent's shell: its own screen (`DetailRoute.shell`), opened from its row in the tree.
struct HarnessShellTarget: Hashable, Sendable {
  var ref: HarnessSessionRef
  var shell: String
}

/// A paired harness's Macromail screen (its mover session, if one runs), for navigation.
struct HarnessMacromailRef: Hashable, Sendable {
  var pairingID: UUID
}

/// A paired harness's Pacer screen (its `pacing` events), for navigation.
struct HarnessPacerRef: Hashable, Sendable {
  var pairingID: UUID
}

/// A paired harness's Providers screen (the Claude accounts' figures and its emergency
/// provider), for navigation.
struct HarnessProvidersRef: Hashable, Sendable {
  var pairingID: UUID
}

/// A paired harness's Audit trail screen (the `audit` session it serves), for navigation;
/// `seq` is the entry it opens at (a tapped alert or crash push), nil for the newest.
struct HarnessAuditRef: Hashable, Sendable {
  var pairingID: UUID
  var seq: Int? = nil
}

/// A window's Resuming view (its harness's resume queue after a relaunch), for the list to
/// push.
struct HarnessResumeRef: Hashable, Sendable {
  var pairingID: UUID
}

/// One reminder's detail (an agent's scheduled prompt, shown as a row under the agent), for
/// navigation: `microspace` is the agent's location, as the harness names it, `stamp` the
/// agent's conversation stamp and `id` the reminder's.
struct HarnessReminderRef: Hashable, Sendable {
  var pairingID: UUID
  var microspace: String
  var stamp: String
  var id: String
}

/// The scratch window's Notes screen (083040), pushed by its Notes row: `pairingID` is the
/// window's (or the Mac's Scratch entry's), as the screen that pushed it.
struct ScratchNotesRef: Hashable, Sendable {
  var pairingID: UUID
}

/// One entry of a harness's audit log, by its seq, for the list to push its detail.
struct HarnessAuditEntryRef: Hashable, Sendable {
  var pairingID: UUID
  var seq: Int
}

/// A call to show in an agent's transcript (fx-agents-arch `2026-11-27-audit-call-link-design.md`):
/// left by the audit's "Show in Transcript" for the screen of `ref`.
struct CallRevealRequest: Equatable, Sendable {
  var ref: HarnessSessionRef
  var callID: String
}

/// The app's whole state: the paired shared windows (each one's harness), which one is
/// on screen, and the phone's notifications. Views read it from the environment.
@MainActor
@Observable
final class AppState {
  /// The paired harnesses: each shared window, spoken to directly.
  private(set) var harnesses: [HarnessConnection] = []

  /// Each shared window's filter (Selected, Active, All Agents or All Files; harmonise isos-4):
  /// the phone's own choice (the Mac's is separate). Kept by `viewKey`; All Files isn't saved.
  private(set) var filters: [String: AgentFilter] = [:]

  /// The windows (by `viewKey`) whose list shows hidden files: Show Hidden Files, in Window
  /// Options (harmonise isos-5).
  private(set) var hiddenShown: Set<String> = []

  /// The windows (by `viewKey`) whose Active list also shows idle agents: Show Idle Agents,
  /// in the Filter menu, as the Mac's View > Show Idle Agents (154511, 003050). Off by default.
  private(set) var idleShown: Set<String> = []

  /// The microspaces and folders folded on a window's list (what is under their row
  /// hidden), each by `foldKey`; remembered across launches.
  private(set) var folded: Set<String> = []

  /// Whether the lists show the services groups, Omniservices and Macroservices ("Show
  /// Services" in Window Options; fx-agents-arch `docs/2026-12-03-sidebar-rows-and-names-design.md`):
  /// the phone's own setting, for every window, on by default; remembered across launches.
  private(set) var showsServices = true

  /// Each session's unsent composer text (`Drafts`).
  @ObservationIgnored let drafts: Drafts
  /// Where each transcript, viewer and editor was left (`Places`), for the app's life.
  @ObservationIgnored let places = Places()
  /// The audit's "Show in Transcript": the agent screen it names takes it as it opens (or at
  /// once, if it is open), and scrolls to the call.
  var callReveal: CallRevealRequest?

  @ObservationIgnored private let store: PairingStore
  /// The app's defaults (a test's own suite in the unit tests); `applyPhoneSettings` writes the
  /// settings document's values into them, where the app reads them.
  @ObservationIgnored let defaults: UserDefaults
  @ObservationIgnored private let tokens: any TokenStoring
  /// How harness streams and requests travel: `URLSession.shared` in the app, a
  /// `URLProtocol` fake in tests and in demo mode (`DemoHarness`).
  @ObservationIgnored private let harnessSession: URLSession
  /// Asks whether a pairing link names a harness (`HTTPHarnessTransport.probe`).
  @ObservationIgnored private let probe: (PairingLink) async -> HTTPHarnessTransport.ProbeResult
  /// Since harmonise isos-4: each window's filter (`AgentFilter`'s raw value).
  static let filtersKey = "agentFilters"
  /// Since harmonise isos-5: the windows showing hidden files.
  static let hiddenShownKey = "showsHiddenFiles"
  /// The windows showing idle agents (154511); a save without it reads as none.
  static let idleShownKey = "showsIdleAgents"
  /// The levels saved before the Mac's four filters (`SidebarViewMode`), moved once
  /// (`loadFilters`).
  static let oldViewModesKey = "sidebarViews"
  /// Since harmonise isos-3: the folds of the Mac's tree.
  static let foldedKey = "foldedTree"
  /// The folds saved before the tree, dropped once (`loadFolded`).
  static let oldFoldedKey = "foldedMicrospaces"
  static let windowKey = "currentWindow"
  static let showsServicesKey = "showsServices"

  /// Launched with `FX_DEMO` set: pretend shared windows (`DemoHarness`) instead of the
  /// paired ones, for screenshots, UI tests and trying the UI without a Mac. Nothing is
  /// saved.
  let demo: DemoScenario?
  var isDemo: Bool { demo != nil }

  /// "On this iPhone": the phone's own nanoagents, always in the list of windows.
  let nano: NanoAgents

  /// The phone's place, for the windows' agents and the nanoagents (081549): the shared one in
  /// the app, a fixed place in the demo, one with no feed (it never reports) in a test's own
  /// defaults.
  let placeReporter: PlaceReporter

  init(
    defaults: UserDefaults = .standard,
    tokens: any TokenStoring = TokenKeychain(),
    harnessSession: URLSession = .shared,
    probe: ((PairingLink) async -> HTTPHarnessTransport.ProbeResult)? = nil,
    demo: DemoScenario? = DemoScenario(environment: ProcessInfo.processInfo.environment),
    nano: NanoAgents? = nil,
    placeReporter: PlaceReporter? = nil
  ) {
    self.defaults = defaults
    self.placeReporter =
      placeReporter
      ?? (demo != nil
        ? PlaceReporter(feed: PlaceDevice.isPhone ? DemoPlaceFeed() : nil, geocoder: DemoPlaceGeocoder(), defaults: nil)
        : defaults === UserDefaults.standard
          ? PlaceReporter.shared : PlaceReporter(feed: nil, geocoder: DemoPlaceGeocoder(), defaults: nil))
    // The standard defaults share one `NanoAgents` with the CarPlay scene, which can launch
    // with no phone screen; a test's own suite gets its own.
    self.nano =
      nano
      ?? (demo.map { NanoAgents.demo(configured: $0 != .unpaired) }
        ?? (defaults === UserDefaults.standard ? NanoAgents.shared : NanoAgents.live(defaults: defaults)))
    let installed = demo.map(DemoHarness.install)
    let session = installed?.session ?? harnessSession
    let tokens: any TokenStoring = demo == nil ? tokens : MemoryTokens()
    self.tokens = tokens
    self.harnessSession = session
    self.probe =
      probe ?? { link in
        await HTTPHarnessTransport.probe(baseURL: link.baseURL, token: link.token, session: session)
      }
    self.demo = demo
    drafts = Drafts(defaults: demo == nil ? defaults : nil)
    store = PairingStore(defaults: defaults)
    let saved: [Pairing]
    if let installed {
      saved = installed.windows.map { window in
        tokens.save(window.token, for: window.pairing.id)
        return window.pairing
      }
    } else {
      saved = store.load()
    }
    harnesses = saved.compactMap { pairing in
      tokens.load(for: pairing.id).map {
        HarnessConnection(pairing: pairing, token: $0, session: session)
      }
    }
    for harness in harnesses { keepHost(harness) }
    if demo == nil {
      (filters, hiddenShown) = Self.loadFilters(defaults, windows: harnesses.map(\.id))
      let windows = Set(harnesses.map { Self.viewKey(window: $0.id) })
      idleShown = Set(defaults.stringArray(forKey: Self.idleShownKey) ?? []).intersection(windows)
    }
    folded = demo != nil ? [] : Self.loadFolded(defaults)
    watchScratchRows()
    chosenWindow = demo != nil ? nil : defaults.string(forKey: Self.windowKey).flatMap(UUID.init)
    // Nothing saved reads as on.
    showsServices = demo != nil || (defaults.object(forKey: Self.showsServicesKey) as? Bool ?? true)
    if demo == nil { self.nano.audit?.onRecord = { [weak self] in self?.sendNanoAudit() } }
    self.placeReporter.targets = { [weak self] in (self?.harnesses ?? []).map { $0 as any PlaceTarget } }
    if demo != nil || placeReporter != nil {
      let reporter = self.placeReporter
      self.nano.place = { [weak reporter] in reporter?.current() }
      self.nano.placeGone = { [weak reporter] in reporter?.gone ?? .stale }
    }
  }

  // MARK: The nanoagents' audit record

  /// Sends the nanoagents' entries owed to every paired Mac that takes them (each window's
  /// harness; the windows of one Mac share a cursor, and its harness writes each entry once).
  func sendNanoAudit() {
    for harness in harnesses { harness.sendNanoAudit() }
  }

  // MARK: Pairing

  /// What pairing a link came to.
  enum Paired {
    case harness(HarnessConnection)
    /// The link's harness refused its token, or none answered.
    case refused(String)
  }

  /// Pairs with the shared window the link names, once its harness has answered.
  func pair(_ link: PairingLink) async -> Paired {
    switch await probe(link) {
    case .harness:
      return .harness(pairHarness(link))
    case .unauthorized:
      return .refused("The Mac's harness refused that link's token — is it the newest QR code?")
    case .notHarness:
      return .refused("No shared window answered at that link — is FXMacroscope up to date?")
    case .unknown(let why):
      return .refused(why)
    }
  }

  /// Pairs with a shared window's harness. The same address again (a new token) replaces
  /// the old pairing.
  @discardableResult
  func pairHarness(_ link: PairingLink) -> HarnessConnection {
    let id = harnesses.first { $0.pairing.baseURL == link.baseURL }?.id ?? UUID()
    var pairing = Pairing(id: id, baseURL: link.baseURL, addedAt: .now)
    if let old = harnesses.first(where: { $0.id == id }) {
      pairing.host = old.pairing.host
      pairing.root = old.pairing.root
      pairing.anonymous = old.pairing.anonymous
      pairing.notificationsOff = old.pairing.notificationsOff
      pairing.features = old.pairing.features
      old.suspend()
      harnesses.removeAll { $0 === old }
    }
    let harness = HarnessConnection(pairing: pairing, token: link.token, session: harnessSession)
    keepHost(harness)
    harness.setPush(pushRegistration(for: harness))
    harnesses.append(harness)
    chosenWindow = id  // a window just added is the one the user wants to see
    tokens.save(link.token, for: id)
    savePairings()
    addMissingPhoneSettings()  // its notifications key, at once rather than at the next return
    harness.connect()
    return harness
  }

  /// Forgets a harness: it pushes to this phone no more, and the phone leaves it (its
  /// sessions watched by nobody else end).
  func forget(_ harness: HarnessConnection) {
    harness.suspend()
    harnesses.removeAll { $0 === harness }
    // The Mac's cursor goes with its last window, so a Mac that's gone doesn't hold the
    // nanoagents' queue.
    if !harnesses.contains(where: { $0.macID == harness.macID }) {
      nano.audit?.outbox.removePairing(harness.macID)
    }
    if chosenWindow == harness.id { chosenWindow = nil }
    drafts.forget(pairing: harness.id)
    places.forget(pairing: harness.id)
    tokens.delete(for: harness.id)
    savePairings()
    let key = Self.viewKey(window: harness.id)
    // Both, always: `||` would skip Show Hidden Files whenever a filter was removed.
    let droppedFilter = filters.removeValue(forKey: key) != nil
    let droppedHidden = hiddenShown.remove(key) != nil
    let droppedIdle = idleShown.remove(key) != nil
    if droppedFilter || droppedHidden || droppedIdle { saveFilters() }
    let prefix = Self.viewKey(window: harness.id) + "|"
    if folded.contains(where: { $0.hasPrefix(prefix) }) {
      folded = folded.filter { !$0.hasPrefix(prefix) }
      saveFolded()
    }
    Task {
      await harness.unregisterPush()
      await harness.leave()
    }
  }

  /// Saves the pairings again when a harness's `hello` names its Mac afresh.
  private func keepHost(_ harness: HarnessConnection) {
    harness.hostChanged = { [weak self] _ in
      self?.savePairings()
      self?.addMissingPhoneSettings()  // the window's name may have come with it
    }
    // The demo's windows never report (and the demo's nanoagents record nothing anyway).
    harness.nanoAudit = isDemo ? nil : nano.audit?.outbox
    harness.placeReporter = placeReporter
  }

  private func savePairings() {
    guard !isDemo else { return }
    store.save(harnesses.map(\.pairing))
  }

  // MARK: Harnesses

  /// The shared window picked in the switcher (persisted, so the app reopens on it); nil
  /// means "the first there is".
  var chosenWindow: UUID? {
    didSet {
      guard chosenWindow != oldValue, !isDemo else { return }
      defaults.set(chosenWindow?.uuidString, forKey: Self.windowKey)
    }
  }

  /// A microspace a window's list is to unfold and scroll to, once it shows: the first
  /// with mail waiting, when a switcher card's only attention is mail (12 Nov).
  /// The window's `HarnessScreen` takes it.
  var revealMicrospace: MicrospaceReveal?
  /// Which pane each file session's screen showed last, for a window switched back to.
  var filePanes = FilePaneMemory()
  /// The agent session whose screen was shown last (the phone's selection, for a list's
  /// change of tab to keep in view).
  var lastOpened: HarnessSessionRef?
  /// The conversation that screen showed, when known: after FXMacroscope relaunches, its
  /// agent may come back under another id (`lastOpenedSession`).
  var lastOpenedConversation: String?
  /// A session just made by New Scratch: its screen takes the keyboard when it shows, once.
  var focusComposerOn: HarnessSessionRef?
  /// A session opened by a tap on the Live Activity's mic: its composer starts an FXDictate
  /// recording when it shows, once, as a tap on its `DictateButton` would.
  var dictateComposerOn: HarnessSessionRef?
  /// A nano conversation just made by New Agent: its screen takes the keyboard when it shows, once.
  var focusNanoComposerOn: String?

  /// The shared window the root shows: the one chosen, while it's still paired, else the
  /// switcher's first. Nil only with no shared window.
  var currentWindow: HarnessConnection? {
    if showsNano { return nil }
    // A Mac's Scratch id: nil while its Scratch entry is what shows (`currentScratch`), its
    // real scratch window once that is shared and known.
    if let mac = chosenWindow.flatMap(scratchMac(forWindow:)) { return scratchWindow(onMac: mac.id) }
    return chosenWindow.flatMap(harness) ?? harnessMacs.first?.windows.first
  }

  /// Whether the window on screen is "On this iPhone" (the nanoagents), not a shared window.
  var showsNano: Bool { chosenWindow == NanoAgents.windowID }

  /// The id of the window on screen: `NanoAgents.windowID` for the nanoagents, else the
  /// current shared window's pairing id. Nil only with no shared window and no nano choice.
  var currentWindowID: UUID? {
    showsNano ? NanoAgents.windowID : currentScratch?.id ?? currentWindow?.id
  }
  /// The switcher: the shared windows, grouped by Mac.
  var harnessMacs: [HarnessMacGroup] { HarnessMacGroup.groups(harnesses) }

  /// The shared window that is the scratch macrospace's own on `harness`'s Mac, where scratch
  /// microspaces are listed and made: that Mac's paired window whose root directly holds a
  /// scratch microspace's folder, known from the scratch rows `harness` serves (every window
  /// of a Mac serves the same). A window's root is what its hello said, or, before it has been
  /// heard this launch, what the pairing remembers. Nil when it isn't paired, or `harness` has
  /// not listed a scratch microspace yet.
  func scratchWindow(for harness: HarnessConnection) -> HarnessConnection? {
    scratchWindow(onMac: harness.macID)
  }

  /// The same for the Mac `macID` (a `HarnessConnection.macID`): the scratch rows are those any
  /// of its windows has listed.
  func scratchWindow(onMac macID: String) -> HarnessConnection? {
    let rows = harnesses.filter { $0.macID == macID }.flatMap { ($0.folders.items ?? []).filter(\.scratch) }
    let windows = harnesses.map { window -> (root: String?, anonymous: Bool, mac: String) in
      let heard = window.version != nil
      return (
        heard ? window.root : window.pairing.root,
        heard ? window.anonymous : window.pairing.anonymous ?? false, window.macID
      )
    }
    let index = HarnessScreen.scratchWindowIndex(
      windows: windows, scratchRows: rows, onMac: macID)
    return index.map { harnesses[$0] }
  }

  /// The Scratch entry of the Mac `macID`: nil when one of its shared windows is the scratch
  /// macrospace's own (that one is shown, never two), or when no window of it is paired.
  func scratchEntry(onMac macID: String) -> ScratchEntry? {
    guard scratchWindow(onMac: macID) == nil else { return nil }
    let windows = harnesses.filter { $0.macID == macID }  // pairing order
    guard let first = windows.first else { return nil }
    let online = windows.map { $0.status.isOnline }
    let backing = ScratchEntry.backingIndex(online: online).map { windows[$0] }
    let reader =
      ScratchEntry.readerIndex(online: online, listed: windows.map { $0.folders.items != nil })
      .map { windows[$0] } ?? first
    return ScratchEntry(
      id: ScratchEntry.windowID(mac: macID), macID: macID, macName: first.macName,
      backing: backing, reader: reader, stored: storedScratch(onMac: macID))
  }

  /// The Scratch rows remembered for each Mac (`StoredScratchRows`), read from the defaults once.
  @ObservationIgnored private var storedScratchRows: [String: StoredScratchRows?] = [:]

  private func storedScratch(onMac macID: String) -> StoredScratchRows? {
    guard !isDemo else { return nil }
    if let known = storedScratchRows[macID] { return known }
    let loaded = StoredScratchRows.load(defaults, mac: macID)
    storedScratchRows[macID] = .some(loaded)
    return loaded
  }

  /// Remembers each Mac's Scratch rows whenever its reader lists them differently (074814); it
  /// runs again after every change to what it read.
  func watchScratchRows() {
    guard !isDemo else { return }
    let captured = withObservationTracking {
      scratchEntries.compactMap { entry in entry.capture.map { (entry.macID, $0) } }
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchScratchRows() }
    }
    for (mac, rows) in captured where storedScratch(onMac: mac) != rows {
      storedScratchRows[mac] = .some(rows)
      StoredScratchRows.save(rows, defaults, mac: mac)
    }
  }

  /// The Scratch entries, one per Mac that has one, in the switcher's order.
  var scratchEntries: [ScratchEntry] { harnessMacs.compactMap { scratchEntry(onMac: $0.id) } }

  /// The Mac whose Scratch window id is `id`, whether its Scratch entry or a real scratch window
  /// shows now. Nil when `id` is no Mac's.
  func scratchMac(forWindow id: UUID) -> HarnessMacGroup? {
    harnessMacs.first { ScratchEntry.windowID(mac: $0.id) == id }
  }

  /// The Scratch entry on screen: the chosen window is a Mac's Scratch id and that Mac has no
  /// scratch window of its own shared.
  var currentScratch: ScratchEntry? {
    guard !showsNano, let mac = chosenWindow.flatMap(scratchMac(forWindow:)) else { return nil }
    return scratchEntry(onMac: mac.id)
  }

  /// Where New Scratch makes its agent on a Mac, and which window shows it: its real scratch
  /// window when shared, else its Scratch entry, through the backing window (nil when none is
  /// connected: New Scratch is off). Nil when the Mac has no window paired.
  func scratchTarget(onMac macID: String) -> ScratchTarget? {
    if let real = scratchWindow(onMac: macID) { return ScratchTarget(windowID: real.id, harness: real) }
    return scratchEntry(onMac: macID).map { ScratchTarget(windowID: $0.id, harness: $0.backing) }
  }

  /// The Mac a New Scratch quick action is for: the one on screen (its Scratch entry, or its
  /// window), else the first.
  var scratchQuickMac: String? {
    currentScratch?.macID ?? (currentWindow ?? harnessMacs.first?.windows.first)?.macID
  }

  func harness(_ id: UUID) -> HarnessConnection? {
    harnesses.first { $0.id == id }
  }

  /// Opens every harness's stream (the app became active).
  func connectHarnesses() {
    for harness in harnesses { harness.connect() }
    placeReporter.foreground()
  }

  /// Drops every harness's stream without leaving (the app went to the background): each
  /// harness keeps the phone's sessions for its grace period.
  func suspendHarnesses() {
    for harness in harnesses { harness.suspend() }
    placeReporter.background()
    // The "focus none" each harness was just sent must get out before iOS suspends the app.
    let busy = harnesses
    let held = BackgroundTaskBox()
    held.id = UIApplication.shared.beginBackgroundTask(withName: "focus-none") {
      held.end()
    }
    guard held.id != .invalid else { return }
    Task { @MainActor in
      for harness in busy { await harness.pushSettled() }
      held.end()
    }
  }

  // MARK: Notifications

  /// This phone's APNs token (`PushCenter`), once it has one.
  private(set) var pushToken: String?
  /// Whether the system lets notifications show.
  private(set) var pushAllowed = false
  /// Which APNs the token is for (the entitlement's, through Info.plist).
  @ObservationIgnored var pushEnvironment = PushEnvironment.current

  /// A new token, or the system's permission changed: every harness is told.
  func pushChanged(token: String?, allowed: Bool) {
    guard !isDemo, token != pushToken || allowed != pushAllowed else { return }
    pushToken = token
    pushAllowed = allowed
    for harness in harnesses { harness.setPush(pushRegistration(for: harness)) }
  }

  /// What `harness` is told: register while the system allows notifications and they're
  /// on for it, else unregister; nothing until there's a token.
  func pushRegistration(for harness: HarnessConnection) -> PushRegistration? {
    guard !isDemo, let pushToken else { return nil }
    return PushRegistration(
      token: pushToken, environment: pushEnvironment,
      wanted: pushAllowed && notificationsOn(harness))
  }

  /// Whether `harness`'s notifications are on (Settings): on unless turned off.
  func notificationsOn(_ harness: HarnessConnection) -> Bool {
    harness.pairing.notificationsOff != true
  }

  /// Turns `harness`'s notifications on or off: off unregisters this phone with it.
  func setNotifications(_ on: Bool, for harness: HarnessConnection) {
    harness.setNotificationsOff(!on)
    harness.setPush(pushRegistration(for: harness))
  }

  /// The harness a notification came from: the same root (or anonymous) on the same Mac,
  /// by what its last `hello` said, this launch's or the pairing's. One online first.
  func harness(for payload: PushPayload) -> HarnessConnection? {
    let matching = harnesses.filter { harness in
      let heard = harness.version != nil
      return payload.matches(
        root: heard ? harness.root : harness.pairing.root,
        anonymous: heard ? harness.anonymous : harness.pairing.anonymous ?? false,
        host: harness.pairing.host?.id)
    }
    return matching.first { $0.status.isOnline } ?? matching.first
  }

  /// Reports a "couldn't answer" note the phone showed to the audit trail (`audit-notified`,
  /// UX wave 3), on the harness the push came from. Nothing when that harness isn't found,
  /// isn't connected or doesn't offer the seen mark: reports aren't queued (a gap the
  /// technical design notes). A refusal is only logged (`HarnessAuditWatch`). Whether sent.
  @discardableResult
  func reportNotAnswered(_ payload: PushPayload, title: String, body: String, shownAt: Date = Date()) -> Bool {
    guard let harness = harness(for: payload) else { return false }
    return harness.audit.report(Self.notAnsweredReport(payload, title: title, body: body, shownAt: shownAt))
  }

  /// What `reportNotAnswered` sends: the push's session and ask, the note's words, when.
  /// The ask is passed as the push gave it (Macromail's is `held`, never answered here);
  /// nothing on the phone keys answered state on it.
  static func notAnsweredReport(
    _ payload: PushPayload, title: String, body: String, shownAt: Date, timeZone: TimeZone = .current
  ) -> AuditNotified {
    AuditNotified(
      target: .session(payload.session), what: .notAnswered, ask: payload.ask, title: title,
      body: body, shownAt: AuditPresentation.wireTime(shownAt, timeZone: timeZone))
  }

  /// Whether a notification's session still asks: nil when it can't say yet (its harness
  /// not found, not online, not listed since it connected; or not an agent's ask, as
  /// Macromail's held mail isn't a session's state).
  func stillAsking(_ payload: PushPayload) -> Bool? {
    guard payload.kind == nil || payload.kind == HarnessKinds.agent,
      let harness = harness(for: payload), harness.status.isOnline, harness.listedSinceOpen
    else { return nil }
    // By its conversation when the push named one: the session it asked in may be gone (a
    // restart, a new client) while the conversation runs on in another.
    guard let session = Self.agentSession(for: payload, on: harness),
      let summary = harness.summary(session)
    else { return false }
    return summary.needsAttention
  }

  /// The agent session a push is about, on `harness`: its own `session` while that still
  /// runs the conversation the push named (or it named none); else whichever session runs
  /// that conversation now, by the agents' summaries, then the `conversations` list. nil
  /// when no session runs it.
  /// The listed session the phone's last agent screen showed (`lastOpened`): its id while
  /// that still runs the conversation, else the agent session running it now; with no
  /// conversation known, the id alone.
  static func lastOpenedSession(
    _ session: HarnessSessionID?, conversation: String?, on harness: HarnessConnection
  ) -> HarnessSessionInfo? {
    let own = harness.sessions.first { $0.session == session }
    guard let conversation else { return own }
    if let own, harness.summary(own.session)?.conversation == conversation { return own }
    return harness.agentSessions.first { harness.summary($0.session)?.conversation == conversation }
  }

  /// The agent `harness`'s list treats as selected: the one the phone's last agent screen
  /// showed (`lastOpenedSession`), while it runs on `harness`. Selected lists it alone, and
  /// Active keeps it asleep (scopekit's `Conversation.isSelected`; backlog 042437).
  func selectedSession(on harness: HarnessConnection) -> HarnessSessionID? {
    guard let lastOpened, lastOpened.pairingID == harness.id else { return nil }
    return Self.lastOpenedSession(
      lastOpened.session, conversation: lastOpenedConversation, on: harness)?.session
  }

  static func agentSession(for payload: PushPayload, on harness: HarnessConnection)
    -> HarnessSessionID?
  {
    let own = harness.sessions.first { $0.session == payload.session }
    guard let asked = payload.conversation else {
      return own?.kind == HarnessKinds.agent ? payload.session : nil
    }
    if own?.kind == HarnessKinds.agent, harness.summary(payload.session)?.conversation == asked {
      return payload.session
    }
    if let running = harness.agentSessions.first(where: {
      harness.summary($0.session)?.conversation == asked
    }) {
      return running.session
    }
    let listed = harness.conversations.items?.first { $0.isAgent(stamp: asked) || $0.id == asked }
    if let session = listed?.session,
      harness.agentSessions.contains(where: { $0.session == session }),
      harness.summary(session)?.conversation.map({ $0 == listed?.stamp }) ?? true
    {
      return session
    }
    return nil
  }

  /// Where a tapped notification opens, on its harness: the agent's screen, found by the
  /// conversation the push named (`agentSession(for:on:)`), so a push whose session is gone
  /// (the harness restarted, the phone's client was let go) still opens the agent where it
  /// runs now, gate and all; nil for the window's root (no session runs the conversation;
  /// Macromail's mail). A harness numbers its sessions from `s1` each time it starts, so
  /// the push's own id opens only while its summary names the same conversation.
  func tapRoute(_ payload: PushPayload, on harness: HarnessConnection) -> DetailRoute? {
    // An alert or crash push: the Audit trail, at its entry, once the harness says it serves it.
    if let seq = payload.auditSeq {
      return harness.servesAudit ? .audit(HarnessAuditRef(pairingID: harness.id, seq: seq)) : nil
    }
    if payload.kind == nil || payload.kind == HarnessKinds.agent,
      let session = Self.agentSession(for: payload, on: harness)
    {
      return .agent(HarnessSessionRef(pairingID: harness.id, session: session))
    }
    guard let info = harness.sessions.first(where: { $0.session == payload.session }) else {
      return nil
    }
    if let asked = payload.conversation, harness.summary(payload.session)?.conversation != asked {
      return nil
    }
    switch info.kind {
    case HarnessKinds.agent:
      return .agent(HarnessSessionRef(pairingID: harness.id, session: payload.session))
    case HarnessKinds.mover:
      // A held message's push: the Macromail screen, which finds the mover itself.
      return .macromail(HarnessMacromailRef(pairingID: harness.id))
    default:
      return nil
    }
  }

  /// The window a tapped notification shows in (20261120100823): its harness's, except for a
  /// scratch agent's when the Mac's scratch window isn't shared. Then it is the Mac's Scratch
  /// entry, the only place its row is listed (every other window hides scratch rows); the
  /// agent opens on top of it through the same harness, as the entry's own rows do. Known
  /// once the harness has listed its scratch rows.
  func tapWindow(_ payload: PushPayload, on harness: HarnessConnection) -> UUID {
    Self.tapWindowID(
      location: payload.location ?? harness.sessions.first { $0.session == payload.session }?.location,
      scratchLocations: Set((harness.folders.items ?? []).filter(\.scratch).map(\.location)),
      window: harness.id, scratchEntry: scratchEntry(onMac: harness.macID)?.id)
  }

  /// `tapWindow`'s rule, as a pure function.
  nonisolated static func tapWindowID(
    location: String?, scratchLocations: Set<String>, window: UUID, scratchEntry: UUID?
  ) -> UUID {
    guard let location, let scratchEntry, scratchLocations.contains(location) else { return window }
    return scratchEntry
  }

  // MARK: Nanovisors

  /// Each Mac's nanovisor, by the Mac's group id; made when the switcher first shows it.
  @ObservationIgnored private var nanovisors: [String: MacNanovisor] = [:]
  /// The windows each nanovisor's clients were made from, so they're made again only when
  /// those change (each takes a Keychain read).
  @ObservationIgnored private var nanovisorWindows: [String: [UUID]] = [:]

  /// The nanovisor of `mac`, looked for through its shared windows' links (the same host,
  /// the nanovisor's port) with each window's token, the Mac's one token.
  func nanovisor(for mac: HarnessMacGroup) -> MacNanovisor {
    let nanovisor = nanovisors[mac.id] ?? MacNanovisor()
    if nanovisors[mac.id] == nil {
      nanovisors[mac.id] = nanovisor
      let id = mac.id
      nanovisor.actionDone = { [weak self] in self?.reconnect(mac: id) }
    }
    let windows = mac.windows.map(\.id)
    if nanovisorWindows[mac.id] != windows {
      nanovisorWindows[mac.id] = windows
      // Each window's link host, then the Mac's `.local` name (`NanovisorClient.clients`).
      nanovisor.clients = mac.windows.flatMap { harness in
        tokens.load(for: harness.id).map {
          NanovisorClient.clients(
            harnessURL: harness.pairing.baseURL, token: $0, session: harnessSession)
        } ?? []
      }
    }
    return nanovisor
  }

  /// The nanovisor of the Mac `harness` is on, once the switcher has shown that Mac.
  func nanovisor(of harness: HarnessConnection) -> MacNanovisor? {
    nanovisors[harness.macID]
  }

  /// After an action on a Mac's FXMacroscope: its windows waiting to reconnect try again
  /// now, rather than at their next backoff (up to 15 s). A suspended one (the app in the
  /// background) stays so.
  func reconnect(mac id: String) {
    for harness in harnesses where harness.macID == id {
      guard case .reconnecting = harness.status else { continue }
      harness.suspend()
      harness.connect()
    }
  }

  // MARK: The list's filter (Selected, Active, All Agents, All Files) and Show Hidden Files

  /// A shared window's filter: what its list shows (scopekit's `AgentFilter`, the Mac's
  /// filters), remembered per window. All Files (`.standard`) until the user picks another.
  /// Selected left the phone's filter (070313): a window saved at Selected shows Active.
  func filter(window: UUID) -> AgentFilter {
    let filter = filters[Self.viewKey(window: window)] ?? .standard
    return filter == .selected ? .active : filter
  }

  func setFilter(_ filter: AgentFilter, window: UUID) {
    let key = Self.viewKey(window: window)
    guard filters[key, default: .standard] != filter else { return }
    filters[key] = filter == .standard ? nil : filter
    saveFilters()
  }

  /// Whether a window's list shows hidden files (dot files) at All Files: Show Hidden Files,
  /// per window, as on the Mac. Off until the user turns it on.
  func showsHidden(window: UUID) -> Bool {
    hiddenShown.contains(Self.viewKey(window: window))
  }

  func setShowsHidden(_ shows: Bool, window: UUID) {
    let key = Self.viewKey(window: window)
    guard hiddenShown.contains(key) != shows else { return }
    if shows { hiddenShown.insert(key) } else { hiddenShown.remove(key) }
    saveFilters()
  }

  /// Whether a window's Active list also shows idle agents (Show Idle Agents), per window,
  /// as on the Mac. Off until the user turns it on.
  func showsIdle(window: UUID) -> Bool {
    idleShown.contains(Self.viewKey(window: window))
  }

  func setShowsIdle(_ shows: Bool, window: UUID) {
    let key = Self.viewKey(window: window)
    guard idleShown.contains(key) != shows else { return }
    if shows { idleShown.insert(key) } else { idleShown.remove(key) }
    saveFilters()
  }

  /// A window's key: its pairing ID, marked as a window's.
  static func viewKey(window: UUID) -> String {
    "window/" + window.uuidString
  }

  private func saveFilters() {
    guard !isDemo else { return }
    Self.save(filters: filters, hiddenShown: hiddenShown, defaults)
    defaults.set(idleShown.sorted(), forKey: Self.idleShownKey)
  }

  private static func save(
    filters: [String: AgentFilter], hiddenShown: Set<String>, _ defaults: UserDefaults
  ) {
    defaults.set(filters.mapValues(\.rawValue), forKey: filtersKey)
    defaults.set(hiddenShown.sorted(), forKey: hiddenShownKey)
  }

  /// An old level as the Mac's filters (harmonise isos-4): Selected and Active as they were;
  /// Inactive, which listed every agent and no files, is All Agents; Files is All Files;
  /// Hidden is All Files with Show Hidden Files on. Not scopekit's `AgentFilter(mode:)`,
  /// which maps the Mac's old levels, which meant something else.
  static func migrated(_ level: SidebarViewMode) -> (filter: AgentFilter, showsHidden: Bool) {
    switch level {
    case .selected: (.selected, false)
    case .sessions: (.active, false)
    case .agents: (.all, false)
    case .microspaces: (.allFiles, false)
    case .conversations: (.allFiles, true)
    }
  }

  /// The saved filters and Show Hidden Files. The first launch after isos-4 (no filters
  /// saved yet) moves each paired window's old level over, once: the saved one, or Hidden,
  /// the old default, which wasn't saved; then drops the old levels.
  static func loadFilters(
    _ defaults: UserDefaults, windows: [UUID]
  ) -> (filters: [String: AgentFilter], hiddenShown: Set<String>) {
    guard defaults.object(forKey: filtersKey) == nil else {
      let saved = defaults.dictionary(forKey: filtersKey) as? [String: String] ?? [:]
      return (
        saved.compactMapValues(AgentFilter.init(rawValue:)),
        Set(defaults.stringArray(forKey: hiddenShownKey) ?? [])
      )
    }
    let old = defaults.dictionary(forKey: oldViewModesKey) as? [String: String] ?? [:]
    var filters: [String: AgentFilter] = [:]
    var hiddenShown: Set<String> = []
    for window in windows {
      let key = viewKey(window: window)
      let (filter, shows) = migrated(SidebarViewMode(saved: old[key]))
      if filter != .standard { filters[key] = filter }
      if shows { hiddenShown.insert(key) }
    }
    defaults.removeObject(forKey: oldViewModesKey)
    save(filters: filters, hiddenShown: hiddenShown, defaults)
    return (filters, hiddenShown)
  }

  // MARK: Folded microspaces

  /// Whether a filter lets a microspace fold: every one but Active and Needs attention, which
  /// are always fully open (as FXMacroscope's), and Selected, whose one row a fold would hide
  /// (042437). The one place that says so.
  static func canFold(in filter: AgentFilter) -> Bool {
    filter != .active && filter != .attention && filter != .selected
  }

  /// Whether a window's current filter lets a microspace fold.
  func canFold(window: UUID) -> Bool {
    Self.canFold(in: self.filter(window: window))
  }

  /// Whether a microspace's sessions are folded away under its group row: never in Active,
  /// whatever is saved (the saved state is Agents', Files' and All's, and is left alone).
  func isFolded(_ location: String, window: UUID) -> Bool {
    canFold(window: window) && folded.contains(Self.foldKey(location, window: window))
  }

  /// Folds or unfolds a microspace; in Active it does nothing, so Active never writes the
  /// saved state.
  func setFolded(_ isFolded: Bool, _ location: String, window: UUID) {
    guard canFold(window: window) else { return }
    let key = Self.foldKey(location, window: window)
    guard folded.contains(key) != isFolded else { return }
    if isFolded { folded.insert(key) } else { folded.remove(key) }
    saveFolded()
  }

  /// A microspace's key: its window's, then its location.
  static func foldKey(_ location: String, window: UUID) -> String {
    viewKey(window: window) + "|" + location
  }

  /// The saved folds. Those saved before the tree (harmonise isos-3) are dropped, once, so
  /// every panel opens unfolded: a fold meant for a microspace's own agents would now hide
  /// the microspaces nested under it too.
  static func loadFolded(_ defaults: UserDefaults) -> Set<String> {
    defaults.removeObject(forKey: oldFoldedKey)
    return Set(defaults.stringArray(forKey: foldedKey) ?? [])
  }

  private func saveFolded() {
    guard !isDemo else { return }
    defaults.set(folded.sorted(), forKey: Self.foldedKey)
  }

  // MARK: Show Services

  /// Shows or hides the services groups on every window's list. A service screen already
  /// open stays open.
  func setShowsServices(_ shows: Bool) {
    guard showsServices != shows else { return }
    showsServices = shows
    guard !isDemo else { return }
    defaults.set(shows, forKey: Self.showsServicesKey)
  }

  // MARK: Attention

  /// The harnesses' agent sessions waiting on the user, plus the mail they can't post: the
  /// switcher button's dot and the haptic.
  var attentionCount: Int {
    harnesses.reduce(0) { $0 + $1.attentionCount }
  }

  /// What really waits on the user, for the icon's badge: `attentionCount` once every harness
  /// is connected and has listed its sessions (0 with no harness), else nil, because a
  /// harness that isn't there, or hasn't said yet, leaves the count short.
  var settledAttentionCount: Int? {
    guard harnesses.allSatisfy({ $0.status.isOnline && $0.listedSinceOpen }) else { return nil }
    return attentionCount
  }

  // MARK: Usage limits

  /// The account's usage limits, newest per source across the harnesses (the figures are
  /// the account's, whichever session or Mac reported them); empty when none has (an API
  /// key's provider sends none). Once a `claude-accounts` line has come, the Claude
  /// subscription's are the active account's, or none (152921, `ActiveAccountUsage.limits`):
  /// the gauge, the Pacer and Providers screens all read them here.
  var usageLimits: [UsageLimits] {
    ActiveAccountUsage.limits(
      UsageLimitsBoard.newest(across: harnesses.map(\.usageLimits)), accounts: claudeAccounts)
  }

  /// The newest `claude-accounts` line across the harnesses (`ActiveAccountUsage.newest`);
  /// nil until one sends it (an older harness never does).
  var claudeAccounts: ClaudeAccounts? {
    ActiveAccountUsage.newest(
      harnesses.compactMap { harness -> (accounts: ClaudeAccounts, order: Int)? in
        guard let accounts = harness.claudeAccounts, let order = harness.claudeAccountsOrder
        else { return nil }
        return (accounts, order)
      })
  }

  /// The account's extra usage, newest per source across the harnesses, by source; empty
  /// until a harness or session sends a `usage-spend` (an older harness never does). Once a
  /// `claude-accounts` line has come, the Claude subscription's is the active account's, or
  /// none (`ActiveAccountUsage.spends`, as for `usageLimits`).
  var usageSpends: [String: UsageSpend] {
    let board = UsageSpendBoard.newest(across: harnesses.map(\.usageSpend))
    return Dictionary(
      ActiveAccountUsage.spends(board, accounts: claudeAccounts).map { ($0.source, $0) },
      uniquingKeysWith: { _, newer in newer })
  }

  /// Whether the provider of the sessions watched reports usage figures at all: false when
  /// one says it doesn't and none says it does, nil when none says (an older MICA).
  var providerReportsUsageLimits: Bool? {
    let says = harnesses.compactMap(\.providerReportsUsageLimits)
    if says.contains(true) { return true }
    return says.isEmpty ? nil : false
  }
}

/// Pairing tokens in memory: demo mode's, where nothing is saved.
@MainActor
final class MemoryTokens: TokenStoring {
  private(set) var saved: [UUID: String] = [:]

  func save(_ token: String, for pairing: UUID) { saved[pairing] = token }
  func load(for pairing: UUID) -> String? { saved[pairing] }
  func delete(for pairing: UUID) { saved[pairing] = nil }
}

/// A microspace for a window's list to unfold and scroll to (`AppState.revealMicrospace`).
struct MicrospaceReveal: Equatable, Sendable {
  var window: UUID
  var location: String
}


/// An iOS background task's id, ended once (by the sends settling or by iOS's expiry).
@MainActor
private final class BackgroundTaskBox {
  var id = UIBackgroundTaskIdentifier.invalid

  func end() {
    guard id != .invalid else { return }
    UIApplication.shared.endBackgroundTask(id)
    id = .invalid
  }
}
