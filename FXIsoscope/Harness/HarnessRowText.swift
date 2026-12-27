import Foundation
import MacroHarness
import MacsSharedCore

/// What a harness session's row says, from its summary (MacroHarness's
/// `HarnessSessionSummary`, fx-macroharness 0.7.0). Presentation, so it lives here rather
/// than in the package; an agent's status comes from MacsSharedCore's
/// `SessionStatusKind(harnessState:activity:held:stop:)` (`status`).
enum HarnessRowText {
  /// An agent's status from its summary, on scopekit 10.0's set (fx-agents-arch
  /// `docs/2026-11-29-agent-states-design.md`): the state and activity, then the pacer's
  /// hold (`held`, while idle, or limited with its window passed, ahead of the limit:
  /// scopekit 20.1.0, item 180610) and a stop (`stopped`, while idle, limited or asleep).
  nonisolated static func status(_ summary: HarnessSessionSummary?) -> SessionStatusKind {
    SessionStatusKind(
      harnessState: summary?.state, activity: summary?.activity, held: summary?.paceHold,
      stop: summary?.stop)
  }

  /// An agent's name, wherever the app names it away from its file's row (the agent's
  /// screen, the restart flow, the pacer, Siri, the miniature): its package folder's name
  /// (`name`), empty before the harness has sent the package (153922).
  static func title(_ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?) -> String {
    name(summary) ?? ""
  }

  /// An agent's name is its package folder's name, and nothing else (153922; fx-agents-arch
  /// `docs/designs/2026-12-07-142505-agents-tree-windows-layouts-design.md`): not MICA's
  /// conversation title, not an attached file's name. Nil before the harness has sent the
  /// package, which it does from the agent's start.
  nonisolated static func name(_ summary: HarnessSessionSummary?) -> String? {
    packageName(summary)
  }

  /// An agent's name, as `name`, but with no package in its summary (an agent newer than the
  /// harness's read, 150943) falls back to its listed conversation's display name, found as
  /// `deleteTarget` finds it. Nil when neither has it: a row of an agent newer than the
  /// phone's list stays blank until the list refreshes. A `package` wins over the list.
  nonisolated static func name(
    _ summary: HarnessSessionSummary?, among conversations: [HarnessConversation]?,
    location: String
  ) -> String? {
    if let package = packageName(summary) { return package }
    guard let stamp = summary?.conversation,
      let known = listed(stamp, at: location, among: conversations)
    else { return nil }
    return displayName(known)
  }

  /// The list's entry for an agent's conversation stamp at a location (not a copy).
  nonisolated static func listed(
    _ stamp: String, at location: String, among conversations: [HarnessConversation]?
  ) -> HarnessConversation? {
    conversations?.first { $0.isAgent(stamp: stamp) && $0.location == location }
  }

  /// A package's folder name: `sub/engineer.agent` is "engineer". A copy's or a clash's
  /// package gives its folder's name too; its notice's suffix is added by `rowTitle`.
  nonisolated static func packageName(_ summary: HarnessSessionSummary?) -> String? {
    guard let package = summary?.package else { return nil }
    var name = (package as NSString).lastPathComponent
    if name.hasSuffix(".agent") { name.removeLast(".agent".count) }
    return name.isEmpty ? nil : name
  }

  /// `title` with the list fallback (`name(_:among:location:)`).
  static func title(
    _ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?,
    among conversations: [HarnessConversation]?
  ) -> String {
    name(summary, among: conversations, location: info.location) ?? ""
  }

  /// `rowTitle` with the list fallback.
  static func rowTitle(
    _ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?,
    among conversations: [HarnessConversation]?
  ) -> String {
    let title = title(info, summary, among: conversations)
    return summary?.packageNotice?.displayName(of: title) ?? title
  }

  /// An agent row's name in the list: its `title`, with the package notice's suffix when it
  /// has one (`notes.md (lost)`, `engineer (copy)`; `docs/2026-11-27-agent-packages-design.md`,
  /// scopekit 7.15.0's `AgentPackageNotice`).
  static func rowTitle(_ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?) -> String {
    let title = title(info, summary)
    return summary?.packageNotice?.displayName(of: title) ?? title
  }

