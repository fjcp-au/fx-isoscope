import MacroHarness
import MacsSharedCore
import MacsSharedSwiftUI
import MicroProtocol
import SwiftUI

/// The Pacer row beside the window's Macromail (isos-1 of fx-agents-arch
/// `docs/2026-11-29-pacer-entity-design.md`): scopekit's `rowText` (`Pacer · On course · 4/6`)
/// in the text colour. Its gauge is scopekit's `PacerGaugeView`, drawn from the pacer's state
/// (`NavState.pacer`, navigation states design): Starting before the first figures, a blue
/// outline when off, a disc in the state's colour when on; no badge, no fade. Its long-press menu is the
/// Pace menu (`PaceMenuItems`).
struct PacerRowView: View {
  let pane: PacerPane
  /// The row's navigation state, from the window's `pacing` (nil before the first).
  let state: NavState

  static let symbol = PacerGaugeView.symbolName

  var body: some View {
    Label {
      Text(pane.rowText).lineLimit(1)
    } icon: {
      PacerGaugeView(look: state.look)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(pane.rowText), \(state.name)")
  }

  /// The row's state: scopekit's Pacer table, read from the window's last `pacing` event.
  static func state(_ pacing: Pacing?) -> NavState { .pacer(pacing) }
}

/// The Pace menu's items (moved from the gauges' old Pace line): the policies (the chosen one
/// ticked), Override with a submenu per policy (each with its lengths; the chosen policy's left
/// out, as an override of it changes nothing), and Back to Policy while an override stands.
/// A choice is sent as `pacing-set`; every item is disabled while the pane's menu isn't.
enum PaceMenuItems {
  /// The override groups the menu shows: every policy's but the one already chosen.
  static func overrideGroups(_ menu: PaceMenu, policy: PacePolicy?) -> [PaceMenu.OverrideGroup] {
    menu.overrides.filter { $0.choice.policy != policy }
  }

  @MainActor @ViewBuilder
  static func items(_ pane: PacerPane, policy: PacePolicy?, send: @escaping (PacingChange) -> Void)
    -> some View
  {
    let menu = pane.menu
    Group {
      Section {
        ForEach(menu.policies, id: \.title) { item in button(item, send: send) }
      }
      overrides(menu, policy: policy, send: send)
      if let back = menu.back {
        Section { button(back, send: send) }
      }
    }
    .disabled(!pane.menuEnabled)
  }

  /// The Override submenu, each group a menu of its lengths.
  @MainActor @ViewBuilder
  static func overrides(_ menu: PaceMenu, policy: PacePolicy?, send: @escaping (PacingChange) -> Void)
    -> some View
  {
    Menu(PaceMenu.overrideTitle) {
      ForEach(overrideGroups(menu, policy: policy), id: \.title) { group in
        Menu {
          ForEach(group.items, id: \.title) { item in button(item, send: send) }
        } label: {
          if group.isCurrent { Label(group.title, systemImage: "checkmark") } else { Text(group.title) }
        }
      }
    }
  }

  @MainActor
  static func button(_ item: PaceMenu.Item, send: @escaping (PacingChange) -> Void) -> some View {
    Button {
      send(item.change)
    } label: {
      if item.isCurrent { Label(item.title, systemImage: "checkmark") } else { Text(item.title) }
    }
  }
}

/// The window's Pacer screen: everything its pacer knows, in scopekit's words and sections
/// (Slots, Windows, Reserve, Accounts), with the policies to choose from; redrawn each minute,
/// so the ages and the time left stay true. Before a `pacing` event, or under an older
/// harness, scopekit's `emptyText` instead. Accounts are shown, not switched.
struct PacerScreen: View {
  @Environment(AppState.self) private var state
  let ref: HarnessPacerRef

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  var body: some View {
    TimelineView(.everyMinute) { context in
      List {
        if let harness {
          content(
            harness.pacerPane(limits: state.usageLimits, spends: state.usageSpends, now: context.date),
            harness: harness)
        }
      }
    }
    .textCase(nil)
    .navigationTitle(PacerPane.title)
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier("pacer-screen")
  }

