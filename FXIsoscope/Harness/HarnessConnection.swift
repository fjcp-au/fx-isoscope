import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import NanoChat
import Observation
import SwiftUI

/// One paired harness, live: a shared FXMacroscope window's fx-macroharness, reached over
/// HTTP. It keeps the stream open while the app is active, keeps the harness's session
/// list current from its broadcasts, and routes each watched session's traffic to its
/// `HarnessAgentWatch`.
///
/// The phone is one more client of the harness, like the Mac's own window: it lists,
/// starts, attaches, detaches and stops sessions under the same rules. Going to the
/// background just drops the stream (`suspend`): the harness keeps the phone's sessions
/// for its grace period (about a minute), and coming back within it resumes them.
@MainActor
@Observable
final class HarnessConnection: Identifiable {
  enum Status: Equatable {
    case connecting
    case online
    /// The stream dropped; trying again.
    case reconnecting(String)
    /// The harness refused the token: the Mac shared again with a new one.
    case unauthorized
    /// No harness answered there (another program, or an older FXMacroscope).
    case notHarness
    /// The harness speaks a protocol version this build doesn't know.
    case incompatible(Int)
    /// Not connected: the app is in the background, or the harness path is off.
    case suspended
  }

  /// Its `host`, `root` and `anonymous` change when a `hello` says otherwise, and its
  /// `notificationsOff` from Settings (`hostChanged` saves it).
  private(set) var pairing: Pairing
  private(set) var status: Status = .suspended
  /// The macrospace root, absolute, from the harness's `hello`; empty for an anonymous one.
  var root: String? { registry.root }
  /// Whether it's the "(no macrospace)" window's harness (fx-macroharness 0.14.0): its
  /// folders are listed by absolute location, with no root, mover or mail.
  var anonymous: Bool { folders.anonymous }
  /// Every microspace the window holds (an anonymous harness's folders, by absolute
  /// location; a macrospace's microspaces, relative to `root`, fx-macroharness 0.16.0's
  /// full walk), as its `microspaces` reply and then each `microspaces-changed` left them
  /// (`items`; nil until listed).
  let folders: HarnessFolderList
  /// The sessions of the harness, as its `list` and broadcasts left them, with the rules
  /// for the races between them (scopekit's `HarnessSessionRegistry`, code split D piece 7).
  /// What this keeps by session id on top (watches, screens, kept) stays here.
  let registry: HarnessSessionRegistry
  /// The harness's build, from its `hello`.
  var version: String? { registry.version }
  /// The session kinds it can start.
  var kinds: [String] { registry.kinds }
  /// Every session, of every kind, as the list and the broadcasts left it.
  var sessions: [HarnessSessionInfo] { registry.sessions }
  /// Each session's latest summary (fx-macroharness 0.7.0; none from an older harness).
  var summaries: [HarnessSessionID: HarnessSessionSummary] {
    var all: [HarnessSessionID: HarnessSessionSummary] = [:]
    for info in registry.sessions { all[info.session] = summary(info.session) }
    return all
  }
  /// The sessions with a `pause` or `label` of this phone's unanswered (`pause(_:)`).
  private(set) var pausesAsked: Set<HarnessSessionID> = []
  /// A terminal's paused label as its `labelled` reply said, until the harness's summary
  /// says it (the registry keeps only what the harness sent): the row shows it at once.
  private var labelled: [HarnessSessionID: Bool] = [:]
  /// When this phone saw each session start, or its status (state, activity, gate)
  /// change: the harness sends no time of its own, so this stands in for the Mac row's
  /// time since last output (`lastActive(_:)`). A session first seen in a list has none.
  var statusSeen: [HarnessSessionID: Date] { registry.statusSeen }
  /// This phone's client id on the open (or last) stream: a terminal's summary names its
  /// size's `controller` this way.
  private(set) var clientID: Int?
  /// Mail the harness can't post to an agent (fx-macroharness 0.8.0's `mail-waiting`), by
  /// microspace and conversation, until its `mail-cleared` (`waiting`).
  let mail = HarnessMailBoard()
  /// The agent sessions this phone watches: those on screen, and those kept (below).
  private(set) var watches: [HarnessSessionID: HarnessAgentWatch] = [:]
  /// The terminal sessions this phone watches.
  private(set) var terminals: [HarnessSessionID: HarnessTerminalWatch] = [:]
  /// The viewer sessions this phone watches: those on screen, and one it just opened
  /// whose screen is on its way.
  private(set) var viewers: [HarnessSessionID: HarnessViewerWatch] = [:]
  /// The editor sessions this phone watches: those on screen, and one it just opened
  /// whose screen is on its way.
  private(set) var editors: [HarnessSessionID: HarnessEditorWatch] = [:]
  /// The mover session this phone watches (the Macromail screen is open); at most the
  /// window's one, and never one the phone started.
  private(set) var movers: [HarnessSessionID: HarnessMoverWatch] = [:]
  /// The audit log the harness serves (its `audit` session, fx-microprotocol 5.16.0): the
  /// chain, the entries the Audit trail shows, and this iPhone's anchor with its alarms.
  /// Started for the whole connection, so the anchor is checked on every connection and the
  /// Audit trail row's badge (`unseen`) stays true; empty when the harness doesn't serve the
  /// kind (`servesAudit`).
  let audit: AuditSession
  /// Where the anchor is kept, and whether the kept one could be read.
  let auditAnchor: AuditAnchorFile
  /// The session the audit log is fed from; nil until it's started or joined.
  private(set) var auditWatch: HarnessAuditWatch?
  /// A `start` of the audit session is out.
  @ObservationIgnored private var startingAudit = false
  /// Why the harness refused the audit session, and the kinds its `hello` listed then: not
  /// asked for again until a new client or a `hello` with other kinds.
  private(set) var auditRefusal: (message: String, kinds: [String])?
  /// The phone's nanoagent entries owed the Macs (`NanoAgents.audit`'s outbox), sent to this
  /// harness when its chain carries `nanoSeq`; nil sends nothing (the demo, the tests). Set
  /// by `AppState` before the first connection.
  @ObservationIgnored var nanoAudit: NanoAuditOutbox?
  /// Sends this window the phone's place (`place`) once it says `hello`; nil sends nothing
  /// (the tests). Set by `AppState`.
  @ObservationIgnored weak var placeReporter: PlaceReporter?
  /// The place this window's agents are given now, as its `place-changed` last said (nil:
  /// none, or withdrawn); for Settings' "Agents see:".
  private(set) var agentsPlace: Place?
  /// A frame of them is out, unanswered.
  @ObservationIgnored private var nanoAuditInFlight = false
  /// The chain's `nanoSeq` last acknowledged to the outbox, since this attach: acknowledging
  /// ends a refusal's wait and a halved frame, so the same cursor is never acknowledged twice.
  @ObservationIgnored private var nanoAuditAcknowledged: Int?
  /// A try again is set for after a refusal's wait.
  @ObservationIgnored private var nanoAuditRetry: Task<Void, Never>?
  /// The resume queue the harness works through after FXMacroscope is relaunched (its
  /// `resume` session, fx-microprotocol 5.7.0): kept for the whole connection, as the Mac
  /// does, for the window list's strip. Empty (no strip) until a snapshot lists anything,
  /// and when the harness doesn't serve the kind (`servesResume`).
  let resumeQueue = ResumeQueue()
  /// The session the queue is fed from; nil until it's joined.
  private(set) var resumeWatch: HarnessResumeWatch?
  /// A `start` of the resume session is out.
  @ObservationIgnored private var startingResume = false
  /// Why the harness refused the resume session, and the kinds its `hello` listed then: not
  /// asked for again until a new client or a `hello` with other kinds.
  private(set) var resumeRefusal: (message: String, kinds: [String])?
  /// Every microspace's conversations, live or not, as the last `conversations` reply
  /// gave them (fx-macroharness 0.11.0; `items`, nil until one comes), and which are
  /// known deleted.
  let conversations: HarnessConversationList
  /// The account's usage limits (fx-microprotocol 1.79.0's `usage-limits`), newest per
  /// source, from any session's events here: kept across reconnects, since they're the
  /// account's, not the session's.
  let usageLimits = UsageLimitsBoard()
  /// The account's extra usage (fx-microprotocol's `usage-spend`; arch's
  /// `docs/2026-11-27-credit-balance-design.md`), newest per source, from the harness's own
  /// line or a session's event: kept across reconnects, as the limits are.
  let usageSpend = UsageSpendBoard()
  /// The pacer's state (scopekit 7.17.0's `Pacing`; arch's
  /// `docs/2026-11-28-pace-to-quota-design.md`): the last `pacing` event, replayed on attach;
  /// nil until one comes, so the Pacer row reads `—` and its menu is disabled. A new client
  /// clears it: the harness may be another one, and it replays its own.
  private(set) var pacing: Pacing?
  /// The Red Alert that is on in this hub, with the banner's wait state (scopekit's
  /// `RedAlertBanner`, item 093440): the last `red-alert` broadcast, nil when none is on.
  /// Replayed on attach; a new client clears it.
  private(set) var redAlertBanner: RedAlertBanner?
  /// Every Claude account's last figures and the emergency providers named (scopekit 7.20.0's
  /// `ClaudeAccounts`, the `claude-accounts` line; em-isos-1): a last value, replayed on
  /// attach; nil until one comes (an older harness never sends one). A new client clears it,
  /// as it does `pacing`.
  private(set) var claudeAccounts: ClaudeAccounts?
  /// Each microspace's scheduled prompts, the agents' reminders (scopekit 20.3.0's
  /// `ScheduledPromptBoard`, the `scheduled-prompts` line): the last list of each, keyed by
  /// `scheduleKey(_:)`, and by the owning agent's stamp for its reminder rows; an empty list
  /// clears it. A new client clears the board, as it does `pacing`: the harness resends its own.
  private(set) var scheduledPrompts = ScheduledPromptBoard()
  /// The order `claudeAccounts` came in, among every harness's lines (`claudeAccountsLines`):
  /// `AppState.claudeAccounts` takes the newest across the harnesses (152921). A count, not
  /// a time, so two lines never tie and a clock stepping back can't reorder them.
  private(set) var claudeAccountsOrder: Int?
  /// The `claude-accounts` lines taken so far, by every harness.
  private static var claudeAccountsLines = 0
  /// When each session last wrote output (`output-ticks`, item 131522): the rows' cogs spin
  /// on it. Asked for after each `hello` that offers it; a new client clears it, as it does
  /// `pacing`.
  private(set) var outputTicks = OutputTicks()
  /// When each session's open tool call was first seen (item 140832): the rows' cogs tick on
  /// it after a second. Fed by every summary; a new client clears it.
  private(set) var toolSeen = ToolSeen()
  /// How long a restart waits for the stopped session to be gone; tests shorten it.
  @ObservationIgnored var restartWait: Duration = .seconds(15)
  /// The sessions a `/restart` replaced (fx-macroharness 1.97.0's `replaced_by`), by the
  /// old id: their screens move to the new session instead of ending. Cleared when a new
  /// client's stream opens, whose ids may name other sessions.
  var handovers: [HarnessSessionID: HarnessSessionID] { registry.handovers }
  /// The agent screens a new client's check found under another session id, by the old id:
  /// FXMacroscope relaunched, and its resume queue brought the agent back as another
  /// session. Each screen moves to the new id as it does for a handover. An entry goes when
  /// its old id's watch is let go (`forgetWatch`: the screen moved or closed), since the old
  /// id usually names another agent then; all go when a new client's stream opens, as
  /// `handovers` do. A screen reads it through `relocation(of:)`.
  private(set) var relocations: [HarnessSessionID: HarnessSessionID] = [:]
  /// How long the screens waiting for their agents wait with no word from the Mac's resume
  /// queue (no snapshot) before they say it isn't running (`boundTheWait`); tests set less.
  @ObservationIgnored var awayPatience: Duration = .seconds(120)
  @ObservationIgnored private var awayBound: Task<Void, Never>?
  /// The agent (microspace and conversation) each watched agent session runs, as its
  /// summary last said while its id was confirmed: a new client finds it again by this,
  /// under whatever id it has now (`confirm`), never by the id alone.
  @ObservationIgnored private var followed: [HarnessSessionID: FollowedAgent] = [:]

  /// An agent as a relaunched harness still knows it: the title is the conversation's
  /// directory name, which a rename changes, so it's keyed on the stamp.
  struct FollowedAgent: Hashable, Sendable {
    let location: String
    let conversation: String
  }
  /// The last conversation deleted, for the list to say so briefly.
  private(set) var deletion: Deletion?

  /// A conversation MICA deleted in a running session, which ended with it.
  struct Deletion: Equatable, Identifiable {
    let id = UUID()
    let session: HarnessSessionID
    /// Its name, as its row showed it; nil when MICA hadn't said.
    let title: String?

    /// What the list says: "“Viewer work” was deleted."
    var text: String {
      title.map { "“\($0)” was deleted." } ?? "The agent was deleted."
    }
  }

  /// The list has said it: the notice goes.
  func clearDeletion(_ id: UUID) {
    if deletion?.id == id { deletion = nil }
  }
  /// The pairing's id, which never changes.
  nonisolated let id: UUID

  /// Called when the pairing changes (a `hello` names a different Mac or root than it
  /// kept, notifications turned on or off), so it's saved.
  @ObservationIgnored var hostChanged: (Pairing) -> Void = { _ in }
  /// This phone's push token and whether this harness should push to it
  /// (`HarnessConnection+Push`): sent each time the stream opens, and when it changes.
  @ObservationIgnored var push: PushRegistration?
  /// The session whose screen is open with the app in front, for `focus`.
  @ObservationIgnored var focusWanted: HarnessSessionID?
  /// The push and focus requests, one after another, so a later one never overtakes.
  @ObservationIgnored var pushChain: Task<Void, Never>?
  /// Whether a `list` reply has come since the stream last opened: a tap waits for it.
  var listedSinceOpen: Bool { registry.listedSinceOpen }
  /// When the roll-ups' wait for the list began (roll-up looks isos-2, 074106): `connect()`,
  /// then each time the stream opens. They show Starting for `NavRollUp.listWait` from it.
  private(set) var connectingSince: Date?
  /// Bumped when the list wait runs out, so the rows that read `unlisted()` redraw as Unknown.
  private var listWaitEnded = 0
  @ObservationIgnored private var listWaitTimer: Task<Void, Never>?
  @ObservationIgnored let transport: HTTPHarnessTransport
  @ObservationIgnored let client: HarnessClient
  @ObservationIgnored private let sink: Sink
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  /// How many screens show each agent session (a screen covered by the switcher, say,
  /// disappears and comes back).
  @ObservationIgnored private var onScreen: [HarnessSessionID: Int] = [:]
  /// How many screens show each viewer session.
  @ObservationIgnored private var viewersOnScreen: [HarnessSessionID: Int] = [:]
  /// How many screens show each editor session.
  @ObservationIgnored private var editorsOnScreen: [HarnessSessionID: Int] = [:]
  /// How many screens show each mover session.
  @ObservationIgnored private var moversOnScreen: [HarnessSessionID: Int] = [:]
  /// The agent sessions kept after their screen closed, with when it closed: still
  /// attached and live, so going back shows them at once with no replay. At most
  /// `keptSessions`, each for `keptFor`; beyond that they're detached.
  @ObservationIgnored private(set) var kept: [HarnessSessionID: Date] = [:]
  /// The clock the keeping is timed by; tests set their own.
  @ObservationIgnored var now: () -> Date = Date.init
  /// The stream lines this client has taken in (all but `client` and `hello`), from its
  /// first stream on, across resumes; 0 again for a new client id. A reopened stream
  /// sends it (`received`), and fx-macroharness 0.12.0 resends from there, with no
  /// replay. Counted here as each line is handled, so a line read but never handled (the
  /// app suspended with it waiting) isn't counted, and comes again.
  @ObservationIgnored private(set) var received = 0

