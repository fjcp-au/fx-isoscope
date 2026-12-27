import MacroHarness
import MacsSharedCore

/// Which items an agent's long-press menu shows (D1, 231939): the Mac's right-click rule, an
/// item that can't act is left out (the screen's Options keeps them greyed, as a menu bar
/// does). Plain values, so each rule is tested without drawing the menu.
enum AgentMenuPlan {
  /// What a running agent's (or terminal's) row can do now.
  struct Running: Equatable, Sendable {
    var isAgent = true
    /// A restart is under way, or the agent is ending: no Restart.
    var restartInFlight = false
    var ending = false
    var canRestart = true
    /// Sleep and Wake (the harness's `pause`, `unpause` and `resume`).
    var resumes = false
    var paused = false
    var canPause = false
    var canUnpause = false
    /// The stop items that apply now, among those the hub offers.
    var stopsThatApply: Set<AgentStopItem> = []
    var canOpenShell = false
    var canOpenUnsandboxedShell = false
    var canStayAwake = false
    var receiveMail = ReceiveMailItem(mark: nil, hasConversation: false, hasMail: false)
    /// Rename… (the hub offers it, online, and the agent has a name to change).
    var canRename = false
    /// Move to Bin (the session names a conversation).
    var canMoveToBin = false
  }

  /// A running agent's items, in the menu's order. Never Start or Archive (it runs).
  static func running(_ facts: Running) -> [AgentMenuItem] {
    var items: [AgentMenuItem] = []
    if !facts.restartInFlight, !facts.ending, !facts.isAgent || facts.canRestart {
      items.append(.restart)
    }
    if let sleepItem = sleepItem(facts) { items.append(sleepItem) }
    if !facts.ending {
      for stop in [AgentStopItem.stopAfterTurn, .carryOn, .stopNow]
      where facts.stopsThatApply.contains(stop) {
        items.append(AgentMenuItem(stop))
      }
    }
    if facts.isAgent {
      if facts.canOpenShell { items.append(.newShell) }
      if facts.canOpenUnsandboxedShell { items.append(.newUnsandboxedShell) }
    }
    if facts.canStayAwake { items.append(.keepAwake) }
    if facts.isAgent, facts.receiveMail.shows { items.append(.receiveMail) }
    if facts.isAgent, facts.canRename { items.append(.rename) }
    if facts.isAgent, facts.canMoveToBin { items.append(.moveToBin) }
    return items.sorted { $0.rank < $1.rank }
  }

  /// Sleep or Wake, the one that can act: Sleep for an awake one the harness can pause, Wake
  /// for one that resumes or is asleep and can be unpaused.
  static func sleepItem(_ facts: Running) -> AgentMenuItem? {
    let asleep = facts.resumes || facts.paused
    if !asleep, facts.canPause { return .sleep }
    if facts.resumes || (asleep && facts.canUnpause) { return .wake }
    return nil
  }

  /// What an inactive agent's row can do now.
  struct Inactive: Equatable, Sendable {
    var canStart = false
    var stopsThatApply: Set<AgentStopItem> = []
    var receiveMail = ReceiveMailItem(mark: nil, hasConversation: false, hasMail: false)
    var canRename = false
    var canMoveToBin = false
    var canArchive = false
  }

  /// An inactive agent's items, in the menu's order.
  static func inactive(_ facts: Inactive) -> [AgentMenuItem] {
    var items: [AgentMenuItem] = []
    if facts.canStart { items.append(.start) }
    for stop in [AgentStopItem.stopAfterTurn, .carryOn, .stopNow]
    where facts.stopsThatApply.contains(stop) {
      items.append(AgentMenuItem(stop))
    }
    if facts.receiveMail.shows { items.append(.receiveMail) }
    if facts.canRename { items.append(.rename) }
    if facts.canMoveToBin { items.append(.moveToBin) }
    if facts.canArchive { items.append(.archive) }
    return items.sorted { $0.rank < $1.rank }
  }

  /// Whether the agent can open another shell now (the Mac's `FolderShells.canOpen`): it is
  /// running (not ending), has shells at all (`shells` is nil from a harness without), and
  /// has fewer than four sandboxed ones open, or `!` not open.
  static func canOpenShell(shells: [HarnessShell]?, sandboxed: Bool, ending: Bool) -> Bool {
    guard !ending, let shells else { return false }
    if sandboxed { return shells.filter(\.sandboxed).count < HarnessShell.maxSandboxed }
    return !shells.contains { !$0.sandboxed }
  }
}

/// Receive Mail on an agent's row (D3, 231939), as the Mac's: a tick on the microspace's
/// recipient by hand (nominated), a dash on one that is so by default (followed), an
/// envelope otherwise.
struct ReceiveMailItem: Equatable, Sendable {
  let mark: MailRecipientMark?
  /// The row has a conversation, and its microspace has mail: a tap can nominate it (the
  /// Mac's `canDo`).
  let canNominate: Bool

  init(mark: MailRecipientMark?, hasConversation: Bool, hasMail: Bool) {
    self.mark = mark
    canNominate = hasConversation && hasMail
  }

  /// On a row: when it can act, or when it is ticked (the Mac's `showsOnRow`).
  var shows: Bool { canNominate || mark == .nominated }

  /// A ticked row has nothing more to do.
  var enabled: Bool { canNominate && mark != .nominated }

  var symbol: String {
    switch mark {
    case .nominated: "checkmark"
    case .followed: "minus"
    case nil: AgentMenuItem.receiveMail.systemImage
    }
  }

  /// What VoiceOver says for the mark, which is only a symbol.
  var accessibilityValue: String {
    switch mark {
    case .nominated: "On"
    case .followed: "On by default"
    case nil: "Off"
    }
  }
}