  @ViewBuilder private func content(_ pane: PacerPane, harness: HarnessConnection) -> some View {
    if let empty = pane.emptyText {
      Section {
        Text(empty).foregroundStyle(.secondary).accessibilityIdentifier("pacer-empty")
      }
    } else {
      Section {
        ForEach([pane.giveWayNote].compactMap { $0 }, id: \.self) { note in
          Text(note).font(.footnote).foregroundStyle(.secondary)
        }
        Label {
          Text(pane.headline ?? pane.rowText)
            .font(.headline)
            .foregroundStyle(pane.isStopped ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary))
        } icon: {
          Image(systemName: PacerRowView.symbol)
        }
        .accessibilityIdentifier("pacer-headline")
        ForEach(Self.notesUnder(pane), id: \.self) { note in
          Text(note).font(.footnote).foregroundStyle(.secondary)
        }
      }
      if pane.menuEnabled { policy(pane, harness: harness) }
      ForEach(pane.sections, id: \.self) { section in
        Section(section.title) { sectionRows(section, pane: pane, harness: harness) }
      }
    }
  }

  /// The notes under the headline, in order: the pacer's latest account switch (isos-12, item
  /// 213420, fx-agents-arch `docs/2026-12-02-pacer-switches-accounts-design.md`), then the
  /// override. Each is scopekit's words, as the Mac's `notes`; the policy that gave way stays
  /// above the headline.
  static func notesUnder(_ pane: PacerPane) -> [String] {
    [pane.switchNote, pane.overrideNote].compactMap { $0 }
  }

  /// The policies as rows (the one chosen ticked), the override lengths as a menu, and Back to
  /// Policy while an override stands: the row's long-press menu, laid out.
  private func policy(_ pane: PacerPane, harness: HarnessConnection) -> some View {
    let send: (PacingChange) -> Void = { harness.setPacing($0) }
    return Section("Policy") {
      ForEach(pane.menu.policies, id: \.title) { item in PaceMenuItems.button(item, send: send) }
      PaceMenuItems.overrides(pane.menu, policy: harness.pacing?.policy, send: send)
      if let back = pane.menu.back { PaceMenuItems.button(back, send: send) }
    }
  }

  @ViewBuilder
  private func sectionRows(_ section: PacerPane.Section, pane: PacerPane, harness: HarnessConnection)
    -> some View
  {
    switch section {
    case .slots:
      rows(pane.slotRows)
      ForEach(harness.heldForPace, id: \.session) { info in
        DetailLink(.agent(HarnessSessionRef(pairingID: harness.id, session: info.session))) {
          Text(HarnessRowText.title(info, harness.summaries[info.session]))
        }
      }
    case .windows:
      ForEach(Array(pane.windowRows.enumerated()), id: \.offset) { _, row in
        VStack(alignment: .leading, spacing: 2) {
          Text(row.label).fontWeight(row.isLimiting ? .semibold : .regular)
          Text(
            [row.used, row.target, row.projected, row.resets, row.slots, row.reason]
              .filter { !$0.isEmpty }.joined(separator: " · ")
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }
    case .reserve:
      rows(pane.reserveRows)
    case .accounts:
      ForEach(Array(pane.accountRows.enumerated()), id: \.offset) { _, account in
        accountRow(account)
      }
    }
  }

  private func rows(_ rows: [PacerPane.Row]) -> some View {
    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
      LabeledContent(row.label, value: row.value)
    }
  }

  private func accountRow(_ account: PacerPane.AccountRow) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Image(systemName: account.isActive ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(account.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .accessibilityLabel("Active")
          .accessibilityHidden(!account.isActive)
        Text(account.shown).fontWeight(.medium)
        if let age = account.age { Text(age).font(.caption).foregroundStyle(.tertiary) }
      }
      ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
        Text("\(window.label) \(window.words)")
          .font(.footnote)
          .foregroundStyle(window.isLimited ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
      }
      if let note = account.note {
        Text(note).font(.caption).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("pacer-account:" + account.name)
  }
}