  /// An inactive row's name: the conversation's short name, with its package notice's suffix
  /// when it has one (`notes.md (lost)`), as a running agent's `rowTitle` (item 084222's lost
  /// row: the phone shows the state, and the Mac acts, D5).
  static func inactiveTitle(_ conversation: HarnessConversation) -> String {
    conversation.packageNotice?.displayName(of: conversation.short) ?? conversation.short
  }

  /// What a screen reader says of an attached agent's file: "attached to docs/notes.md", its
  /// path from the microspace's root (`attachedFilePath`), or "was attached to" once the file
  /// is gone (lost); nil for a detached agent.
  static func attachedTo(_ summary: HarnessSessionSummary?) -> String? {
    guard let path = summary?.attachedFilePath else { return nil }
    return summary?.packageNotice == .lost ? "was attached to \(path)" : "attached to \(path)"
  }

  /// The same for an attached agent not running (034800), from its `about`: nil when it has
  /// no file (detached, lost or orphaned), whose row is one of its own.
  static func attachedTo(_ conversation: HarnessConversation) -> String? {
    AttachedAgent.file(of: conversation).map { "attached to \($0)" }
  }

  /// What the phone says of a notice: the shared sentence, then what to do about it, on the
  /// Mac. The phone fixes none of them (no picker, no package moves; D5 of the one kind of
  /// agent design: Attach… and Detach are the Mac's); a clash's Rename… is the row's own.
  static func noticeWords(_ notice: AgentPackageNotice) -> String {
    switch notice {
    case .lost: "\(notice.message) Use the Mac to attach it to a file, or detach it."
    case .copy: "\(notice.message) Use the Mac to make it a new agent or move it to the Bin."
    case .clash: "\(notice.message) Rename it to give it a name of its own."
    }
  }

  /// An agent row's detail line: its state in words (`words`, the status's spoken form),
  /// then what it runs on, by display name ("Claude Code · work · large (opus-5-5)",
  /// `HarnessAgentScreen.trailSteps`), never the raw `claude-code/opus` (isos-5, isos-10,
  /// items 051920, 142724). The row keeps its `·` between them: one line of plain words,
  /// where the chain's `›` would mix two marks. The status line's lower-case labels
  /// (item 085024) are its own.
  static func detail(_ words: String, _ summary: HarnessSessionSummary?) -> String {
    let runsOn = HarnessAgentScreen.trailSteps(
      provider: summary?.provider, displayName: summary?.providerDisplayName,
      account: summary?.account, tier: summary?.tier, model: summary?.model)
    return ([words] + runsOn).joined(separator: HarnessAgentScreen.dot)
  }

  /// "started by arch, review": who started the agent, when another agent did, and its role
  /// (`other` left out). The starter is shown as the harness sends it, its address. Nil when
  /// The user started it or the harness sends no starter (an older harness), so a row and a
  /// header look as they did.
  static func startedBy(_ summary: HarnessSessionSummary?) -> String? {
    guard let summary, summary.wasStartedByAgent, let starter = summary.starter else { return nil }
    guard let role = summary.role, role != .other else { return "started by \(starter)" }
    return "started by \(starter), \(role.wire)"
  }

  /// An agent's working directory as its row shows it, after the name: nothing at the
  /// microspace's root, `docs/` below it (10 Nov: the `$/` is gone).
  static func workdir(_ cwd: String?) -> String? {
    // Absent or not in the form reads as the root (scopekit 4.0.0 dropped `orRoot`).
    let below = cwd.flatMap(WorkdirForm.normalise) ?? WorkdirForm.root
    return below == WorkdirForm.root ? nil : "\(below)/"
  }