  /// A resumed stream's resend (every line since `received`, in one burst), held until
  /// it's whole and then taken in one turn (`takeResend`), so the screens don't replay
  /// each move (item 121609); nil when nothing is held.
  @ObservationIgnored private var resend: [Inbound]?
  /// The held resend is a `caught_up` `replay`'s: the mail marks go as it's taken, in the
  /// same turn as its standing `mail-waiting` lines, so they don't blink (item 102717).
  @ObservationIgnored private var mailResetDue = false
  @ObservationIgnored private var resendTimer: Task<Void, Never>?
  @ObservationIgnored private var resendLast = ContinuousClock.now
  /// The quiet gap that says the resend is whole, and the longest it's held.
  @ObservationIgnored var resendQuiet: Duration = .milliseconds(150)
  @ObservationIgnored var resendCap: Duration = .seconds(2)

  /// A new client's attaches wait for its first `list` reply, so no watch is attached by
  /// an id that names another session now.
  @ObservationIgnored private var attachesHeld = false

  static let keptSessions = 5
  static let keptFor: TimeInterval = 15 * 60

  /// `auditDirectory`: where the audit anchors are kept (nil keeps none).
  init(
    pairing: Pairing, token: String, session: URLSession = .shared,
    auditDirectory: URL? = AuditAnchorFile.defaultDirectory
  ) {
    self.pairing = pairing
    id = pairing.id
    let anchorFile = AuditAnchorFile(directory: auditDirectory, pairing: pairing.id)
    auditAnchor = anchorFile
    audit = AuditSession(anchor: anchorFile.load(), anchorChanged: { anchorFile.save($0) })
    let transport = HTTPHarnessTransport(baseURL: pairing.baseURL, token: token, session: session)
    self.transport = transport
    let sink = Sink()
    self.sink = sink
    let client = HarnessClient(transport: transport) { sink.yield(.message($0)) }
    self.client = client
    registry = HarnessSessionRegistry { client }
    folders = HarnessFolderList { client }
    conversations = HarnessConversationList { client }
    registry.now = { [weak self] in self?.now() ?? Date() }
    client.onNavTree = { [weak self] nav in
      guard case .level(let level) = nav, level.missing else { return }
      let key = level.key
      Task { @MainActor in self?.levelGone(key) }
    }
  }

  /// The navigation tree as the harness sends it (`nav-root`, `nav-microspace` and, for the
  /// rows opened, `nav-level`; scopekit's `NavTreeStore`): the client's, copied after each
  /// such message so the list redraws (isos-5).
  private(set) var navTree = NavTreeStore()

  /// The outline's sections (`NavSections`), when the harness offers the tree and has sent
  /// it; nil lists as before (an older harness).
  var outline: NavSections? {
    guard client.offers(feature: HarnessFeature.navTree), !navTree.isEmpty else { return nil }
    if let cached = outlineCache, cached.version == navTree.version { return cached.sections }
    let sections = NavSections(navTree)
    outlineCache = (navTree.version, sections)
    return sections
  }

  /// The sections worked out for the tree's `version`: once per tree, not once per row.
  @ObservationIgnored private var outlineCache: (version: Int, sections: NavSections)?

  /// Takes the client's tree, when it differs from the one held.
  func navTreeChanged() {
    let tree = client.navTree
    if tree != navTree { navTree = tree }
  }

  // MARK: The file tree's levels (isos-6)

  /// The rows the user has opened (their keys): a microspace's own row while its tree shows, and
  /// each folder unfolded. The client keeps its own copy, and sends it again after a new
  /// `hello`.
  private(set) var openLevels: Set<String> = []

  /// The open rows a file tree holds (a microspace's while its tree shows, a folder unfolded in
  /// it), so Back popping a level screen of the same key leaves them open (145158).
  @ObservationIgnored private var treeLevels: Set<String> = []

  /// Whether the hub has been told to send hidden rows (`nav-hidden`); nil before it is told.
  @ObservationIgnored private var showsHidden: Bool?

  /// Whether the harness sends levels (`nav-levels`): without it there is no file tree.
  var canOpenLevels: Bool { client.canOpenLevels }

  /// Opens the microspace at `location`'s rows while its tree is `shown` (`ensureLevel`), and
  /// closes them, with every folder open below, when it isn't (folded, or a view without the
  /// tree). Leaving the screen closes nothing: the folders the user opened stay open for his
  /// return.
  func showLevel(microspace location: String, shown: Bool, showsHidden show: Bool) {
    if shown {
      ensureLevel(microspace: location, showsHidden: show)
    } else if let key = outline?.microspaceKeys[location], openLevels.contains(key) {
      close(key)
    }
  }

  /// The microspace at `location`'s rows, opened as its tree shows (at All Files), and
  /// hidden ones asked for or not (the window's Show Hidden Files); nothing when it's
  /// open and the choice stands.
  func ensureLevel(microspace location: String, showsHidden show: Bool) {
    guard canOpenLevels, let key = outline?.microspaceKeys[location] else { return }
    if showsHidden != show {
      showsHidden = show
      client.showHidden(show)
    }
    treeLevels.insert(key)
    guard !openLevels.contains(key) else { return }
    openLevels.insert(key)
    client.openLevels([key])
  }

  /// Unfolds a closed folder (`nav-open`), or folds an open one with every folder open below
  /// it (`nav-close`, which forgets their levels).
  func toggleLevel(_ key: String) {
    if openLevels.contains(key) {
      close(key)
    } else {
      treeLevels.insert(key)
      openLevels.insert(key)
      client.openLevels([key])
    }
  }

  /// Closes the row `key` and every row open below it (`nav-close`, which forgets their
  /// levels).
  private func close(_ key: String) {
    let keys = NavFileTree.openKeys(navTree, under: key, open: openLevels)
    openLevels.subtract(keys)
    treeLevels.subtract(keys)
    client.closeLevels(keys)
    navTreeChanged()
  }

  /// A level that came back `missing` (its folder is gone): the client and its store have
  /// forgotten it already, so the key leaves the open rows too.
  func levelGone(_ key: String) {
    openLevels.remove(key)
    treeLevels.remove(key)
  }

  /// The file tree's rows under the microspace at `location`; none until its level is open.
  func fileTreeRows(microspace location: String) -> [NavFileTree.Row] {
    guard canOpenLevels, let key = outline?.microspaceKeys[location], openLevels.contains(key)
    else { return [] }
    return NavFileTree.rows(navTree, microspace: key, open: openLevels)
  }

  /// A level screen's rows: the entries of the row `key` (a microspace's, or one of its folders'),
  /// one level, none until `openLevel` has sent its `nav-open` and `nav-level` has answered.
  func fileTreeLevel(key: String, path: String) -> [NavFileTree.Row] {
    guard canOpenLevels else { return [] }
    return NavFileTree.level(navTree, key: key, path: path)
  }

  /// The row key of the microspace at `location`, once the outline has it.
  func levelKey(microspace location: String) -> String? {
    outline?.microspaceKeys[location]
  }

  /// The row key a level screen opens: its own, else the microspace's, else the folder's found
  /// by walking its path down from the microspace through the levels loaded so far (a level
  /// built from an item's place has no key). Nil until every level above it has loaded, and for
  /// an agent's screen, which opens no level (070313).
  func levelKey(for level: HarnessLevelRef) -> String? {
    guard level.agent == nil else { return nil }
    if let key = level.key { return key }
    guard var key = levelKey(microspace: level.location) else { return nil }
    for name in level.path.split(separator: "/").map(String.init) {
      guard
        let child = navTree.children(of: key).first(where: {
          $0.label == name && ($0.kind == .directory || $0.kind == .folder || $0.kind == .microspace)
        })
      else { return nil }
      key = child.key
    }
    return key
  }

  /// Opens the row `key`'s level for a level screen (`nav-open`); nothing when it is open.
  func openLevel(_ key: String, showsHidden show: Bool) {
    guard canOpenLevels else { return }
    if showsHidden != show {
      showsHidden = show
      client.showHidden(show)
    }
    guard !openLevels.contains(key) else { return }
    openLevels.insert(key)
    client.openLevels([key])
  }

  /// Closes a level screen's row as Back pops the screen (`nav-close`, with every row open
  /// below it); nothing when it isn't open, or a file tree holds it (145158).
  func closeLevel(_ key: String) {
    guard openLevels.contains(key), !treeLevels.contains(key) else { return }
    close(key)
  }

  /// Turns this harness's notifications on or off (Settings): saved with the pairing.
  func setNotificationsOff(_ off: Bool) {
    guard pairing.notificationsOff ?? false != off else { return }
    pairing.notificationsOff = off ? true : nil
    hostChanged(pairing)
  }

  /// The macrospace's name: its root folder's, else the Mac's; "(no macrospace)" for an
  /// anonymous harness, as on the Mac.
  var name: String {
    if anonymous { return Self.anonymousName }
    return root.map { URL(fileURLWithPath: $0).lastPathComponent } ?? pairing.shortName
  }

  static let anonymousName = "(no macrospace)"

  /// The macrospace's window colour, from the last `hello` heard (kept with the pairing):
  /// the swatch beside its name and its screen's band; nil draws neither.
  var windowColor: WindowColor? { pairing.windowColor }

  /// The agents' colours from the last `hello` heard, by agent start stamp (072443): empty
  /// when none is pinned and the default the hash. Not kept with the pairing: the next `hello` says them again.
  private(set) var agentColors = AgentColors.Table()

  /// The colour name of the agent whose conversation is `conversation` (091521): its pin from
  /// the last `hello`, else the default (`none`: no colour; `auto`: the hash of its start
  /// stamp); nil with no conversation known.
  func agentColor(conversation: String?) -> WindowColor.Name? {
    AgentColors.name(conversation: conversation, table: agentColors)
  }

  /// The folder at `location` in an anonymous harness's list.
  func folder(at location: String) -> HarnessMicrospace? {
    folders.items?.first { $0.location == location }
  }

  /// Whether the harness can start an editor session (its `hello` lists the kind): an
  /// older hub's file rows stay greyed out, "Open on the Mac".
  var offersEditors: Bool { registry.offersEditors }

  /// The viewer sessions.
  var viewerSessions: [HarnessSessionInfo] {
    sessions.filter { $0.kind == HarnessKinds.viewer }
  }

  /// The agent sessions, by location then id.
  var agentSessions: [HarnessSessionInfo] {
    sessions.filter { $0.kind == HarnessKinds.agent }
      .sorted { ($0.location, Self.order($0.session)) < ($1.location, Self.order($1.session)) }
  }

  /// `s12` sorts after `s9`.
  nonisolated static func order(_ id: HarnessSessionID) -> Int { Int(id.dropFirst()) ?? 0 }

  /// The agent sessions asking for the user, the oldest ask first (when this phone saw the
  /// status change; unknown ones, then by id). The same sessions `attentionCount` counts,
  /// whatever tab or folding the list is in.
  var asking: [HarnessSessionInfo] {
    agentSessions.filter { summary($0.session)?.needsAttention == true }.sorted {
      let (a, b) = (statusSeen[$0.session] ?? .distantPast, statusSeen[$1.session] ?? .distantPast)
      return a != b ? a < b : Self.order($0.session) < Self.order($1.session)
    }
  }

  /// A session's latest summary, if the harness gave one.
  func summary(_ session: HarnessSessionID) -> HarnessSessionSummary? {
    guard var summary = registry.summary(session) else { return nil }
    if let paused = labelled[session] { summary.paused = paused }
    return summary
  }

  /// When a session was last active, for its row's time: the later of when this phone
  /// saw its status change (`statusSeen`) and when its conversation was last worked on
  /// (the `conversations` list's `last_active`); nil when neither is known.
  func lastActive(_ session: HarnessSessionID) -> Date? {
    let disk = summary(session)?.conversation.flatMap { conversations.lastActive(stamp: $0) }
    return [statusSeen[session], disk].compactMap { $0 }.max()
  }

  /// A session's last output tick, its row's cog's kick (item 131522); nil under the UI
  /// tests, so a cog never spins there.
  func lastKick(_ session: HarnessSessionID) -> Double? {
    DemoScenario.uiTesting ? nil : outputTicks.lastKick(session)
  }

  /// A shell's worker's last output tick, its cog's kick (isos-1); nil under the UI tests.
  func lastWorkerKick(_ worker: String) -> Double? {
    DemoScenario.uiTesting ? nil : outputTicks.lastWorkerKick(worker)
  }

  /// When a session's open tool call was first seen, for its row's cog's tick (item 140832);
  /// nil when none is open, and under the UI tests, so a cog never ticks there.
  func toolSince(_ session: HarnessSessionID) -> Double? {
    DemoScenario.uiTesting ? nil : toolSeen.toolSince(session)
  }

  /// What waits on the user, for the badge and the haptic: agent sessions waiting for an
  /// answer or an approval, the ones a tap opens. Mail marks don't count (145024). 0 while
  /// not connected, since it may be stale.
  var attentionCount: Int {
    guard status.isOnline else { return 0 }
    return agentSessions.filter { summary($0.session)?.needsAttention == true }.count
  }

  /// The conversations no session runs, newest first within each microspace: those the
  /// list gave with no `session`, less any a live agent's summary names since (the list
  /// has no broadcast, so it can be behind).
  var inactiveConversations: [HarnessConversation] {
    conversations.inactive(
      excluding: Set(agentSessions.compactMap { summary($0.session)?.conversation }))
  }

  // MARK: Connecting

  /// A roll-up's state while the harness hasn't listed its agents since the stream opened
  /// (roll-up looks isos-2, 074106; scopekit's `NavRollUp.unlisted`, the Mac's rule): Starting
  /// for `NavRollUp.listWait` from `connectingSince`, then Unknown; Unknown at once while the
  /// stream is down (dropped, refused or suspended); nil once listed.
  func unlisted(now: Date = Date()) -> NavState? {
    _ = listWaitEnded  // read, so a row redraws when the wait runs out
    return NavRollUp.unlisted(
      listed: status.isOnline && listedSinceOpen, connectingSince: connectingSince,
      failed: !(status.isOnline || status == .connecting), now: now)
  }

