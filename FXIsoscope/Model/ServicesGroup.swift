import Foundation
import MacsSharedCore

/// A services group: a section of a window's service rows under a plain heading, with no icon,
/// roll-up or fold (fx-agents-arch's `docs/2026-12-06-isos-harmonise-design.md`, isos-6;
/// item 031111). The Mac draws its group folders as rows; the phone, as section headings.
/// `ServicesGroup`, not "group": the phone already calls a microspace's heading its group row.
enum ServicesGroup: String, CaseIterable, Sendable {
  /// "Omniservices", the same in every window: Pacer, Audit trail and Providers (svc-isos-1;
  /// item 230658).
  case top
  /// "Macroservices", the macrospace's own: Macromail and Resuming (svc-isos-2; item 230658).
  case macrospace

  /// The service rows, each one the list draws in a group.
  enum Row: String, Equatable, Sendable {
    case pacer, audit, providers, macromail, resuming
  }

  /// The heading's name (the user, item 230658); the phone has no nesting, so the two names tell
  /// them apart.
  var title: String {
    switch self {
    case .top: "Omniservices"
    case .macrospace: "Macroservices"
    }
  }

  /// The groups' order, after everything else in the list (item 230657): each is last at its
  /// level, by its kind, never its name. Macroservices is the macrospace's last child, and
  /// Omniservices is last at the top, after the macrospace; the phone's flat list draws them
  /// in that order, below the microspaces.
  static let listed: [ServicesGroup] = [.macrospace, .top]

  /// The heading's accessibility identifier.
  var identifier: String { "services-group:" + rawValue }

  /// The top group's rows, in order: Pacer, Audit trail (only when the harness serves the
  /// audit log) and Providers. None for a Scratch entry, which shows none of these rows;
  /// the phone has no Location row. None under Selected (item 042437), which lists the selected
  /// agent alone, or with Show Services off (`shown`, `AppState.showsServices`).
  static func topRows(
    scratch: Bool, servesAudit: Bool, view: AgentFilter = .standard, shown: Bool = true
  ) -> [Row] {
    guard shown, !scratch, view != .selected else { return [] }
    return [.pacer] + (servesAudit ? [.audit] : []) + [.providers]
  }

  /// The macrospace group's rows, in order (svc-isos-2): Macromail (none for an anonymous
  /// window, which has no mail) and Resuming (only while the queue lists anything). None for
  /// a Scratch entry, under Selected, or with Show Services off. Empty for an anonymous window
  /// with nothing to resume: no section then.
  static func macrospaceRows(
    scratch: Bool, anonymous: Bool, resuming: Bool, view: AgentFilter = .standard,
    shown: Bool = true
  ) -> [Row] {
    guard shown, !scratch, view != .selected else { return [] }
    return (anonymous ? [] : [.macromail]) + (resuming ? [.resuming] : [])
  }
}