  /// Where an agent works, said from its home, since its row stays there (item 102545,
  /// scopekit 18.1.0's `WorkingIn.words`, the Mac's Working In column): `./src/views/` below
  /// its home, `$/docs/plans/` elsewhere in the microspace; nil at home, or with no home and
  /// no package (an older harness: its row sits at its working directory). The trailing
  /// slash is scopekit 20.1.0's (item 122116).
  static func workingIn(_ summary: HarnessSessionSummary?) -> String? {
    guard let summary else { return nil }
    return WorkingIn.words(package: summary.package, home: summary.home, cwd: summary.cwd)
  }

  /// `workingIn`'s words, then each shorter cut `WorkingIn.fitted` tries, longest first
  /// (`$/docs/…/plans/`, then `$/…/plans/`): the row draws the first that fits its width, as
  /// the Mac's column cuts in the middle, keeping the start and the last folder.
  static func workingInCuts(_ words: String) -> [String] {
    var tried: [String] = []
    let last = WorkingIn.fitted(words) { tried.append($0); return false }
    if tried.last != last { tried.append(last) }
    return tried
  }

  /// Where the agent works, for a screen reader: "working in ./src/" (nil at home) when the
  /// harness sends a home or a package; else, from an older harness, `workdir`.
  static func spokenWhere(_ summary: HarnessSessionSummary?) -> String? {
    guard let summary, summary.home != nil || summary.package != nil else {
      return workdir(summary?.cwd)
    }
    return workingIn(summary).map { "working in \($0)" }
  }

  /// An agent's home as its screen's header shows it (fx-agents-arch
  /// `docs/2026-11-27-agent-home-design.md`): `Home: $/tools/fx-x/` when it isn't the
  /// microspace's root, the default; nil at the root, or with no home (an older harness).
  static func home(_ home: String?) -> String? {
    guard let form = home.flatMap(WorkdirForm.normalise), form != WorkdirForm.root else {
      return nil
    }
    return "Home: $/\(form)/"
  }

  /// A row's time, as the Mac's sidebar shows it (no seconds: "now", "4m", "2h", "3d"):
  /// "now" while it works, since the harness sends no time of its last output; else the
  /// time since it was last active; nil when that isn't known.
  static func shownTime(_ lastActive: Date?, status: SessionStatusKind, now: Date) -> String? {
    if status == .working { return "now" }
    guard let lastActive else { return nil }
    let seconds = max(0, Int(now.timeIntervalSince(lastActive)))
    switch seconds {
    case ..<60: return "now"
    case ..<3600: return "\(seconds / 60)m"
    case ..<86400: return "\(seconds / 3600)h"
    default: return "\(seconds / 86400)d"
    }
  }

  /// A limited agent's words, scopekit's (`LimitStatus.words`, 7.4.0): "Limited · until
  /// 18:20", "Limited · out of credit", "Limited · at its spending cap", or plain "Limited";
  /// nil unless the row's status is `limited` (an open approval or question decides first).
  static func limitWords(
    _ summary: HarnessSessionSummary?, status: SessionStatusKind, now: Date = Date(),
    timeZone: TimeZone = .current
  ) -> String? {
    guard status == .limited else { return nil }
    return (summary?.agentLimitStatus ?? LimitStatus(kind: .other)).words(now: now, timeZone: timeZone)
  }

  /// A row's neutral words, scopekit's (`SessionStatusKind.words`, 10.0.0), for the states
  /// its glyph alone doesn't say: "Waiting for a slot" while the pacer holds it (`held`),
  /// "Held" once a stop has taken (`stopped`), "Working · held after this turn" while a
  /// stop waits for the turn to end, "Tool running: NAME" while a named call is open (item
  /// 114834); nil for the rest. Never orange: none needs the user.
  static func noteWords(_ summary: HarnessSessionSummary?, status: SessionStatusKind) -> String? {
    let stopping = SessionStatusKind.isStopping(stop: summary?.stop)
    switch status {
    case .held, .stopped: break
    case .working where stopping: break
    case .working:
      // An open call names itself (item 114832): "Tool running: release-gate".
      guard summary?.tool == true, let call = summary?.openCall else { return nil }
      return AgentStatus.waitingOnWorker.displayName(openCall: call)
    default: return nil
    }
    return status.words(stopping: stopping, limit: nil, hold: summary?.paceHold)
  }