  /// Starts the list wait afresh from now, and the timer that redraws the rows when it ends.
  private func startListWait() {
    connectingSince = Date()
    listWaitTimer?.cancel()
    listWaitTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(NavRollUp.listWait + 0.1))
      guard !Task.isCancelled, let self else { return }
      self.listWaitEnded += 1
    }
  }

  /// Opens the stream, unless it's open already or the harness refused it for good.
  func connect() {
    guard tasks.isEmpty else { return }
    switch status {
    case .unauthorized, .notHarness, .incompatible: return
    default: break
    }
    status = .connecting
    startListWait()
    startReachChecks()
    let (stream, continuation) = AsyncStream.makeStream(of: Inbound.self)
    sink.set(continuation)
    let transport = transport
    let client = client
    let sink = sink
    tasks = [
      Task {
        // The count waits for every line before it to be handled: a barrier in the sink.
        await transport.run(received: { await sink.barrier() }) { event in
          if case .line(let line) = event {
            if let hello = HarnessHelloInfo(line: line) {
              if let host = hello.host { sink.yield(.host(HarnessHost(id: host.id, name: host.name))) }
              sink.yield(.anonymous(hello.anonymous))
            }
            if let colors = AgentColors.decode(line: line) { sink.yield(.agentColors(colors)) }
            client.receive(line: line)  // delivers through the sink, in order
            if HarnessStreamLine.countsTowardsResume(line) { sink.yield(.counted) }
          } else {
            sink.yield(.stream(event))
          }
        }
      },
      Task { [weak self] in
        for await item in stream { self?.handle(item) }
      },
    ]
  }

  /// Drops the stream without leaving (the app went to the background): the harness keeps
  /// this phone's sessions for its grace period.
  func suspend() {
    clearFocusForSuspend()
    for task in tasks { task.cancel() }
    tasks = []
    sink.set(nil)
    stopReachChecks()
    reach = .unknown
    // Time in the background isn't the queue's silence: the next new client bounds it again.
    awayBound?.cancel()
    awayBound = nil
    nanoAuditRetry?.cancel()
    nanoAuditRetry = nil
    // A held resend was never counted, so the harness sends it again next time.
    resend = nil
    mailResetDue = false
    resendTimer?.cancel()
    resendTimer = nil
    switch status {
    case .unauthorized, .notHarness, .incompatible: break
    default: status = .suspended
    }
  }

  /// Tries the stream again now, rather than at its next backoff (up to 15 s) or after a
  /// dead attempt's timeout (45 s): The user's Retry, or the Mac found on the link again.
  /// Nothing while online, suspended (the app in the background) or refused for good.
  func retryNow() {
    switch status {
    case .connecting, .reconnecting: break
    default: return
    }
    let known = reach  // what's known of the link stays on show until a check says more
    suspend()
    connect()
    reach = known
  }

  // MARK: Reaching the Mac

  /// Whether the Mac answers on the link at all, checked while the stream isn't open
  /// (arch → isos 20261121083341): with Tailscale off the stream's request just hangs
  /// until its 45 s timeout, and `NWPathMonitor` sees the phone's own network still up.
  enum Reach: Equatable {
    /// Not checked since the stream last opened or the app came back.
    case unknown
    /// Something answered at the link's address.
    case reachable
    /// Nothing did within `HTTPHarnessTransport.reachTimeout`, or the Mac refused: why.
    case unreachable(HTTPHarnessTransport.Unreached)
  }

  private(set) var reach: Reach = .unknown
  @ObservationIgnored private var reachTask: Task<Void, Never>?
  /// How long after the stream starts trying (or drops) the first check goes: an open
  /// that works is quicker, and then no check is needed. Tests shorten it.
  @ObservationIgnored var reachPause: Duration = .seconds(1)
  /// Between checks while the Mac stays unreachable, so its coming back is seen within
  /// about this long (plus the check's own `reachTimeout`).
  @ObservationIgnored var reachEvery: Duration = .seconds(5)

  /// Starts checking the link, unless it's being checked.
  private func startReachChecks() {
    guard reachTask == nil else { return }
    let transport = transport
    let (pause, every) = (reachPause, reachEvery)
    reachTask = Task { [weak self] in
      try? await Task.sleep(for: pause)
      while !Task.isCancelled {
        let why = await transport.reach()
        guard !Task.isCancelled, let self else { return }
        self.reached(why)
        try? await Task.sleep(for: every)
      }
    }
  }

  private func stopReachChecks() {
    reachTask?.cancel()
    reachTask = nil
  }

  /// A check's answer: nil, something answered; else why not.
  private func reached(_ why: HTTPHarnessTransport.Unreached?) {
    guard !status.isOnline else { return }
    let new: Reach = why.map { .unreachable($0) } ?? .reachable
    guard new != reach else { return }
    let was = reach
    reach = new
    switch new {
    case .unreachable(let why): log("Mac unreachable: \(why.detail)")
    default: log("Mac reachable")
    }
    // Back on the link (Tailscale turned on) while the stream waits out its backoff or
    // a dead attempt: try it now.
    if new == .reachable, case .unreachable = was { retryNow() }
  }

  /// What the agent screen and a notification's tap say while the stream isn't open; nil
  /// while it is. The Mac found unreachable says so in the user's terms ("is Tailscale on?").
  var offlineWords: String? {
    switch status {
    case .online: return nil
    case .connecting, .reconnecting, .suspended:
      if case .unreachable(let why) = reach {
        return Self.unreachableWords(why, host: pairing.hostName)
      }
      return status.explanation
    case .unauthorized, .notHarness, .incompatible:
      return status.explanation
    }
  }

  /// The words for a failed reach check (isos/reviewer, 20261121084930). No route: "Can't
  /// reach the Mac: is Tailscale on?" for a link over Tailscale (a `.ts.net` name, or an
  /// address in its 100.64.0.0/10 range), else the Mac's own network. A refused connection
  /// means the Mac is on the link but nothing listens, so it never asks about Tailscale.
  nonisolated static func unreachableWords(
    _ why: HTTPHarnessTransport.Unreached, host: String
  ) -> String {
    switch why.kind {
    case .noRoute:
      return isTailscale(host)
        ? "Can't reach the Mac: is Tailscale on?"
        : "Can't reach the Mac: is it awake, and is the phone on its network?"
    case .notListening, .other:
      return why.detail
    }
  }

  nonisolated static func isTailscale(_ host: String) -> Bool {
    let host = host.lowercased()
    if host.hasSuffix(".ts.net") || host.hasSuffix(".ts.net.") { return true }
    let parts = host.split(separator: ".").compactMap { Int($0) }
    guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
    return parts[0] == 100 && (64...127).contains(parts[1])
  }

  /// A line in the connection log, under the window's name.
  func log(_ line: String) {
    ConnectionLog.record("\(name) \(line)")
  }

  /// Leaves the harness for good (the pairing is forgotten): every session watched only by
  /// this phone ends now, not after the grace period.
  func leave() async {
    suspend()
    await transport.leave()
    client.transportClosed()
  }

  // MARK: The stream

  enum Inbound: Sendable {
    case stream(HTTPHarnessTransport.StreamEvent)
    case message(HarnessMessage)
    /// The Mac the `hello` that follows names.
    case host(HarnessHost)
    /// Whether the `hello` that follows is an anonymous harness's.
    case anonymous(Bool)
    /// The agents' colours the `hello` that follows names (an empty table: none pinned, the hash).
    case agentColors(AgentColors.Table)
    /// The line before it counts towards `received`.
    case counted
    /// The stream is about to reopen: everything before this has been handled, so
    /// `received` is the count to resume from.
    case barrier(CountBarrier)
  }

  /// One thing from the stream, in order.
  func handle(_ item: Inbound) {
    if resend != nil {
      switch item {
      case .stream, .barrier:
        // A drop, a refusal, a new open or a reopen's count: the held lines go first. That
        // stream is gone, so it asks nothing more; the next open asks afresh.
        takeResend(asking: false)
      default:
        // Every line is held, its count too, so `received` counts only lines applied.
        resend?.append(item)
        resendLast = .now
        return
      }
    }
    switch item {
    case .stream(.opened(let client, let resumed, let caughtUp)):
      status = .online
      startListWait()
      stopReachChecks()
      reach = .reachable
      log("stream opened, client \(client)\(resumed ? ", resumed" : ", new")\(caughtUp.map { ", caught up: \($0)" } ?? "")")
      clientID = client
      // A dropped transport took the focus with it; the token goes every time (an
      // anonymous harness keeps tokens only while it runs).
      pushStreamOpened()
      if !resumed {
        received = 0  // a new client counts afresh
      }
      // A new client is sent every standing `mail-waiting` after its hello; a resumed one
      // is sent them again only after a `caught_up` `replay`, which may have missed a
      // `mail-cleared`: so the marks it had go (isos-9, item 100944; the word from scopekit
      // 25.2.0, item 102717), as its held resend is taken (`mailResetDue`). A `queued` one
      // missed nothing.
      if !resumed { mail.reset() }
      mailResetDue = resumed && caughtUp == .replay
      // Another harness's ids, maybe: the next check moves the screens anew.
      if !resumed { relocations = [:] }
      // Its first list bounds the wait afresh; a timer from before the drop says nothing.
      if !resumed { awayBound?.cancel(); awayBound = nil }
      // A new client watches nothing: after a long drop the harness let the phone's
      // sessions go, or it's another harness (FXMacroscope relaunched) whose ids name
      // other sessions. So the first `list` reply is checked against what the phone holds
      // (`confirm`), and only then do the screens showing a session attach again; a kept
      // one keeps its transcript and attaches when it's next opened. A resumed client
      // gets its catch-up unasked; a watch opened before the stream was up attaches now.
      if resumed {
        prune()
        if !attachesHeld { attachOpen() }
        if !attachesHeld { boundTheWait() }  // the suspend stopped the clock: wait afresh
      } else {
        for watch in watches.values { watch.lostAttachment() }
        for watch in terminals.values { watch.lostAttachment() }
        for watch in viewers.values { watch.lostAttachment() }
        for watch in editors.values { watch.lostAttachment() }
        for watch in movers.values { watch.lostAttachment() }
        // The harness may be another one: the first snapshot of the session started again
        // (after the first `list` reply) fills the audit log.
        auditWatch?.lostAttachment()
        auditRefusal = nil
        nanoAuditInFlight = false
        nanoAuditAcknowledged = nil
        nanoAuditRetry?.cancel()
        nanoAuditRetry = nil
        audit.reset()
        resumeWatch?.lostAttachment()
        resumeRefusal = nil
        resumeQueue.reset()
        pacing = nil
        redAlertBanner = nil
        claudeAccounts = nil
        if scheduledPrompts != ScheduledPromptBoard() { scheduledPrompts = ScheduledPromptBoard() }
        claudeAccountsOrder = nil
        outputTicks = OutputTicks()
        changeToolSeen { $0 = ToolSeen() }
        prune()
        attachesHeld = true
      }
      // A resumed stream resends every line since the count in one burst: it's held and
      // taken in one turn, and the requests wait for it (their replies are newer).
      if resumed { holdResend() } else { askAfterOpen(resumed: false) }
    case .stream(.dropped(let why)):
      if status != .reconnecting(why) { log("stream dropped: \(why)") }
      status = .reconnecting(why)
      startReachChecks()
    case .stream(.refused(let refusal)):
      status = refusal == .unauthorized ? .unauthorized : .notHarness
      suspend()
    case .stream(.line):
      break  // lines go through the client
    case .message(let message):
      handle(message)
    case .host(let host):
      guard pairing.host != host else { return }
      pairing.host = host
      hostChanged(pairing)
    case .anonymous(let anonymous):
      // The other kind of window's list would be the wrong kind of location.
      folders.setAnonymous(anonymous)
    case .agentColors(let colors):
      if agentColors != colors { agentColors = colors }
    case .counted:
      received += 1
    case .barrier(let barrier):
      barrier.resume(received)
    }
  }

  /// The registry's `list` is in flight from now, so the broadcasts that follow on the
  /// stream are kept against its reply; a new client's first reply is checked. And a
  /// screen that asked for the conversations before the stream was up got no answer.
  private func askAfterOpen(resumed: Bool) {
    let listing = registry.streamOpened(resumed: resumed)
    Task { listed(await listing.value) }
    Task { await conversations.refresh() }
  }

  /// Starts holding a resumed stream's resend, until a quiet gap (`resendQuiet`) or the
  /// cap (`resendCap`) from the open.
  private func holdResend() {
    resend = []
    let opened = ContinuousClock.now
    resendLast = opened
    resendTimer?.cancel()
    resendTimer = Task { [weak self] in
      while let self, self.resend != nil, !Task.isCancelled {
        let due = min(self.resendLast + self.resendQuiet, opened + self.resendCap)
        if ContinuousClock.now >= due {
          self.takeResend()
          return
        }
        try? await Task.sleep(until: due, clock: .continuous)
      }
    }
  }

  /// Applies the held resend in one turn, with no animation, then (`asking`) sends the
  /// requests the open put off. Nothing when nothing is held. A `replay`'s mail marks go
  /// first, in the same turn (`mailResetDue`), and its standing `mail-waiting` lines put
  /// back the ones still true; a drop that cuts the hold short still clears them.
  func takeResend(asking: Bool = true) {
    guard let held = resend else { return }
    resend = nil
    resendTimer?.cancel()
    resendTimer = nil
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      if mailResetDue {
        mail.reset()
        mailResetDue = false
      }
      for item in held { handle(item) }
    }
    if asking { askAfterOpen(resumed: true) }
  }

  private func handle(_ message: HarnessMessage) {
    switch message {
    case .hello(let protocolVersion, _, _, let root, _):
      // Its `client` is the same id the stream's `client` line gave first (`clientID`).
      guard HarnessClient.speaks(message) else {
        status = .incompatible(protocolVersion)
        suspend()
        return
      }
      registry.receive(message)
      // Kept with the pairing, so a notification's tap finds this harness before it
      // answers next launch.
      // Its features too, for a notification's action in the background (`dismiss`).
      let features = client.helloInfo.map { $0.features.sorted() }
      // Its window colour too, for the switcher before it answers next launch; a hello
      // without one (an older hub, or none set) clears it.
      let color = client.helloInfo.map(\.color)
      let colorChanged = color.map { $0 != pairing.color } ?? false
      if pairing.root != root || pairing.anonymous != anonymous
        || (features != nil && pairing.features != features) || colorChanged
      {
        pairing.root = root
        pairing.anonymous = anonymous
        if let features { pairing.features = features }
        if let color { pairing.color = color }
        hostChanged(pairing)
      }
      // Its microspaces are the window's whole tree: listed now, then kept by the
      // broadcast (a macrospace's harness sends it from fx-macroharness 0.16.0).
      Task { await folders.refresh() }
      // The place goes at once on connecting, when the hub takes it.
      placeReporter?.connected(self)
      // The rows' spin (item 131522): the ask lasts as long as the client's id, so each
      // `hello` asks again. A lost answer only loses the spin.
      if client.canWatchOutputTicks { Task { _ = await client.watchOutputTicks() } }
    case .outputTicks(let sessions, let workers):
      // Shells tick by their worker id (scopekit 12.0.0), known from the summaries' shells;
      // only shells are workers (wk-isos-1).
      let knownWorkers = WorkerPresentation.knownWorkers(summaries.values)
      outputTicks.receive(
        sessions, at: Date.now.timeIntervalSinceReferenceDate,
        known: Set(registry.sessions.map(\.session)), workers: workers,
        knownWorkers: knownWorkers)
    case .placeChanged(let place, _):
      agentsPlace = place
    case .sessionStarted, .sessionUpdated, .sessionEnding, .sessionEnded:
      if let event = registry.receive(message) { react(to: event) }
    case .mailWaiting, .mailCleared:
      mail.receive(message)
      // An off row's state follows its mail (Held, or Held with mail): list again
      // (isos-2, agent states design).
      conversations.changed()
    case .usageLimits(let payload):
      // The account's figures, sent once after `hello` and on each newer set, to every
      // connected client: the gauge fills before any session has spoken.
      keep(payload)
    case .usageSpend(let spend):
      // The same, for the extra usage: sent after `hello` and on each newer set.
      usageSpend.keep(spend)
    case .pacing(let state):
      // The pacer's whole state, a last value: sent after `hello` and on each change.
      pacing = state
    case .redAlert(let alert):
      // The broadcast is a last value: none means the alert ended. The same alert again
      // (a replay, a changed `held`) keeps a button's wait; the end clears it.
      redAlertBanner = Self.banner(after: alert, was: redAlertBanner)
    case .claudeAccounts(let payload):
      // Every account's figures, a last value too; a line that doesn't decode keeps the last.
      if let accounts = ClaudeAccounts(line: payload) {
        claudeAccounts = accounts
        Self.claudeAccountsLines += 1
        claudeAccountsOrder = Self.claudeAccountsLines
      }
    case .scheduledPrompts(let microspace, let prompts):
      // A microspace's whole list, a last value: stored only when it changed, so a repeat
      // redraws nothing.
      var board = scheduledPrompts
      board.apply(microspace: Self.scheduleKey(microspace), prompts: prompts)
      if board != scheduledPrompts { scheduledPrompts = board }
    case .event(let session, _), .diagnostic(let session, _), .gateResolved(let session, _):
      if case .event(_, let payload) = message { keep(payload) }
      if let watch = watching(session) {
        watch.receive(message)
        // A new queue may have done with the agents screens wait for.
        if session == resumeWatch?.session { settleAway() }
      } else {
        registry.hold(message, for: session)  // while a start is out: it may be that session's
      }
    case .attached(nil, let session, _, _):
      // A resumed stream re-attaches each session it watches, with its catch-up.
      watching(session)?.attached()
    case .microspacesChanged:
      folders.receive(message)
    case .unknown(let type) where type.hasPrefix("nav-"):
      // `nav-root`, `nav-microspace` or `nav-level`: the client has taken it already.
      navTreeChanged()
    default:
      break
    }
  }

  /// Changes `toolSeen` on a copy, and stores it only when it changed: a store notifies every
  /// working cog that reads it, so a summary that leaves it as it was redraws none
  /// (isos/reviewer-2, 20261130002133).
  private func changeToolSeen(_ change: (inout ToolSeen) -> Void) {
    var seen = toolSeen
    change(&seen)
    if seen != toolSeen { toolSeen = seen }
  }

  /// What a session message did to the registry, for what this keeps by session id.
  private func react(to event: HarnessSessionEvent) {
    switch event {
    case .hello:
      break
    case .started(let info):
      if let summary = info.summary { summaryChanged(info.session, summary) }
      // A session just started is nobody's ended or unwatchable one.
      renew(info.session, kind: info.kind, conversation: info.summary?.conversation)
      cameBack(info.session)
    case .updated(let session, let summary, let conversationBefore):
      summaryChanged(session, summary)
      // An agent's conversation is known from its first `conversation-changed`.
      cameBack(session)
      // The list has no broadcast: a session that moved to another conversation (a
      // `/switch-convo`, a new one) left the last one inactive.
      conversations.sessionUpdated(conversationBefore: conversationBefore, now: summary.conversation)
    case .ending(let session, let reason, let before, _):
      // `session-ending` doesn't know how it will end; `session-ended` says.
      left(session, reason: reason, before: before, exit: nil)
    case .ended(let session, let reason, let code, let before, _):
      left(session, reason: reason, before: before, exit: HarnessExit(code: code))
      conversations.sessionEnded()
    }
  }

  /// A session's new summary, which the harness's replaces this phone's own edit of.
  private func summaryChanged(_ session: HarnessSessionID, _ summary: HarnessSessionSummary) {
    labelled[session] = nil
    changeToolSeen {
      $0.saw(session, open: summary.tool, at: Date.now.timeIntervalSinceReferenceDate)
    }
    // Until a new client's first `list` reply, the id may name another agent: the reply's
    // check passes the summaries on (`listed`).
    if let watch = watches[session], watch.away == nil, !attachesHeld {
      watch.summaryChanged(summary)
      noteFollowed(session)
    }
    viewers[session]?.summaryChanged(summary)
    editors[session]?.summaryChanged(summary)
  }

  /// A session ended (or is ending): what this phone kept for it goes. A `/restart` that
  /// relaunched is a handover (`handovers`): the screen moves to the new session, so the
  /// old one's watch is never told it ended. Without a `replaced_by` it ends as usual.
  private func left(
    _ session: HarnessSessionID, reason: HarnessEndReason, before: HarnessSessionInfo?,
    exit: HarnessExit?
  ) {
    labelled[session] = nil
    changeToolSeen { $0.forget(session) }
    // MICA deleted its conversation (fx-macroharness 1.1.0): no ended row, no inactive
    // one; a screen on it goes back to the list.
    if reason.isConversationDeleted, let before {
      if let stamp = before.summary?.conversation { conversations.wasDeleted(stamp: stamp) }
      deletion = Deletion(session: session, title: HarnessRowText.name(before.summary))
      if let watch = watches[session], watch.away == nil { watch.conversationWasDeleted() }
    }
    if registry.handovers[session] == nil { watching(session)?.ended(exit) }
    if kept.removeValue(forKey: session) != nil { forgetWatch(session) }  // nothing to go back to
    if viewersOnScreen[session] == nil { viewers[session] = nil }  // no screen to tell
    if editorsOnScreen[session] == nil { editors[session] = nil }
    if moversOnScreen[session] == nil { movers[session] = nil }
  }

  /// Keeps the figures `payload` holds, if it holds any that supersede what's held (an
  /// older set from a slower session never replaces a newer one).
  private func keep(_ payload: String) {
    guard Self.mayCarryUsage(payload) else { return }
    if usageLimits.receive(payload: payload) {
      UsageMemory.remember(usageLimits.limits.values)  // for Siri's headless status
    }
    usageSpend.receive(payload: payload)
  }

  /// Whether `payload` may be a `usage-limits` or `usage-spend` line, for the boards to read
  /// (045059's isos-2): one scan for `usage-`, where the boards made one each, and a
  /// replayed `history` line (a record, never the figures) is never parsed, even when its
  /// text names them. The payload is compact JSON (scopekit's `HarnessMessage`), where a
  /// quote inside a string is escaped, so `"type":"history"` is the line's own type.
  static func mayCarryUsage(_ payload: String) -> Bool {
    payload.contains("usage-") && !payload.contains(#""type":"history""#)
  }

  /// Whether the sessions watched say their provider reports no usage figures
  /// (`MicaTranscript.providerReportsUsageLimits`, `provider-changed`'s `usage_limits`):
  /// some says false and none says true. Nil when none says either way (an older MICA).
  var providerReportsUsageLimits: Bool? {
    let says = watches.values.compactMap(\.transcript.providerReportsUsageLimits)
    if says.contains(true) { return true }
    return says.isEmpty ? nil : false
  }

  // MARK: Requests

  /// Asks for every session again, with their summaries. The reply comes back here to be
  /// laid under the broadcasts that overtook it.
  func refreshList() async {
    listed(await registry.refresh())
  }

  /// A `list` reply the registry took (or not): what this phone keeps by session id is
  /// checked against it, and the attaches a new client held are let go.
  private func listed(_ outcome: HarnessListOutcome) {
    guard outcome.listed else {
      releaseAttaches()  // unconfirmed still: the next reply checks
      return
    }
    labelled = [:]  // the harness's summaries say it now
    let now = Date.now.timeIntervalSinceReferenceDate
    let listedSessions = Set(registry.sessions.map(\.session))
    changeToolSeen { seen in
      for session in seen.since.keys where !listedSessions.contains(session) {
        seen.forget(session)
      }
      for session in listedSessions {
        seen.saw(session, open: registry.summary(session)?.tool == true, at: now)
      }
    }
    if let first = outcome.first {
      confirm(first)
      boundTheWait()
    }
    for (session, watch) in watches where watch.away == nil {
      watch.summaryChanged(summary(session))
      noteFollowed(session)
    }
    releaseAttaches()
    ensureAudit()
    ensureResume()
    settleAway()
  }

  /// A new client's first `list` reply: lets go of everything kept by session id that the
  /// list doesn't confirm, since the id may name another session now (the registry has
  /// dropped its own summary and time). That's a session not listed, one listed at another
  /// location, as another kind or on another conversation than the phone knew, and one
  /// whose watch ended or couldn't attach. A screen showing one starts over with a new
  /// watch when the id is listed; when it isn't, it keeps what it shows, and its attach
  /// says the session has gone.
  ///
  /// An agent's screen follows its agent instead (`follow(_:through:)`). The other kinds
  /// are confirmed by kind and location (a viewer's by its file too): a terminal, mover,
  /// audit or resume session has no conversation to follow, and a relaunched harness's
  /// is a new one anyway.
  private func confirm(_ first: HarnessFirstList) {
    let agents = Set(watches.keys).union(kept.keys).union(onScreen.keys)
      .subtracting(first.startedSince)
    for session in agents { follow(session, through: first) }
    let held = Set(terminals.keys).union(viewers.keys).union(editors.keys).union(movers.keys)
      .subtracting(first.startedSince).subtracting(agents)
    for session in held {
      if first.confirms(session),
        watching(session).map({ !$0.hasEnded && $0.problem == nil }) ?? true
      {
        continue
      }
      registry.discardHeld(for: session)
      guard let listed = first.listed(session) else { continue }  // on screen and gone: its attach says so
      replace(session, kind: listed.kind)
    }
    followed = followed.filter { watches[$0.key] != nil }
  }

  /// A new client's first `list` reply, for an agent session the phone shows or keeps: the
  /// list is searched for its agent (`followed`, else what the registry held for the id),
  /// whatever id it has now. Found under the same id, it's kept (one that ended or couldn't
  /// attach starts over); under another, its screen moves there (`relocations`); not
  /// listed (the Mac's resume queue hasn't brought it back yet), its screen waits
  /// (`HarnessAgentWatch.away`) for a later `session-started` or `-updated` to name it
  /// (`cameBack`). A screen never takes another conversation's session, and an agent whose
  /// conversation was never known can't be told from whatever has its id now, so it waits
  /// too. A kept one not found under its own id is let go. A screen opened before the phone
  /// knew anything of its id (before the first stream, from a notification) has nothing to
  /// tell apart: it attaches as it is, and its attach says if the session has gone.
  private func follow(_ session: HarnessSessionID, through first: HarnessFirstList) {
    if followed[session] == nil, first.before[session] == nil, onScreen[session] != nil,
      let watch = watches[session], watch.away == nil, watch.problem == nil, !watch.hasEnded
    {
      return
    }
    let agent = followed[session] ?? first.before[session].flatMap(Self.followedAgent)
    let found = agent.flatMap { Self.session(running: $0, in: first.now) }
    if found == session, let watch = watches[session], watch.away == nil, !watch.hasEnded,
      watch.problem == nil
    {
      return  // the same agent under the same id
    }
    registry.discardHeld(for: session)
    guard onScreen[session] != nil, let watch = watches[session] else {
      kept[session] = nil
      forgetWatch(session)
      return
    }
    if let agent { followed[session] = agent }
    switch found {
    case session?:
      replace(session, kind: HarnessKinds.agent)  // ended, couldn't attach or waited: starts over
    case let other?:
      watch.wentAway()
      relocations[session] = other
    case nil:
      watch.wentAway()
    }
  }

  /// The agent a session identity names; nil for another kind, or before its conversation
  /// is known.
  nonisolated static func followedAgent(_ identity: HarnessSessionIdentity) -> FollowedAgent? {
    guard identity.kind == HarnessKinds.agent, let conversation = identity.conversation,
      !conversation.isEmpty
    else { return nil }
    return FollowedAgent(location: identity.location, conversation: conversation)
  }

  /// The agent session running `agent` among `sessions` (the lowest id, should two be).
  nonisolated static func session(
    running agent: FollowedAgent, in sessions: [HarnessSessionID: HarnessSessionIdentity]
  ) -> HarnessSessionID? {
    sessions.filter { followedAgent($0.value) == agent }.keys.min { order($0) < order($1) }
  }

  /// Notes the agent a watched session runs, from its summary. Never for a watch that
  /// ended or couldn't attach: a session started since with its id is another's.
  private func noteFollowed(_ session: HarnessSessionID) {
    guard !attachesHeld, let watch = watches[session], watch.away == nil,
      watch.problem == nil, !watch.hasEnded,
      let agent = runningAgent(session)
    else { return }
    followed[session] = agent
  }

  /// The agent a listed session runs, once its conversation is known.
  private func runningAgent(_ session: HarnessSessionID) -> FollowedAgent? {
    registry.info(session).flatMap { Self.followedAgent(HarnessSessionIdentity($0)) }
  }

  /// A session started, or its summary changed: an agent screen waiting for that agent
  /// follows it there (`relocations`), or, under its own id, starts over with a new watch.
  /// So does a screen left on its own id's ended or unwatchable watch, once the session
  /// that started with the id names its conversation (`renew` can't before).
  private func cameBack(_ session: HarnessSessionID) {
    guard !attachesHeld, let agent = runningAgent(session) else { return }
    let waiting = watches.filter { old, watch in
      relocations[old] == nil && followed[old] == agent
        && (watch.away != nil
          || (old == session && onScreen[old] != nil && (watch.hasEnded || watch.problem != nil)))
    }
    for old in waiting.keys {
      if old == session {
        replace(session, kind: HarnessKinds.agent)
        noteFollowed(session)
      } else {
        relocations[old] = session
      }
    }
  }

  /// The agent screens still waiting give up once the Mac's resume queue can't bring their
  /// agent back: the harness has no queue (or refused it), or its snapshot holds no entry
  /// for the agent's conversation still to start (for one never known, none at all). A
  /// later start of the agent still moves the screen (`cameBack`).
  private func settleAway() {
    let waiting = watches.filter { $0.value.away == .waiting && relocations[$0.key] == nil }
    guard !waiting.isEmpty else { return }
    let noQueue = !servesResume || resumeRefusal != nil
    guard noQueue || resumeQueue.hasSnapshot else { return }  // not heard yet
    for (session, watch) in waiting {
      let stamp = followed[session]?.conversation
      let pending =
        !noQueue
        && resumeQueue.entries.contains {
          Self.isPending($0.state) && (stamp == nil || $0.stamp == stamp)
        }
      if !pending { watch.notBack() }
    }
  }

  /// A new client's first list left screens waiting: if the resume queue says nothing for
  /// `awayPatience` (a resume session that attaches but never sends its snapshot), they
  /// say their agent isn't running. A later start of it still moves them (`cameBack`).
  private func boundTheWait() {
    awayBound?.cancel()
    guard watches.values.contains(where: { $0.away == .waiting }) else { return }
    let patience = awayPatience
    awayBound = Task { [weak self] in
      try? await Task.sleep(for: patience)
      guard !Task.isCancelled else { return }
      self?.waitedLongEnough()
    }
  }

  private func waitedLongEnough() {
    guard !resumeQueue.hasSnapshot else { return }  // the queue's word decides (`settleAway`)
    for (session, watch) in watches where watch.away == .waiting && relocations[session] == nil {
      watch.notBack()
    }
  }

  /// Whether a resume entry may yet start its agent.
  nonisolated static func isPending(_ state: ResumeEntryState) -> Bool {
    switch state {
    case .queued, .starting, .held, .unknown: true
    case .skipped, .failed: false
    }
  }

  /// A screen's watch starts over: `session` names a session (of `kind`) that isn't the
  /// one the watch was opened for. The screen takes the new watch (it follows `watches`
  /// `terminals` and `viewers`). A watch of another kind has no session left to show.
  private func replace(_ session: HarnessSessionID, kind: String) {
    let attachNow = status == .online && !attachesHeld
    if let old = watches[session] {
      if kind == HarnessKinds.agent {
        let watch = makeWatch(session)
        watches[session] = watch
        watch.summaryChanged(summary(session))
        if attachNow { attach(watch, afterDetaching: old.isAttached) }
      } else {
        old.ended(nil)
      }
    }
    if let old = terminals[session] {
      if kind == HarnessKinds.terminal {
        let watch = makeTerminal(session)
        terminals[session] = watch
        if attachNow { attach(watch, afterDetaching: old.isAttached) }
      } else {
        old.ended(nil)
      }
    }
    if let old = viewers[session] {
      if kind == HarnessKinds.viewer {
        let watch = makeViewer(session)
        viewers[session] = watch
        if attachNow { attach(watch, afterDetaching: old.isAttached) }
      } else {
        old.ended(nil)
      }
    }
    if let old = editors[session] {
      if kind == HarnessKinds.editor {
        let watch = makeEditor(session)
        editors[session] = watch
        if attachNow { attach(watch, afterDetaching: old.isAttached) }
      } else {
        old.ended(nil)
      }
    }
    if let old = movers[session] {
      if kind == HarnessKinds.mover {
        let watch = makeMover(session)
        movers[session] = watch
        if attachNow { attach(watch, afterDetaching: old.isAttached) }
      } else {
        old.ended(nil)
      }
    }
  }

  /// A session started with the id of a watch that ended or couldn't attach: the watch
  /// was another session's (ids aren't reused within one harness), so it isn't handed on.
  /// On screen it starts over; a kept one is let go.
  /// An agent's screen starts over only for its own conversation (`followed`): another
  /// agent's session never shows in it.
  private func renew(_ session: HarnessSessionID, kind: String, conversation: String?) {
    guard let old = watching(session), old.hasEnded || old.problem != nil else { return }
    if onScreen[session] != nil, watches[session] != nil {
      if let agent = followed[session], agent.conversation == conversation {
        replace(session, kind: kind)
      }
    } else if onScreen[session] != nil || terminals[session] != nil || viewers[session] != nil
      || editors[session] != nil || movers[session] != nil
    {
      replace(session, kind: kind)
    } else {
      kept[session] = nil
      forgetWatch(session)
    }
  }

  /// An agent session's watch let go: what followed its agent by this id goes with it, so
  /// the id (which may name another agent now) is never moved on again.
  private func forgetWatch(_ session: HarnessSessionID) {
    watches[session] = nil
    followed[session] = nil
    relocations[session] = nil
  }

  /// Where the agent an open screen showed runs now, after FXMacroscope relaunched: only
  /// while the screen's watch waits for it (`away`); a live watch of the id is its own.
  func relocation(of session: HarnessSessionID) -> HarnessSessionID? {
    guard watches[session]?.away != nil else { return nil }
    return relocations[session]
  }

  /// The attaches a new client held for its first `list` reply.
  private func releaseAttaches() {
    guard attachesHeld else { return }
    attachesHeld = false
    if status == .online { attachOpen() }
  }

  /// Attaches what's on screen and isn't attached.
  private func attachOpen() {
    for (session, watch) in watches
    where onScreen[session] != nil && !watch.isAttached && !watch.hasEnded && watch.away == nil {
      attach(watch)
    }
    for watch in terminals.values where !watch.isAttached && !watch.hasEnded { attach(watch) }
    for watch in viewers.values where !watch.isAttached && !watch.hasEnded { attach(watch) }
    for watch in editors.values where !watch.isAttached && !watch.hasEnded { attach(watch) }
    for watch in movers.values where !watch.isAttached && !watch.hasEnded { attach(watch) }
  }

  // MARK: New Microspace (fx-macroharness 1.6.0 and 1.7.0)

  /// One folder's subfolders, for New Microspace…'s browser (`list-folders`): `location`
  /// is relative to the macrospace root, nil for the root. A refusal comes back as it is.
  func listFolders(in location: String?) async -> Result<[HarnessFolder], StartFailure> {
    switch await client.folders(in: location) {
    // The picker lists them in the Finder's order; the hub sends byte order (backlog 063356).
    case .success(let folders): .success(folders.sorted { NavFileTree.finderPrecedes($0.name, $1.name) })
    case .failure(let failure): .failure(StartFailure(message: failure.message))
    }
  }

  /// Makes the folder at `location` a microspace with its microbox (`make-microspace`),
  /// with `address`, or the harness's default when nil. Returns the address it got; the
  /// harness's `microspaces-changed` then brings its row. A refusal comes back as it is.
  /// A folder of a microspace (`path` nil: its root), as the harness lists it; `dotFiles`
  /// includes the hidden ones. The scratch notes alone use it: the tree comes as levels.
  func listDir(
    microspace: String, path: String?, dotFiles: Bool
  ) async -> BrowseResult<[HarnessDirEntry]> {
    await client.listDir(microspace: microspace, path: path, dotFiles: dotFiles)
  }

  /// The files of the shared scratch microspace's `notes/` folder, as `refreshScratchNotes`
  /// last listed them (isos-9): the Notes row's notes. Empty until listed, and while the
  /// folder isn't there (it is made by the first New Scratch Note).
  private(set) var scratchNotes: [HarnessDirEntry] = []

  /// Lists the notes folder of the shared scratch microspace at `location` (its absolute
  /// location, a scratch row's) into `scratchNotes`: its files, not its folders or hidden
  /// files. A refusal (no such folder yet) or a failure leaves none.
  func refreshScratchNotes(in location: String) async {
    let notes: [HarnessDirEntry]
    switch await listDir(microspace: location, path: ScratchNotes.folderName, dotFiles: false) {
    case .success(let entries):
      notes = entries.filter { $0.kind == .file && !$0.name.hasPrefix(".") }
    case .refused, .failed:
      notes = []
    }
    if notes != scratchNotes { scratchNotes = notes }
  }

  /// Makes a scratch note and opens an editor on it (`scratch-note-new`, fx-macroharness
  /// 1.145.0, scopekit 7.9.0): the phone is the editor's first watcher, so no `start`
  /// follows, and it is sent the (empty) text unasked. A refusal comes back in the harness's
  /// words. Then the notes are listed again, so the Notes row holds the new one.
  func newScratchNote() async -> Result<HarnessSessionID, StartFailure> {
    var location: String?
    let result = await start({
      switch await client.scratchNoteNew() {
      case .success(let note):
        location = note.location
        return .success(
          HarnessSessionStart(session: note.session, kind: HarnessKinds.editor, location: note.location))
      case .failure(let failure):
        return .failure(failure)
      }
    }) { session, _ in
      let watch = makeEditor(session)
      watch.startedHere = true
      editors[session] = watch
      return watch
    }
    if let location { await refreshScratchNotes(in: location) }
    return result
  }

  func makeMicrospace(at location: String, address: String?) async -> Result<String, StartFailure> {
    switch await client.makeMicrospace(location: location, address: address) {
    case .success(let address): .success(address)
    case .failure(let failure): .failure(StartFailure(message: failure.message))
    }
  }

  /// The `start` payload that resumes conversation `id`.
  static func resumePayload(_ id: String) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: ["conversation": id], options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }

  /// Watches an agent session (the screen opened): attaches, then draws its catch-up and
  /// live traffic. The same watch while it's open, and while it's kept after: then it
  /// shows at once, live, and only attaches again if it lost its attachment meanwhile
  /// (its replay then swaps in without blanking the transcript).
  func watch(_ session: HarnessSessionID) -> HarnessAgentWatch {
    onScreen[session, default: 0] += 1
    kept[session] = nil
    prune()
    let canAttach = status == .online && !attachesHeld  // else when the stream opens
    // One that couldn't attach isn't handed back: its transcript may be another
    // session's, so this starts over. One waiting for its agent stays as it is.
    if let watch = watches[session], watch.problem == nil || watch.away != nil {
      if watch.away == nil, !watch.isAttached, !watch.hasEnded, canAttach { attach(watch) }
      return watch
    }
    let watch = makeWatch(session)
    watches[session] = watch
    followed[session] = nil
    relocations[session] = nil
    if !attachesHeld { watch.summaryChanged(summary(session)) }
    noteFollowed(session)
    if canAttach { attach(watch) }
    return watch
  }

  /// The user's Retry under "no response from the agent": the watch attaches again from a
  /// fresh detach, so the harness sends its whole catch-up anew, and the patience starts
  /// over. With the stream down it tries the stream now instead; the watch attaches when
  /// it opens.
  func reattach(_ session: HarnessSessionID) {
    guard let watch = watches[session], !watch.hasEnded, watch.away == nil else { return }
    watch.heardNothingYet()
    guard status == .online, !attachesHeld else {
      retryNow()
      return
    }
    let wasAttached = watch.isAttached
    watch.lostAttachment(connectionDropped: false)  // the POSTs still run
    attach(watch, afterDetaching: wasAttached)
  }

  /// Watches a terminal session (the screen opened): attaches, then feeds its catch-up
  /// (its size, then the redraw) and live output. The same watch while it's open.
  func watchTerminal(_ session: HarnessSessionID) -> HarnessTerminalWatch {
    if let watch = terminals[session], watch.problem == nil { return watch }
    let watch = makeTerminal(session)
    terminals[session] = watch
    if status == .online, !attachesHeld { attach(watch) }
    return watch
  }

  /// The screen closed. An agent session is kept, attached (`kept`), for going back to;
  /// a terminal is detached at once. Detaching isn't stopping: the session carries on for
  /// its other watchers, and ends only if the phone was the last one.
  func unwatch(_ session: HarnessSessionID) {
    if watches[session] != nil {
      let count = (onScreen[session] ?? 1) - 1
      guard count <= 0 else {
        onScreen[session] = count
        return
      }
      onScreen[session] = nil
      // One that couldn't attach, or whose id no longer names its agent, has nothing to go
      // back to.
      guard watches[session]?.problem == nil, watches[session]?.away == nil else {
        forgetWatch(session)
        return
      }
      kept[session] = now()
      prune()
    } else if terminals.removeValue(forKey: session) != nil {
      detach(session)
    }
  }

  /// Watches a viewer session (its screen opened): attaches, and the watch asks for the
  /// file (`viewer-refresh`), since attaching to a viewer brings nothing. The same watch
  /// while a screen shows it, and the one `openViewer` made.
  func watchViewer(_ session: HarnessSessionID) -> HarnessViewerWatch {
    viewersOnScreen[session, default: 0] += 1
    if let watch = viewers[session], watch.problem == nil { return watch }
    let watch = makeViewer(session)
    viewers[session] = watch
    if status == .online, !attachesHeld { attach(watch) }
    return watch
  }

  /// Watches an editor session (its screen opened): attaches, and the watch asks for the
  /// text (`editor-refresh`), since attaching to an editor brings nothing. The same watch
  /// while a screen shows it, and the one `openEditor` made.
  func watchEditor(_ session: HarnessSessionID) -> HarnessEditorWatch {
    editorsOnScreen[session, default: 0] += 1
    if let watch = editors[session], watch.problem == nil { return watch }
    let watch = makeEditor(session)
    editors[session] = watch
    if status == .online, !attachesHeld { attach(watch) }
    return watch
  }

  /// An editor's screen closed: the phone detaches. That never closes the editor, which
  /// stays open in the harness with no watcher; only `stop` closes one.
  func unwatchEditor(_ session: HarnessSessionID) {
    let count = (editorsOnScreen[session] ?? 1) - 1
    guard count <= 0 else {
      editorsOnScreen[session] = count
      return
    }
    editorsOnScreen[session] = nil
    guard let watch = editors.removeValue(forKey: session) else { return }
    if !watch.hasEnded, watch.isAttached { detach(session) }
  }

  /// The file the phone's editor last had its cursor in, kept for the editor chip on a message
  /// (see `HarnessEditorFocus`).
  private(set) var editorFocus: HarnessEditorFocus?
  /// The generation of the focus whose chip was dismissed.
  private(set) var dismissedEditorFocus: Int?

  /// The editor's cursor moved (or its file opened): remembers where, for the chip.
  func noteEditorFocus(
    document: EditorDocument, path: String, microspace: String, selection: NSRange
  ) {
    guard
      let focus = HarnessEditorFocus.make(
        document: document, path: path, microspace: microspace, selection: selection,
        after: editorFocus)
    else { return }
    if focus != editorFocus { editorFocus = focus }
  }

  /// The chip's ✕: the chip stays away until the cursor is somewhere else.
  func dismissEditorFocus() {
    dismissedEditorFocus = editorFocus?.generation
  }

  /// The context a message to the agent at `location` carries, when `sends` (the setting is
  /// on) and the agent's MICA reads one: the last focus, unless its chip was dismissed.
  func editorContext(forAgentAt location: String?, sends: Bool, reads: Bool) -> EditorContext? {
    guard sends, reads, let focus = editorFocus, focus.generation != dismissedEditorFocus else {
      return nil
    }
    return focus.context(forAgentAt: location)
  }

  /// The window's Macromail mover, when the harness lists one: its session of kind `mover`
  /// at the macrospace's root (`.`). Nil when FXMacroscope isn't running one.
  var moverSession: HarnessSessionInfo? {
    sessions.first { $0.kind == HarnessKinds.mover && $0.location == "." }
  }

  /// How many messages the mover holds, as its list summary says; nil when there's no
  /// mover, or it doesn't say (an older harness), and 0 or more otherwise.
  var heldMailCount: Int? { moverSession.flatMap { summary($0.session)?.held } }

  /// Watches the mover (the Macromail screen opened): **joins it, never starts it**, so
  /// FXMacroscope stays the one that runs Macromail. The harness sends the catch-up
  /// (hello, microboxes, each held message) on attach.
  func watchMover(_ session: HarnessSessionID) -> HarnessMoverWatch {
    moversOnScreen[session, default: 0] += 1
    if let watch = movers[session], watch.problem == nil { return watch }
    let watch = makeMover(session)
    movers[session] = watch
    if status == .online, !attachesHeld { attach(watch) }
    return watch
  }

  /// The Macromail screen closed: the phone detaches, and the mover runs on.
  func unwatchMover(_ session: HarnessSessionID) {
    let count = (moversOnScreen[session] ?? 1) - 1
    guard count <= 0 else {
      moversOnScreen[session] = count
      return
    }
    moversOnScreen[session] = nil
    guard let watch = movers.removeValue(forKey: session) else { return }
    if !watch.hasEnded, watch.isAttached { detach(session) }
  }

  /// A viewer's screen closed: the phone detaches. That never closes the viewer, which
  /// stays open in the harness with no watcher; only `stop` closes one.
  func unwatchViewer(_ session: HarnessSessionID) {
    let count = (viewersOnScreen[session] ?? 1) - 1
    guard count <= 0 else {
      viewersOnScreen[session] = count
      return
    }
    viewersOnScreen[session] = nil
    guard let watch = viewers.removeValue(forKey: session) else { return }
    if !watch.hasEnded, watch.isAttached { detach(session) }
  }

  /// Lets go of the kept sessions past their time, then the oldest beyond
  /// `keptSessions`, and any that ended.
  private func prune() {
    let now = now()
    for (session, closed) in kept
    where now.timeIntervalSince(closed) > Self.keptFor || watches[session]?.hasEnded != false {
      drop(session)
    }
    let newestFirst = kept.sorted { $0.value > $1.value }.map(\.key)
    for session in newestFirst.dropFirst(Self.keptSessions) { drop(session) }
  }

  /// A kept session let go: detached, unless it ended (the harness has let it go already).
  private func drop(_ session: HarnessSessionID) {
    kept[session] = nil
    guard let watch = watches[session] else { return }
    forgetWatch(session)
    if !watch.hasEnded, watch.isAttached { detach(session) }
  }

  private func detach(_ session: HarnessSessionID) {
    let client = client
    Task { _ = await client.detach(session: session) }
  }

  /// Starts an agent session (a new conversation) for the microspace at `location`; the
  /// phone is its first watcher. Returns its id, or the harness's words for why not.
  func startAgent(at location: String) async -> Result<HarnessSessionID, StartFailure> {
    await startAgent { await client.startSession(kind: HarnessKinds.agent, location: location) }
  }

  /// Starts an agent session resuming an inactive conversation (its directory name, `id`)
  /// in its microspace; the phone is its first watcher.
  func resume(_ conversation: HarnessConversation) async -> Result<HarnessSessionID, StartFailure> {
    await resume(conversation: conversation.id, at: conversation.location)
  }

  /// An agent session resuming `conversation` in the microspace at `location`.
  private func resume(
    conversation: String, at location: String
  ) async -> Result<HarnessSessionID, StartFailure> {
    await startAgent {
      await client.startSession(
        kind: HarnessKinds.agent, location: location,
        payload: Self.resumePayload(conversation))
    }
  }

  private func startAgent(
    _ call: () async -> Result<HarnessSessionStart, HarnessCallFailure>
  ) async -> Result<HarnessSessionID, StartFailure> {
    await start(call) { session, _ in
      let watch = makeWatch(session)
      watches[session] = watch
      return watch
    }
  }

  /// Makes a scratch microspace and starts its agent (`scratch-new`, fx-macroharness
  /// 1.92.0): the phone is the session's first watcher, so no `start` follows. A refusal
  /// comes back in the harness's words.
  func newScratch() async -> Result<HarnessSessionID, StartFailure> {
    await startAgent {
      switch await client.scratchNew() {
      case .success(.made(let location, _, let session)):
        .success(
          HarnessSessionStart(session: session, kind: HarnessKinds.agent, location: location))
      case .success:
        .failure(HarnessCallFailure(message: "unexpected answer to scratch-new"))
      case .failure(let failure): .failure(failure)
      }
    }
  }

  /// Opens a viewer on the file at `path`, relative to `location` (any folder of the
  /// macrospace; its root is `.`). The harness starts one, or, for a file whose viewer
  /// is open, joins the phone to it (`attached`): either way the phone watches it, and
  /// this returns its id for the screen to open.
  func openViewer(location: String, path: String) async -> Result<HarnessSessionID, StartFailure> {
    await start({
      await client.startSession(
        kind: HarnessKinds.viewer, location: location, payload: Viewer.startPayload(path: path))
    }) { session, joined in
      // Watched already (its screen is open): the same watch, brought forward.
      if let watch = viewers[session], watch.problem == nil, !watch.hasEnded { return watch }
      let watch = makeViewer(session)
      // Its starter is sent the file unasked.
      watch.startedHere = !joined
      viewers[session] = watch
      return watch
    }
  }

  /// Opens an editor on the file at `path`, relative to `location` (any folder of the
  /// macrospace; its root is `.`). The harness starts one, or, for a file whose editor is
  /// open, joins the phone to it (`attached`): either way the phone watches it, and this
  /// returns its id for the screen to open.
  func openEditor(location: String, path: String) async -> Result<HarnessSessionID, StartFailure> {
    await start({
      await client.startSession(
        kind: HarnessKinds.editor, location: location, payload: Editor.startPayload(path: path))
    }) { session, joined in
      // Watched already (its screen is open): the same watch, brought forward.
      if let watch = editors[session], watch.problem == nil, !watch.hasEnded { return watch }
      let watch = makeEditor(session)
      // Its starter is sent the text unasked.
      watch.startedHere = !joined
      editors[session] = watch
      return watch
    }
  }

  /// Makes the `start` call, then hands the session's watch whatever came before the reply.
  /// `joined` tells `make` the harness started nothing: the session (a viewer) was open,
  /// and the phone was attached to it.
  private func start(
    _ call: () async -> Result<HarnessSessionStart, HarnessCallFailure>,
    watch make: (HarnessSessionID, _ joined: Bool) -> any HarnessWatching
  ) async -> Result<HarnessSessionID, StartFailure> {
    registry.beginStart()
    defer { registry.endStart() }
    switch await call() {
    case .success(let started) where !started.attached:
      return began(started, make: make)
    case .success(let joined):
      // Listed already, unless its `session-started` is still on its way.
      registry.adopt(joined)
      let watch = make(joined.session, true)
      watch.attached()
      for message in registry.takeHeld(for: joined.session) { watch.receive(message) }
      return .success(joined.session)
    case .failure(let failure):
      return .failure(StartFailure(message: failure.message))
    }
  }

  /// A session the harness started with the phone its first watcher (`started`, or
  /// `scratch-made`): listed, its watch made and handed whatever came before the reply.
  private func began(
    _ started: HarnessSessionStart,
    make: (HarnessSessionID, _ joined: Bool) -> any HarnessWatching
  ) -> Result<HarnessSessionID, StartFailure> {
    registry.adopt(started)
    let watch = make(started.session, false)
    watch.attached()
    for message in registry.takeHeld(for: started.session) { watch.receive(message) }
    return .success(started.session)
  }

  struct StartFailure: Error, Equatable {
    let message: String
  }

  /// What a restart needs of a session, kept by its screen so an ended one can restart.
  struct RestartTarget: Equatable, Sendable {
    let session: HarnessSessionID
    let kind: String
    let location: String
    /// An agent's conversation (its stamp), which the new session resumes.
    let conversation: String?
    /// The id no longer names this agent (FXMacroscope relaunched, `HarnessAgentWatch.away`):
    /// whatever runs under it now is another agent's, never stopped or restarted for this.
    var detached = false
  }

  /// The restart target for a listed session, from its summary.
  // MARK: Sleep

  // Shown as sleep and wake (design `2026-11-27-asleep-design.md`); the wire keeps its
  // words (`pause`, `unpause`, `label {paused}`, the summary's `paused` state), and so do
  // these names.

  /// Whether a session can be put to sleep, the harness's rules (fx-macroharness 1.5.0,
  /// "Pausing"), with no pause or label of this phone's unanswered:
  /// - an agent idle at its prompt with nothing queued and no pause going, and not kept
  ///   awake: an attached watch says it from the transcript
  ///   (`HarnessAgentWatch.canPause`), else the summary does (`idle`, an empty queue, not
  ///   `pausing`)
  /// - a terminal whose summary says it isn't asleep (a harness before 1.5.0 says
  ///   nothing, and keeps no label)
  func canPause(_ session: HarnessSessionID) -> Bool {
    guard let info = registry.info(session), !pausesAsked.contains(session) else { return false }
    let latest = summary(session)
    switch info.kind {
    case HarnessKinds.agent:
      if latest?.agentStaysAwake == true { return false }
      if let watch = watches[session], watch.isAttached, watch.problem == nil, !watch.hasEnded {
        return watch.canPause
      }
      guard let latest else { return false }
      return latest.state == "idle" && latest.queued.isEmpty && !latest.pausing
    case HarnessKinds.terminal:
      return latest?.paused == false
    default:
      return false
    }
  }

  /// A terminal labelled paused (asleep), which Wake un-labels. An agent session wakes as
  /// MICA does, when someone sends it something, or by `unpause` (`canUnpause`).
  func canResume(_ session: HarnessSessionID) -> Bool {
    guard let info = registry.info(session),
      info.kind == HarnessKinds.terminal, !pausesAsked.contains(session)
    else { return false }
    return summary(session)?.paused == true
  }

  /// Puts a session to sleep, from any client, watching it or not: an agent's `pause` (the
  /// harness's blank Enters until MICA is away), a terminal's `label` (a label only,
  /// nothing reaches the shell). Returns the harness's refusal, if it refuses.
  func pause(_ session: HarnessSessionID) async -> String? {
    if staysAwake(session) { return Self.staysAwakeNote }
    guard let info = registry.info(session), canPause(session) else {
      return "It can’t be put to sleep now."
    }
    if info.kind == HarnessKinds.terminal { return await label(session, paused: true) }
    pausesAsked.insert(session)
    defer { pausesAsked.remove(session) }
    return HarnessAgentWatch.pauseRefusal(await client.pause(session: session))
  }

  /// Clears a terminal's paused label (Wake). Returns the harness's refusal, if any.
  func resume(_ session: HarnessSessionID) async -> String? {
    guard canResume(session) else { return "It isn’t asleep." }
    return await label(session, paused: false)
  }

  /// An agent session whose summary says it is asleep (the wire's `paused`: MICA away
  /// after the harness's blank Enters): its menus' Wake is live, and Sleep greyed.
  func isPausedAgent(_ session: HarnessSessionID) -> Bool {
    guard let info = registry.info(session), info.kind == HarnessKinds.agent else { return false }
    return summary(session)?.state == "paused"
  }

  /// Whether Wake is enabled (scki 6.32.0): an asleep agent whose harness offers
  /// `unpause` and whose summary says it can be (`canUnpause`: at its prompt, a MICA that
  /// takes it), and none asked already. Otherwise it is disabled, never hidden.
  func canUnpause(_ session: HarnessSessionID) -> Bool {
    guard isPausedAgent(session), client.canUnpause, !pausesAsked.contains(session) else {
      return false
    }
    return summary(session)?.canUnpause == true
  }

  /// Wakes an asleep agent, back to idle at its prompt (`unpause`): no turn starts.
  /// Returns the harness's refusal, if it refuses.
  func unpause(_ session: HarnessSessionID) async -> String? {
    guard canUnpause(session) else { return "It can’t be woken now." }
    pausesAsked.insert(session)
    defer { pausesAsked.remove(session) }
    switch await client.unpause(session: session) {
    case .success: return nil
    case .failure(let failure): return failure.message
    }
  }

  /// Sets or clears a terminal's paused label. The `labelled` reply says what it is now,
  /// and the row shows it at once, ahead of the summary's next update.
  private func label(_ session: HarnessSessionID, paused: Bool) async -> String? {
    pausesAsked.insert(session)
    defer { pausesAsked.remove(session) }
    switch await client.label(session: session, paused: paused) {
    case .success(let now):
      if registry.contains(session) { labelled[session] = now }
      return nil
    case .failure(let failure): return failure.message
    }
  }

  /// The agent sessions that count as idle for Active's Show Idle Agents (154511, 003050):
  /// idle (`AgentStatus.isIdle`) for `AgentFilter.idleLinger`, so one doesn't flicker out
  /// between turns. The time is since this phone saw its status change (`statusSeen`); an
  /// agent already idle when first seen has no time and counts at once, as on the Mac.
  func idleSessions() -> Set<HarnessSessionID> {
    let at = now()
    return Set(
      sessions.compactMap { info in
        guard info.kind == HarnessKinds.agent, let summary = summary(info.session),
          summary.agentStatus.isIdle()
        else { return nil }
        if let seen = statusSeen[info.session],
          at.timeIntervalSince(seen) < AgentFilter.idleLinger
        {
          return nil
        }
        return info.session
      })
  }

  /// When the next idle agent's linger ends, if one is waiting: the list is worked out again
  /// then (154511).
  func nextIdleLingerEnd() -> Date? {
    let at = now()
    return sessions.compactMap { info -> Date? in
      guard info.kind == HarnessKinds.agent, let summary = summary(info.session),
        summary.agentStatus.isIdle(), let seen = statusSeen[info.session]
      else { return nil }
      let end = seen.addingTimeInterval(AgentFilter.idleLinger)
      return end > at ? end : nil
    }.min()
  }

  /// The refusal for an agent kept awake (macs's words).
  static let staysAwakeNote = "It is kept awake: untick Keep Awake first."
  /// The refusal for Keep Awake where the agent's MICA doesn't offer it.
  static let stayAwakeNote = "Keep Awake needs a running agent whose MICA offers it."

  /// An agent session whose agent is kept awake (scki 7.11.0's `agentStaysAwake`): Sleep is
  /// greyed for it. Every agent is an agent session, an attached one too (item 084222).
  func staysAwake(_ session: HarnessSessionID) -> Bool {
    registry.info(session)?.kind == HarnessKinds.agent && summary(session)?.agentStaysAwake == true
  }

  /// Whether the agent's menus' Keep Awake is live: an agent session whose MICA names the
  /// `stay-awake` feature (the summary's `can_stay_awake`); a shell has none.
  func canStayAwake(_ session: HarnessSessionID) -> Bool {
    registry.info(session)?.kind == HarnessKinds.agent
      && summary(session)?.agentCanStayAwake == true
  }

  /// Keeps the agent awake (on) or lets it sleep: `/stay-awake-on` or `/stay-awake-off`, a line as
  /// `/star` is (scki's `HarnessStayAwake`): through an attached watch, which sends it at the
  /// prompt (or queues it), else on the harness's queue for the agent's next prompt. Returns
  /// the refusal, if any.
  func setStayAwake(_ session: HarnessSessionID, on: Bool) async -> String? {
    guard canStayAwake(session) else { return Self.stayAwakeNote }
    let line = HarnessStayAwake.line(setting: on)
    if let watch = watches[session], watch.isAttached, watch.problem == nil, !watch.hasEnded,
      watch.submit(line)
    {
      return nil
    }
    switch await client.queue(session: session, text: line) {
    case .success: return nil
    case .failure(let failure): return failure.message
    }
  }

  /// The session's agent going through a restart or a stop the hub is carrying out
  /// (`HarnessSessionSummary.agentEnding`); the row and the screen say so until it is done.
  enum AgentEnding: Equatable, Sendable {
    case restarting, stopping

    init?(_ summary: HarnessSessionSummary?) {
      if summary?.isAgentRestarting == true {
        self = .restarting
      } else if summary?.isAgentStopping == true {
        self = .stopping
      } else {
        return nil
      }
    }

    /// What the row and the screen say: “Restarting…”, “Stopping…”.
    var words: String {
      switch self {
      case .restarting: "Restarting…"
      case .stopping: "Stopping…"
      }
    }
  }

  func restartTarget(_ session: HarnessSessionID) -> RestartTarget? {
    guard let info = registry.info(session) else { return nil }
    return RestartTarget(
      session: session, kind: info.kind, location: info.location,
      conversation: summary(session)?.conversation)
  }

  /// Restarts a session, as the Mac's Restart does: stops it (unless it has ended), waits
  /// for it to be gone (`session-ended`: its conversation is free to resume at once), then
  /// starts a fresh agent in its place, resuming the same conversation (only agents restart). The phone watches the new one. Returns its id.
  func restart(_ target: RestartTarget) async -> Result<HarnessSessionID, StartFailure> {
    let isAgent = target.kind == HarnessKinds.agent
    guard isAgent else {
      return .failure(StartFailure(message: "Only agents restart."))
    }
    guard let conversation = target.conversation else {
      return .failure(
        StartFailure(message: "Its conversation isn’t known yet, so it can’t be resumed."))
    }
    if !target.detached, registry.contains(target.session) {
      if let refused = await stop(target.session) { return .failure(StartFailure(message: refused)) }
    }
    let deadline = ContinuousClock.now + restartWait
    while !target.detached,
      registry.ending.contains(target.session) || registry.contains(target.session)
    {
      guard ContinuousClock.now < deadline else {
        return .failure(StartFailure(message: "It didn’t stop in time. Try again in a moment."))
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await resume(conversation: conversation, at: target.location)
  }

  /// Ends a session for every watcher, the Mac's included. Where the hub offers `stop-agent`
  /// (`offersAgentStop`) that is used, so it works whatever the agent is doing, mid-turn
  /// included; else the hub's `stop`, which answers the agent's prompt.
  func stop(_ session: HarnessSessionID) async -> String? {
    if offersAgentStop(session), let info = registry.info(session) {
      if case .failure(let failure) = await client.stopAgent(session: session, kind: info.kind) {
        return failure.message
      }
      return nil
    }
    if case .failure(let failure) = await client.stop(session: session) { return failure.message }
    return nil
  }

  /// Closes a file's session (a viewer or an editor) for every watcher, the Mac's included:
  /// the hub's `stop`, which ends the session (arch backlog 20261127122123). An attached
  /// agent is a session of its own, and runs on.
  func close(_ session: HarnessSessionID) async -> String? {
    if case .failure(let failure) = await client.stop(session: session) { return failure.message }
    return nil
  }

  // MARK: Restart and Stop mid-turn (hub 1.103.0, scopekit 4.1.0)

  /// Whether the hub offers `restart-agent` for this listed session's kind (`hello.features`;
  /// false before `hello`, for an older hub, or for a session not listed).
  func offersAgentRestart(_ session: HarnessSessionID) -> Bool {
    registry.info(session).map { client.canRestartAgent(ofKind: $0.kind) } ?? false
  }

  /// Whether `target` restarts in place (`restartAgent`): it is still listed, so running,
  /// and the hub offers it. An ended session, or an older hub, takes the stop-and-resume.
  func canRestartInPlace(_ target: RestartTarget) -> Bool {
    !target.detached && registry.contains(target.session) && offersAgentRestart(target.session)
  }

  /// Whether the hub offers `stop-agent` for this listed session's kind.
  func offersAgentStop(_ session: HarnessSessionID) -> Bool {
    registry.info(session).map { client.canStopAgent(ofKind: $0.kind) } ?? false
  }

  /// What the hub says the session's agent is going through, from its summary's
  /// `agentEnding`: nil when nothing is.
  func agentEnding(_ session: HarnessSessionID) -> AgentEnding? {
    AgentEnding(summary(session))
  }

  /// Restarts the session's agent in place, whatever it is doing (`restart-agent`): the hub
  /// replaces the session, whose screens follow by `handovers`. Nil when the hub took it,
  /// else its words.
  func restartAgent(_ session: HarnessSessionID) async -> String? {
    guard let info = registry.info(session) else { return "It isn’t active." }
    if case .failure(let failure) = await client.restartAgent(session: session, kind: info.kind) {
      return failure.message
    }
    return nil
  }

  /// Deletes the conversation `conversation` (its directory name, or its stamp) at
  /// `location` for good (fx-macroharness 1.96.0): a session running it is stopped first.
  /// Nil when it's gone, and the list drops it at once; else the refusal's text.
  func deleteConversation(_ conversation: String, at location: String) async -> String? {
    if case .failure(let failure) = await conversations.delete(
      conversation: conversation, location: location)
    {
      return failure.message
    }
    return nil
  }

  /// Archives the inactive agent `conversation` (its directory name, or its stamp) at
  /// `location`: the harness moves its package into `z_archive/` (item 042951, scopekit
  /// 15.2.0). Nil when it's archived, and the list drops it at once; else the refusal's text
  /// (it runs here or elsewhere, it is a copy, it is being archived already).
  func archiveConversation(_ conversation: String, at location: String) async -> String? {
    if case .failure(let failure) = await conversations.archive(
      conversation: conversation, location: location)
    {
      return failure.message
    }
    return nil
  }

  /// Whether the hub offers Archive (`archive-conversation`, scopekit 15.2.0): false before
  /// `hello`, and from an older hub.
  var canArchiveAgents: Bool { client.canArchiveAgents }

  /// Whether the hub offers Rename… (`rename-conversation`, scopekit 6.29.0): false before
  /// `hello`, and from an older hub.
  var canRenameAgents: Bool { client.canRenameAgents }

  /// Receive Mail (D3, 231939): makes `conversation` the mail recipient of the microspace at
  /// `location` by hand, as the Mac's does (`nominate`); nil when it was taken, else the
  /// harness's words. The next `microspaces` list carries the new mark.
  func nominate(_ conversation: String, at location: String) async -> String? {
    switch await client.nominate(conversation: conversation, location: location) {
    case .success: nil
    case .failure(let failure): failure.message
    }
  }

  /// New Shell and New Unsandboxed Shell (D5, 231939): the session's next shell, through
  /// its `input` (`shell-open`; refused past four, or when `!` is open, which the menu
  /// doesn't offer, so a refusal is only logged).
  func openShell(_ session: HarnessSessionID, sandboxed: Bool) {
    client.sendInput(
      session: session, payload: ShellInput.open(sandboxed: sandboxed).wireLine
    ) { [weak self] message in
      Task { @MainActor in self?.log("\(session) shell-open refused: \(message)") }
    }
  }

  /// Whether the agent can open another shell now (the Mac's `FolderShells.canOpen`): the
  /// session is running (not ending), has shells at all, and has fewer than four sandboxed
  /// ones open, or `!` not open (`AgentMenuPlan.canOpenShell`).
  func canOpenShell(_ session: HarnessSessionID, sandboxed: Bool) -> Bool {
    AgentMenuPlan.canOpenShell(
      shells: summary(session)?.shells, sandboxed: sandboxed, ending: agentEnding(session) != nil)
  }

  /// Whether the hub scans for agent packages and answers `rescan` (hello's
  /// `agent-packages`, scopekit 7.15.0): false before `hello`, and from an older hub.
  var canRescan: Bool { client.canRescan }

  /// Has the hub scan the microspace at `location` for agent packages again (the pull to
  /// refresh, `rescanLocations`); the sessions it refreshes come as events. Nothing is sent to
  /// a hub that doesn't offer it, and a failure leaves the rows as they were. Whether the hub
  /// did the scan comes back.
  @discardableResult
  func rescan(location: String) async -> Bool {
    guard canRescan else { return false }
    if case .success = await client.rescan(location: location) { return true }
    return false
  }

  /// The pull to refresh's scan: every microspace of the window (not an anonymous
  /// harness's plain folders, which hold no agents of their own), side by side.
  func rescanMicrospaces() async {
    let locations = Self.rescanLocations(folders.items, canRescan: canRescan)
    await withTaskGroup(of: Void.self) { group in
      for location in locations {
        group.addTask { await self.rescan(location: location) }
      }
    }
  }

  /// The microspaces a pull to refresh scans: none from a hub without `rescan`, or before
  /// the list has come.
  nonisolated static func rescanLocations(_ items: [HarnessMicrospace]?, canRescan: Bool)
    -> [String]
  {
    guard canRescan else { return [] }
    return (items ?? []).filter { !$0.plain }.map(\.location)
  }

  /// Renames the conversation `stamp` at `location` to `name`: a running agent at its next
  /// prompt (`pending`), a stopped one at once, its row re-listed. A refusal is the harness's
  /// text.
  func renameConversation(_ stamp: String, at location: String, to name: String) async
    -> RenameOutcome
  {
    switch await conversations.rename(conversation: stamp, location: location, name: name) {
    case .success(let rename): rename.pending ? .pending : .renamed
    case .failure(let failure): .refused(failure.message)
    }
  }

  /// The microspace's mail code (`arch`), from the mover's latest report while the phone
  /// watches it; nil otherwise. For Rename…'s warning only.
  func mailCode(at location: String) -> String? {
    for watch in movers.values {
      for box in watch.monitor.microboxes {
        let matches: Bool
        if let root {
          let path = location == "." ? root : root + "/" + location
          matches = box.path == path || box.path == path + "/"
        } else {
          matches = location != "." && box.path.hasSuffix("/" + location)
        }
        if matches, let address = box.address, !address.isEmpty { return address }
      }
    }
    return nil
  }

  /// The banner after a `red-alert` broadcast: none when the alert is off, else the new alert
  /// with any button still waiting (cleared by the hub's answer, `RedAlertBanner.answered()`,
  /// or when the alert ends).
  static func banner(after alert: RedAlert?, was old: RedAlertBanner?) -> RedAlertBanner? {
    guard let alert else { return nil }
    return RedAlertBanner(alert: alert, waiting: old?.waiting)
  }

  /// Let all go or End, pressed in the banner: the button shows at once that it was heard, a
  /// spinner until the hub answers `red-alert-answer`. Ignored while one waits. A refused
  /// request is logged.
  func pressRedAlert(_ action: RedAlertAction) {
    guard var banner = redAlertBanner, banner.press(action) else { return }
    redAlertBanner = banner
    Task { [weak self, client] in
      let result = await client.redAlert(action)
      if case .failure(let failure) = result {
        self?.log("red alert request failed: \(failure.message)")
      }
      self?.redAlertBanner?.answered()
    }
  }

  /// A choice from the Pace menu (`PaceMenu`'s items): sent as `pacing-set`. No answer
  /// comes; the new state follows as a `pacing` event, and a request the harness can't act
  /// on is dropped. Nothing before a `pacing` event has come: the menu is disabled then.
  func setPacing(_ change: PacingChange) {
    guard pacing != nil else { return }
    client.setPacing(change)
  }

  // MARK: Emergency provider

  /// The emergency provider in this window: the providers named and the agents switched
  /// (`EmergencyStatus.make`), for the gauge's count and the all-agents actions.
  var emergencyStatus: EmergencyStatus {
    EmergencyStatus.make(
      accounts: claudeAccounts, sessions: sessions, summaries: summaries,
      conversations: conversations.items)
  }

  /// Emergency Provider for All (`on`) or Emergency Off for All: `emergency-on` or
  /// `emergency-off` with `all`. Not answered; each agent's new state comes in its summary and
  /// listing. False when it wasn't sent (not online).
  @discardableResult
  func setEmergencyForAll(_ on: Bool) -> Bool {
    guard status == .online else { return false }
    return client.setEmergency(on, scope: .all)
  }

  // MARK: Stop After This Turn, and Carry On (agent-states design, maha 1.163.0)

  /// Whether the hub takes `stop-after-turn` and `carry-on` (its hello lists `agent-stop`);
  /// an older hub's menus keep Stop Now alone.
  var canStopAgents: Bool { client.canStopAgents }

  /// The stop on a session's agent; nil when there is none.
  func agentStop(_ session: HarnessSessionID) -> AgentStop? {
    summary(session)?.stop
  }

  /// The stop items for a session's agent's menus (`AgentStopItem.items`), each greyed
  /// unless it applies (`stopItemApplies`); a shell, which has no turns, has Stop Now alone.
  func stopItems(_ session: HarnessSessionID) -> [AgentStopItem] {
    registry.info(session)?.kind == HarnessKinds.terminal
      ? [.stopNow] : AgentStopItem.items(canStopAgents: canStopAgents)
  }

  /// Whether a stop item applies to the session's agent now (`AgentStopItem.applies`).
  func stopItemApplies(_ item: AgentStopItem, _ session: HarnessSessionID) -> Bool {
    item.applies(to: agentStop(session))
  }

  /// Stop After This Turn (`stop`) or Carry On for a session's agent, named `CODE/STAMP`
  /// (`EmergencyStatus.agentSwitch`: maha finds an agent so for both switches). Not answered: the
  /// summary's `stop` follows. Nil once sent; otherwise why not.
  func setStopAfterTurn(_ stop: Bool, for session: HarnessSessionID) async -> String? {
    guard status == .online else { return EmergencyStatus.notSent }
    let info = sessions.first { $0.session == session }
    guard let target = EmergencyStatus.target(summary(session), info) else {
      return EmergencyStatus.noAddress
    }
    return await setStopAfterTurn(stop, location: target.location, stamp: target.stamp)
  }

  /// Stop After This Turn (`stop`) or Carry On for the agent of a microspace's conversation,
  /// running or not, named `CODE/STAMP`. Nil once sent; otherwise why not.
  func setStopAfterTurn(_ stop: Bool, location: String, stamp: String?) async -> String? {
    guard status == .online else { return EmergencyStatus.notSent }
    let code = await mailCode(finding: location)
    switch EmergencyStatus.agentSwitch(code: code, stamp: stamp) {
    case .refused(let why): return why
    case .send(let address):
      if stop { client.stopAfterTurn(agent: address) } else { client.carryOn(agent: address) }
      return nil
    }
  }

  /// Carry On for a stopped agent no session runs (its inactive row, item 110258). maha
  /// lifts the mark and mails the agent on if mail waits, but sends nothing back, so the list
  /// is asked for now and again after 2 s, as FXMacroscope does, for the row to follow. Nil
  /// once sent; otherwise why not.
  func carryOn(_ conversation: HarnessConversation) async -> String? {
    if let refusal = await setStopAfterTurn(
      false, location: conversation.location, stamp: conversation.stamp)
    {
      return refusal
    }
    Task {
      await conversations.refresh()
      try? await Task.sleep(for: Self.relistAfterCarryOn)
      await conversations.refresh()
    }
    return nil
  }

  /// How long after Carry On the list is asked for a second time.
  static let relistAfterCarryOn: Duration = .seconds(2)

  /// The microspace's mail code: from a mover watch already open, else from a short watch of
  /// the mover (its catch-up lists the microboxes), let go once it has answered or after a
  /// few seconds. Nil with no mover (FXMacroscope isn't running Macromail) or no microbox there.
  func mailCode(finding location: String) async -> String? {
    if let code = mailCode(at: location) { return code }
    guard let mover = moverSession else { return nil }
    let watch = watchMover(mover.session)
    defer { unwatchMover(mover.session) }
    for _ in 0..<30 {
      if let code = mailCode(at: location) { return code }
      if watch.problem != nil || watch.hasEnded { return nil }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return mailCode(at: location)
  }

  private func makeWatch(_ session: HarnessSessionID) -> HarnessAgentWatch {
    let client = client
    let watch = HarnessAgentWatch(
      session: session, calls: HarnessSessionCalls(over: client),
      decideByAsk: decideByAsk(session), decideChoice: decideChoice(session)
    ) { payload, refused in
      client.sendInput(session: session, payload: payload, refused: refused)
    }
    watch.log = { [weak self] line in self?.log("\(session) \(line)") }
    return watch
  }

  /// `HarnessClient.decide` for `session`'s approval `ask`: nil when the harness took it,
  /// else why not in words (`HarnessDecideOutcome.failureWords`).
  private func decideByAsk(_ session: HarnessSessionID) -> HarnessAgentWatch.DecideByAsk {
    let client = client
    return { ask, decision in
      await client.decide(session: session, ask: ask, decision: decision.harnessDecision)
        .failureWords
    }
  }

  /// `HarnessClient.decide` with a `choice` for `session`'s approval `ask`: nil when the
  /// harness took it, else why not in words. The watch calls it only for a gate whose
  /// choices the harness's summary carried (`HarnessAgentWatch.decidesChoiceInHarness`).
  private func decideChoice(_ session: HarnessSessionID) -> HarnessAgentWatch.DecideChoice {
    let client = client
    return { ask, choice in
      await client.decide(session: session, ask: ask, choice: choice).failureWords
    }
  }

  private func makeTerminal(_ session: HarnessSessionID) -> HarnessTerminalWatch {
    let client = client
    return HarnessTerminalWatch(session: session) { payload, refused in
      client.sendInput(session: session, payload: payload, refused: refused)
    }
  }

  private func makeViewer(_ session: HarnessSessionID) -> HarnessViewerWatch {
    let client = client
    let send: HarnessViewerWatch.SendInput = { payload, refused in
      client.sendInput(session: session, payload: payload, refused: refused)
    }
    let watch = HarnessViewerWatch(session: session, sendInput: send)
    watch.summaryChanged(summary(session))
    return watch
  }

  private func makeEditor(_ session: HarnessSessionID) -> HarnessEditorWatch {
    let client = client
    let send: HarnessEditorWatch.SendInput = { payload, refused in
      client.sendInput(session: session, payload: payload, refused: refused)
    }
    let watch = HarnessEditorWatch(session: session, sendInput: send)
    watch.summaryChanged(summary(session))
    return watch
  }

  // MARK: The audit log

  /// Whether the harness lists the `audit` kind in its `hello`: the Audit trail row, the banner
  /// and everything else of the audit log are left out when it doesn't (an older harness).
  var servesAudit: Bool { kinds.contains(HarnessKind.audit) }

  /// Starts the audit session, or joins the one running (one per harness), unless the
  /// phone is attached to it already or the harness doesn't serve it. Called after each
  /// `list` reply; the snapshot that comes with the attach has `AuditSession` verify the
  /// anchor (`audit-verify` for the seqs it holds).
  private func ensureAudit() {
    guard status == .online, servesAudit, !startingAudit else { return }
    if let watch = auditWatch, watch.isAttached, !watch.hasEnded { return }
    if let refusal = auditRefusal, refusal.kinds == kinds { return }
    startingAudit = true
    Task {
      defer { startingAudit = false }
      // With the phone's `client_id`, so the snapshot's chain says how far this Mac has
      // written the nanoagents' entries (`nanoSeq`); without an outbox, as before.
      let clientID = nanoAudit?.clientID
      let result = await start({
        if let clientID { return await client.startAudit(clientID: clientID) }
        return await client.startAudit()
      }) { session, _ in
        let watch = HarnessAuditWatch(session: session, audit: audit)
        watch.onNano = nanoAnswerHandler()
        audit.connect(client: client, session: session)
        auditWatch = watch
        nanoAuditInFlight = false
        nanoAuditAcknowledged = nil
        return watch
      }
      switch result {
      case .success: auditRefusal = nil
      case .failure(let failure):
        auditRefusal = (failure.message, kinds)
        auditWatch?.attachFailed(failure.message)
      }
    }
  }

  /// Sends this Mac the nanoagents' entries it hasn't written, a frame at a time (arch's
  /// `docs/audit-trail-nanoagents-design.md`): only to a harness whose chain carries
  /// `nanoSeq`, attached, with no frame out. The chain's `nanoSeq` is the Mac's cursor first
  /// (`acknowledge`, when it moved; it also lifts a counter restored from an older backup). Called on each
  /// attach and answer (`nanoAuditAnswered`) and when an entry is recorded
  /// (`AppState.sendNanoAudit`). The Mac is the pairing's host (`macID`): its windows share one
  /// log, and the harness writes each entry once however many of them send it.
  func sendNanoAudit() {
    guard let outbox = nanoAudit, let watch = auditWatch, watch.isAttached, !watch.hasEnded,
      audit.offersNano, let seq = audit.nanoSeq
    else { return }
    // Only a cursor that moved (or the first since the attach): the same one again would
    // end the wait or the halving a refusal just set.
    if seq != nanoAuditAcknowledged {
      outbox.acknowledge(pairing: macID, nanoSeq: seq)
      nanoAuditAcknowledged = seq
    }
    guard !nanoAuditInFlight, let frame = outbox.frame(for: macID) else { return }
    let entries = frame.entries.map { AuditValue(json: $0.object) }
    if audit.reportNano(clientID: frame.clientID, entries: entries) { nanoAuditInFlight = true }
  }

  /// `onNano` for a new audit watch, holding the connection weakly (the watch is the
  /// connection's): made here, not in `ensureAudit`'s task, which holds `self` strongly.
  private func nanoAnswerHandler() -> @MainActor (_ refused: String?) -> Void {
    { [weak self] refused in self?.nanoAuditAnswered(refused: refused) }
  }

  /// The harness answered a frame, or refused it whole (`refused`, its detail): the outbox
  /// waits a minute or halves the frame as the refusal says, and the rest goes on. An
  /// answer that didn't move the chain's `nanoSeq` sends nothing: unacknowledged, the outbox
  /// would give the same frame again at once, and again on each such answer (a harness
  /// fault; the next record, attach or retry sends instead).
  private func nanoAuditAnswered(refused: String?) {
    nanoAuditInFlight = false
    if let refused, let outbox = nanoAudit {
      outbox.refused(pairing: macID, detail: refused)
      nanoAuditRetry?.cancel()
      nanoAuditRetry = Task { [weak self] in
        try? await Task.sleep(for: .seconds(NanoAuditOutbox.resendDelay + 1))
        guard !Task.isCancelled else { return }
        self?.sendNanoAudit()
      }
    } else if audit.nanoSeq == nanoAuditAcknowledged {
      return
    }
    sendNanoAudit()
  }

  /// The user has looked into what the audit banner says and accepts the log as it is: the
  /// alarms go and the anchor starts again from the latest chain (saved, unless a damaged
  /// anchor file is still in place: that is `setAuditAnchorAside`'s, asked separately).
  func acceptAuditLog() {
    audit.acknowledgeAlarms()
  }

  /// The user sets the damaged anchor file aside: it is kept beside the new one, which saves
  /// what the session holds from now on. Alarms held stay until `acceptAuditLog`.
  func setAuditAnchorAside() {
    auditAnchor.setAside(saving: audit.anchor)
  }

  // MARK: The resume queue

  /// Whether the harness lists the `resume` kind in its `hello` (fx-microprotocol 5.7.0):
  /// an older harness has no queue, and no strip.
  var servesResume: Bool { kinds.contains(HarnessKinds.resume) }

  /// Joins the resume session (the harness runs it itself, one per harness; a `start` joins
  /// the one running), unless the phone is attached to it already or the harness doesn't
  /// serve it. Called after each `list` reply; the first snapshot comes with the attach.
  private func ensureResume() {
    guard status == .online, servesResume, !startingResume else { return }
    if let watch = resumeWatch, watch.isAttached, !watch.hasEnded { return }
    if let refusal = resumeRefusal, refusal.kinds == kinds { return }
    startingResume = true
    Task {
      defer { startingResume = false }
      let result = await start({ await client.startResume() }) { session, _ in
        let watch = HarnessResumeWatch(session: session, queue: resumeQueue)
        resumeQueue.connect(client: client, session: session)
        resumeWatch = watch
        return watch
      }
      switch result {
      case .success: resumeRefusal = nil
      case .failure(let failure):
        resumeRefusal = (failure.message, kinds)
        resumeWatch?.attachFailed(failure.message)
        settleAway()  // no queue to bring an agent back
      }
    }
  }

  private func makeMover(_ session: HarnessSessionID) -> HarnessMoverWatch {
    let client = client
    return HarnessMoverWatch(session: session) { payload, refused in
      client.sendInput(session: session, payload: payload, refused: refused)
    }
  }

  /// The watch a session's traffic goes to, of whichever kind.
  private func watching(_ session: HarnessSessionID) -> (any HarnessWatching)? {
    // One waiting for its agent takes nothing from the session its id names now.
    if let found = watches[session] { return found.away == nil ? found : nil }
    if let found = terminals[session] { return found }
    if let found = viewers[session] { return found }
    if let found = editors[session] { return found }
    if let found = movers[session] { return found }
    if let watch = auditWatch, watch.session == session { return watch }
    if let watch = resumeWatch, watch.session == session { return watch }
    return nil
  }

  /// `afterDetaching`: the phone is attached to the session for another watch, so it
  /// detaches first, to be sent the catch-up again.
  private func attach(_ watch: any HarnessWatching, afterDetaching: Bool = false) {
    let client = client
    (watch as? HarnessAgentWatch)?.attachAsked()
    Task {
      if afterDetaching { _ = await client.detach(session: watch.session) }
      switch await client.attachSession(watch.session) {
      case .success: watch.attached()
      case .failure(let failure):
        // Already watching it (a resumed client the harness kept) is no failure.
        let text = failure.message
        if text.hasPrefix("already attached") { watch.attached() } else { watch.attachFailed(text) }
      }
    }
  }
}

/// A session the phone watches, of any kind: what `HarnessConnection` routes to it and
/// tells it.
@MainActor
protocol HarnessWatching: AnyObject {
  var session: HarnessSessionID { get }
  var isAttached: Bool { get }
  var hasEnded: Bool { get }
  /// Why the phone couldn't watch it (the attach was refused).
  var problem: String? { get }
  func receive(_ message: HarnessMessage)
  func attached()
  func attachFailed(_ message: String)
  /// The session has ended: nil from `session-ending`, how from `session-ended`.
  func ended(_ exit: HarnessExit?)
}

extension HarnessAgentWatch: HarnessWatching {}
extension HarnessTerminalWatch: HarnessWatching {}
extension HarnessViewerWatch: HarnessWatching {}
extension HarnessEditorWatch: HarnessWatching {}
extension HarnessMoverWatch: HarnessWatching {}
extension HarnessAuditWatch: HarnessWatching {}
extension HarnessResumeWatch: HarnessWatching {}

/// The session kinds the phone knows by name.
enum HarnessKinds {
  static let agent = "agent"
  static let terminal = "terminal"
  static let mover = "mover"
  /// The window's Reports (fx-microprotocol 4.8.0): served by the harness itself, listed in
  /// its `hello`'s kinds, never shown as a session row.
  static let reports = "reports"
  /// The resume queue after a relaunch (fx-microprotocol 5.7.0): served by the harness
  /// itself, shown as the window list's strip, never as a session row.
  static let resume = HarnessKind.resume
  /// The audit log (fx-microprotocol 5.16.0): served by the harness itself at `.`, shown
  /// as the Audit row, never as a session row.
  static let audit = HarnessKind.audit
  static let viewer = "viewer"
  /// A file's editor (fx-macroharness 1.90.0): the phone opens it when the harness's `hello`
  /// lists the kind; an older hub's row stays greyed out.
  static let editor = "editor"
}

/// Where the stream's reading task puts what it reads, for the main actor to take in
/// order. Replaced on each connect (an `AsyncStream` is iterated once).
private final class Sink: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: AsyncStream<HarnessConnection.Inbound>.Continuation?

  func set(_ continuation: AsyncStream<HarnessConnection.Inbound>.Continuation?) {
    let old = lock.withLock {
      defer { self.continuation = continuation }
      return self.continuation
    }
    old?.finish()
  }

  /// Whether the item was queued for the main actor (not: there's no open stream).
  @discardableResult
  func yield(_ item: HarnessConnection.Inbound) -> Bool {
    guard case .enqueued = lock.withLock({ continuation })?.yield(item) else { return false }
    return true
  }

  /// `received` once every item queued before this one has been handled; nil when the
  /// sink closes first or the waiting task is cancelled (the app went to the background).
  func barrier() async -> Int? {
    let barrier = CountBarrier()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        barrier.wait(continuation)
        if !yield(.barrier(barrier)) { barrier.resume(nil) }
      }
    } onCancel: {
      barrier.resume(nil)
    }
  }
}

