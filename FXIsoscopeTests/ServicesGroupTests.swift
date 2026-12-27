import Foundation
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The services groups (fx-agents-arch's `docs/2026-12-01-services-groups-design.md`,
/// svc-isos-1 and svc-isos-2): each group's rows, its names and keys. Its heading is a plain
/// section heading, with no roll-up or fold (the isos harmonise design, isos-6): that is
/// `WindowListUITests`'.
struct ServicesGroupTests {
  @Test func theTopGroupHoldsPacerAuditTrailAndProviders() {
    #expect(ServicesGroup.topRows(scratch: false, servesAudit: true) == [.pacer, .audit, .providers])
    #expect(
      ServicesGroup.topRows(scratch: false, servesAudit: false) == [.pacer, .providers],
      "the Audit trail only when the harness serves it")
    #expect(ServicesGroup.topRows(scratch: true, servesAudit: true).isEmpty, "none for a Scratch entry")
  }

  @Test func theMacrospaceGroupHoldsMacromailThenResuming() {
    #expect(
      ServicesGroup.macrospaceRows(scratch: false, anonymous: false, resuming: true)
        == [.macromail, .resuming])
    #expect(
      ServicesGroup.macrospaceRows(scratch: false, anonymous: false, resuming: false) == [.macromail],
      "Resuming only while the queue lists anything")
    #expect(
      ServicesGroup.macrospaceRows(scratch: false, anonymous: true, resuming: true) == [.resuming],
      "no Macromail in an anonymous window")
    #expect(
      ServicesGroup.macrospaceRows(scratch: false, anonymous: true, resuming: false).isEmpty,
      "empty, so not drawn")
    #expect(
      ServicesGroup.macrospaceRows(scratch: true, anonymous: false, resuming: true).isEmpty,
      "none for a Scratch entry")
  }

  /// Selected (item 042437) lists the selected agent alone: no services in either
  /// group; every other level keeps them.
  @Test func selectedHasNoServices() {
    #expect(ServicesGroup.topRows(scratch: false, servesAudit: true, view: .selected).isEmpty)
    #expect(
      ServicesGroup.macrospaceRows(scratch: false, anonymous: false, resuming: true, view: .selected)
        .isEmpty)
    for view in AgentFilter.allCases where view != .selected {
      #expect(
        ServicesGroup.topRows(scratch: false, servesAudit: true, view: view)
          == [.pacer, .audit, .providers], "\(view)")
      #expect(
        ServicesGroup.macrospaceRows(scratch: false, anonymous: false, resuming: true, view: view)
          == [.macromail, .resuming], "\(view)")
    }
  }

  /// Show Services off (the sidebar rows design) leaves out both groups, on every level.
  @Test func showServicesOffLeavesOutBothGroups() {
    for view in AgentFilter.allCases {
      #expect(
        ServicesGroup.topRows(scratch: false, servesAudit: true, view: view, shown: false).isEmpty,
        "\(view)")
      #expect(
        ServicesGroup.macrospaceRows(
          scratch: false, anonymous: false, resuming: true, view: view, shown: false
        ).isEmpty, "\(view)")
    }
    #expect(
      ServicesGroup.topRows(scratch: false, servesAudit: true, shown: true)
        == [.pacer, .audit, .providers], "on shows them")
  }

  /// Item 230657: both groups after the microspaces, each last at its level by its kind:
  /// Macroservices (the macrospace's last child), then Omniservices (last at the top).
  @Test func theGroupsListLastByKind() {
    #expect(ServicesGroup.listed == [.macrospace, .top])
    #expect(Set(ServicesGroup.listed) == Set(ServicesGroup.allCases), "every group, once")
  }

  /// Item 230658: Omniservices at the top level, Macroservices under the macrospace.
  @Test func theGroupsAreNamedAndKeyedApart() {
    #expect(ServicesGroup.top.title == "Omniservices")
    #expect(ServicesGroup.macrospace.title == "Macroservices")
    #expect(ServicesGroup.top.identifier == "services-group:top")
    #expect(ServicesGroup.macrospace.identifier == "services-group:macrospace")
  }
}