  /// What a screen reader says for an agent's row: its name, its file when attached, where
  /// it works (`spokenWhere`), its state and provider, its progress ("progress 3 of 7,
  /// tests") and its mail.
  static func agentLabel(
    _ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?, words: String,
    title: String? = nil
  ) -> String {
    [
      title ?? rowTitle(info, summary), attachedTo(summary), startedBy(summary),
      spokenWhere(summary), detail(words, summary),
      summary?.progress.map { "progress \($0.spoken)" },
      summary?.mail.flatMap { $0 > 0 ? "\(messages($0)) of mail" : nil },
    ].compactMap { $0 }.joined(separator: ", ")
  }

  /// A terminal row's title: its shell's folder (from OSC 7), else the session.
  static func terminalTitle(_ info: HarnessSessionInfo, _ summary: HarnessSessionSummary?)
    -> String
  {
    guard let cwd = summary?.cwd, !cwd.isEmpty else { return "Terminal \(info.session)" }
    let folder = (cwd as NSString).lastPathComponent
    return folder.isEmpty ? cwd : folder
  }

  /// A terminal row's detail line: its size, and who controls it, as seen by the client
  /// `me` (this phone's id on the stream).
  static func terminalDetail(_ summary: HarnessSessionSummary?, me: Int?) -> String {
    guard let summary, let rows = summary.rows, let cols = summary.cols else { return "terminal" }
    let who =
      switch summary.controller {
      case nil: "no one sizes it"
      case let id? where id == me: "sized by this phone"
      default: "sized by another watcher"
      }
    return "\(cols)×\(rows) · \(who)"
  }

  /// A terminal row's status, as the Mac's shell row (FXMacroscope 1.42.0): asleep while
  /// labelled paused (the wire's word), Working while a command runs, else idle; from the summary's
  /// `paused` and `running` (fx-macroharness 1.5.0; an older harness gives neither).
  static func terminalStatus(_ summary: HarnessSessionSummary?) -> SessionStatusKind {
    if summary?.paused == true { return .paused }
    if summary?.running == true { return .working }
    return .idle
  }

  /// Whether a device dismissed the notification of the ask the session has open
  /// (fx-macroharness's `dismiss`, scki 6.32.0): the summary's `dismissed` names it while
  /// it is open, and goes once it ends or another replaces it. An approval's ask is checked
  /// against the pending one; a question's has no id in the summary, so `dismissed` alone
  /// says it. The ask still waits: the row is marked, not cleared.
  static func isDismissed(_ summary: HarnessSessionSummary?) -> Bool {
    guard let summary, summary.needsAttention, let dismissed = summary.dismissed else { return false }
    if let pending = summary.pending { return pending.ask == dismissed }
    return true
  }

  /// An alert's words for a refusal: "The harness wouldn't put it to sleep: MICA is working."
  static func couldNot(_ action: String, _ refusal: String) -> String {
    let reason = refusal.hasSuffix(".") ? refusal : refusal + "."
    return "The harness wouldn’t \(action): \(reason)"
  }

  /// "1 message", "3 messages".
  static func messages(_ count: Int) -> String {
    count == 1 ? "1 message" : "\(count) messages"
  }

  /// A mail mark's title: the agent's display name from the list (`short`, the name, else a
  /// file agent's path, else its package's name), else its directory name's slug or package
  /// path, else "Agent"; never a stamp. "New agent" for a new conversation's.
  static func mailTitle(
    _ key: HarnessMailKey, among conversations: [HarnessConversation] = []
  ) -> String {
    guard let conversation = key.conversation else { return "New agent" }
    if let known = conversations.first(where: {
      $0.location == key.microspace && ($0.id == conversation || $0.isAgent(stamp: conversation))
    }) {
      return displayName(known)
    }
    return conversationName(conversation)
  }

  /// A listed conversation's name: its `short` (the display name from maha 1.165.0), guarded
  /// for an older harness, whose `short` can be the bare stamp or the full directory name.
  static func displayName(_ conversation: HarnessConversation) -> String {
    conversationName(conversation.short)
  }