/// A count waited for once: the first `resume` wins, before or after the wait starts.
final class CountBarrier: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Int?, Never>?
  private var result: Int??

  func wait(_ continuation: CheckedContinuation<Int?, Never>) {
    let ready: Int?? = lock.withLock {
      if result == nil { self.continuation = continuation }
      return result
    }
    if let ready { continuation.resume(returning: ready) }
  }

  func resume(_ value: Int?) {
    let waiting: CheckedContinuation<Int?, Never>? = lock.withLock {
      guard result == nil else { return nil }
      result = .some(value)
      defer { continuation = nil }
      return continuation
    }
    waiting?.resume(returning: value)
  }
}

// MARK: - Reminders (scheduled prompts, scopekit 20.4.0)

extension HarnessConnection {
  /// The board's key for a microspace's location: the root is `.`, whether the harness or
  /// a group names it `.` or the empty string.
  nonisolated static func scheduleKey(_ location: String) -> String {
    location.isEmpty ? "." : location
  }

  /// An agent's reminders, by its conversation's stamp, soonest first: its reminder rows.
  func reminders(forStamp stamp: String?) -> [ScheduledPrompt] {
    guard let stamp, !stamp.isEmpty else { return [] }
    return scheduledPrompts.reminders(forStamp: stamp)
  }

