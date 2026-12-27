/// The items of an agent's menus, its row's long press and its screen's Options, in the
/// Mac's words, order and groups (fx-agents-arch `docs/2026-12-06-isos-harmonise-design.md`,
/// harmonise isos-7; fx-macroscope's `AgentItem`), keeping only the items the phone has.
/// No item changes its name with the agent's state: Start and Restart, Sleep and Wake, Stop
/// After This Turn and Carry On are two fixed items each. The row's long press lists only
/// the ones that can act (`AgentMenuPlan`, D1 of 231939); the screen's Options greys the rest.
/// A plain value, so the list is tested without drawing it.
enum AgentMenuItem: CaseIterable, Hashable, Sendable {
  /// What the agent is doing: Start resumes an inactive agent, as a tap on its row does.
  case start, restart, sleep, wake, stopAfterTurn, carryOn, stopNow
  /// Its shells (the row's menu only): New Shell, and New Unsandboxed Shell as its own item,
  /// since touch has no ⌥ (D5, 231939).
  case newShell, newUnsandboxedShell
  /// Its settings: Keep Awake, a checkmark (`/stay-awake-on` and `-off`), and Receive Mail
  /// (a tick, a dash or none: the row's `MailRecipientMark`; D3, 231939).
  case keepAwake, receiveMail
  /// The item itself.
  case rename
  /// Removing it: Move to Bin (asking first), then Archive.
  case moveToBin, archive

  /// The menu's groups, with a divider between them (the menus redesign's merged order).
  enum MenuGroup: CaseIterable, Sendable {
    case shells, run, settings, item, removing
  }

  /// The item's place in the menu: the order of the groups, then of the cases.
  var rank: Int {
    (MenuGroup.allCases.firstIndex(of: group) ?? 0) * 100 + (Self.allCases.firstIndex(of: self) ?? 0)
  }

  var group: MenuGroup {
    switch self {
    case .start, .restart, .sleep, .wake, .stopAfterTurn, .carryOn, .stopNow: .run
    case .newShell, .newUnsandboxedShell: .shells
    case .keepAwake, .receiveMail: .settings
    case .rename: .item
    case .moveToBin, .archive: .removing
    }
  }

  var title: String {
    switch self {
    case .start: "Start"
    case .restart: "Restart"
    case .sleep: "Sleep"
    case .wake: "Wake"
    case .stopAfterTurn: AgentStopItem.stopAfterTurn.title
    case .carryOn: AgentStopItem.carryOn.title
    case .stopNow: AgentStopItem.stopNow.title
    case .newShell: "New Shell"
    case .newUnsandboxedShell: "New Unsandboxed Shell"
    case .keepAwake: "Keep Awake"
    case .receiveMail: "Receive Mail"
    case .rename: "Rename\u{2026}"
    case .moveToBin: "Move to Bin"
    case .archive: "Archive"
    }
  }

  var systemImage: String {
    switch self {
    // The Mac's `RowCommand.symbol` table (D8, 231939).
    case .start: "play"
    case .restart: "restart"
    case .sleep: "moon.zzz"
    case .wake: "sun.max"
    case .stopAfterTurn: AgentStopItem.stopAfterTurn.systemImage
    case .carryOn: AgentStopItem.carryOn.systemImage
    case .stopNow: AgentStopItem.stopNow.systemImage
    case .newShell, .newUnsandboxedShell: "terminal"
    case .keepAwake: "cup.and.saucer"
    case .receiveMail: "envelope"
    case .rename: "pencil"
    case .moveToBin: "trash"
    case .archive: "archivebox"
    }
  }

  /// The menu's item for a stop item.
  init(_ stop: AgentStopItem) {
    switch stop {
    case .stopAfterTurn: self = .stopAfterTurn
    case .carryOn: self = .carryOn
    case .stopNow: self = .stopNow
    }
  }

  /// The items of each group, in the groups' order; no empty group.
  static var groups: [[AgentMenuItem]] {
    MenuGroup.allCases.map { group in allCases.filter { $0.group == group } }
  }
}