  /// A mail mark's detail line: how much waits, and why, in the Mac's words:
  /// `held-elsewhere` is "active in another app"; `stopped` and `no-agent` are mail
  /// waiting with no session.
  static func mailDetail(_ waiting: HarnessMailWaiting) -> String {
    let messages = messages(waiting.count)
    switch waiting.reason {
    case .heldElsewhere: return "\(messages) waiting · active in another app"
    case .stopped, .noAgent: return "\(messages) waiting · no active agent"
    case .other(let reason): return "\(messages) waiting · \(reason)"
    }
  }

  /// An inactive conversation's words, in the Mac's: "Active in another app", else its
  /// state's name (`inactiveState`: "Failed", "Exited", "Held (has mail)", "Held",
  /// "Inactive").
  static func inactiveDetail(_ conversation: HarnessConversation) -> String {
    let state = inactiveState(conversation)
    return state == .activeElsewhere ? SessionStatusKind.elsewhere.words() : state.name
  }

  /// An inactive row's note, first on its small second line: its state's words when the
  /// listing says more than Inactive or Active elsewhere (Failed, Exited, Held, Held (has
  /// mail); agent states design, isos-2); nil otherwise.
  static func inactiveNote(_ conversation: HarnessConversation) -> String? {
    switch inactiveState(conversation) {
    case .inactive, .activeElsewhere: nil
    default: inactiveDetail(conversation)
    }
  }

  /// An inactive conversation's state (agent states design, isos-2): scopekit's one rule,
  /// `NavFacts.inactiveState`, which the listing's facts read too (082752).
  static func inactiveState(_ conversation: HarnessConversation) -> AgentStatus {
    NavFacts.inactiveState(conversation)
  }

  /// An inactive conversation's status word (`inactiveState`'s): Active elsewhere, Failed,
  /// Exited, Held (with or without mail), otherwise Inactive.
  static func inactiveStatus(_ conversation: HarnessConversation) -> SessionStatusKind {
    switch inactiveState(conversation) {
    case .activeElsewhere: .elsewhere
    case .failed: .failed
    case .exited: .exited
    case .stopped, .stoppedHasMail: .stopped
    default: .inactive
    }
  }

  /// A listed stop that shows as Held on an inactive row (item 112312): scopekit's
  /// `NavFacts.isStopped`.
  static func isStopped(_ stop: AgentStop?) -> Bool {
    NavFacts.isStopped(stop)
  }

  /// Why an inactive conversation held by another MICA can't be resumed here.
  static func activeElsewhere(_ conversation: HarnessConversation) -> String {
    "\(conversation.short) is active in another app: a MICA outside this window has it "
      + "open. Quit it there to resume it here."
  }

  /// The footnote while inactive agents are hidden: "1 inactive agent hidden", "3 inactive
  /// agents hidden".
  static func inactiveHidden(_ count: Int) -> String {
    "\(count) inactive agent\(count == 1 ? "" : "s") hidden"
  }

  /// A conversation directory's name: `2026-11-07-152536+1100-tabs` is "tabs"; a bare
  /// stamp is "Agent" (a stamp is never shown); anything else (a package's path) stays as
  /// it is.
  static func conversationName(_ stamp: String) -> String {
    let parts = stamp.split(separator: "-", maxSplits: 4, omittingEmptySubsequences: false)
    guard parts.count == 5, parts[0].count == 4, parts[3].count >= 11, parts[4].count > 0,
      parts[0].allSatisfy(\.isNumber)
    else { return isStamp(stamp) ? "Agent" : stamp }
    return String(parts[4])
  }

  /// `2026-11-07-152536+1100`: an agent's start stamp, with no slug.
  static func isStamp(_ text: String) -> Bool {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    return parts.count == 4 && parts[0].count == 4 && parts[1].count == 2
      && parts[2].count == 2 && parts[3].count >= 11
      && parts[0...2].allSatisfy { $0.allSatisfy(\.isNumber) }
  }
}