  /// Whether an agent has a reminder: it lists in Active, unless it is running idle or asleep (000130).
  func hasReminders(stamp: String?) -> Bool {
    guard let stamp, !stamp.isEmpty else { return false }
    return scheduledPrompts.hasReminders(stamp: stamp)
  }

  /// Whether a reminder's detail offers Cancel: the hub's hello lists `reminders`.
  var canCancelReminders: Bool { client.canCancelReminders }

  /// Cancels an agent's reminder (`reminder-cancel`), in the agent's microspace `location`.
  /// Not answered: the microspace's new listing drops it. Nil once sent; otherwise why not.
  func cancelReminder(_ prompt: ScheduledPrompt, location: String) -> String? {
    guard status == .online else { return EmergencyStatus.notSent }
    guard canCancelReminders else { return ReminderLook.notOffered }
    client.cancelReminder(microspace: location, stamp: prompt.stamp, id: prompt.id)
    return nil
  }

  /// Whether a reminder's detail offers Turn Off and Turn On: the hub's hello lists
  /// `reminder-switch` (140744).
  var canSwitchReminders: Bool { client.canSwitchReminders }

  /// Switches an agent's reminder on or off (`reminder-enable`), in the agent's microspace
  /// `location`. Not answered: the new listing carries `enabled`. Nil once sent; otherwise why not.
  func switchReminder(_ prompt: ScheduledPrompt, on: Bool, location: String) -> String? {
    guard status == .online else { return EmergencyStatus.notSent }
    guard canSwitchReminders else { return ReminderLook.switchNotOffered }
    client.switchReminder(microspace: location, stamp: prompt.stamp, id: prompt.id, on: on)
    return nil
  }

  /// A reminder's state (140744), scopekit's one rule: Off, or Off while its agent is inactive,
  /// or On. A running agent's status is its summary's; one with no session here is the
  /// state its off row draws (`HarnessRowText.inactiveState`), Inactive when unlisted.
  func reminderState(_ prompt: ScheduledPrompt) -> ReminderState {
    if let running = agentSessions.first(where: { summary($0.session)?.conversation == prompt.stamp }),
      let summary = summary(running.session)
    {
      return prompt.state(agent: summary.agentStatus)
    }
    let conversation = inactiveConversations.first { $0.stamp == prompt.stamp }
    let agent = conversation.map(HarnessRowText.inactiveState) ?? .inactive
    return prompt.state(agent: agent, sessionRuns: false)
  }
}
