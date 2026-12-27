import MacsSharedSwiftUI
import SwiftUI
import UIKit

/// The iPad's layout (arch backlog 20261108233411): the list (a shared window's sessions)
/// in a sidebar, and the session picked in it beside it,
/// as FXMacroscope has it. Only on an iPad at regular width: an iPad in Split View or Slide
/// Over at compact width, and every iPhone, keep the phone's one stack, so the iPhone's UI
/// is as it was (a Max in landscape is regular width, but still a phone).
enum SplitLayout {
  static func applies(
    idiom: UIUserInterfaceIdiom, sizeClass: UserInterfaceSizeClass?
  ) -> Bool {
    idiom == .pad && sizeClass == .regular
  }

  /// This device, now.
  @MainActor static func applies(sizeClass: UserInterfaceSizeClass?) -> Bool {
    applies(idiom: UIDevice.current.userInterfaceIdiom, sizeClass: sizeClass)
  }
}

/// What the detail pane shows beside the sidebar: a session (a viewer's file too), one of an
/// agent's shells or reminders, or the window's Mailer, Pacer, Providers, Auditor or Resumer
/// view; or a nano conversation ("On this iPhone").
enum DetailRoute: Hashable, Sendable {
  case nano(NanoRef)
  case agent(HarnessSessionRef)
  /// One of an agent's shells, opened from its row under the agent in the tree
  /// (arch backlog 20261127085858).
  case shell(HarnessShellTarget)
  case viewer(HarnessViewerRef)
  case editor(HarnessEditorRef)
  case macromail(HarnessMacromailRef)
  case pacer(HarnessPacerRef)
  case providers(HarnessProvidersRef)
  case audit(HarnessAuditRef)
  case resuming(HarnessResumeRef)
  /// One of an agent's reminders, from its row under the agent's.
  case reminder(HarnessReminderRef)

  /// Pushes it onto the phone's stack, as its own type, so the stack's destinations show it.
  func append(to path: inout NavigationPath) {
    switch self {
    case .nano(let ref): path.append(ref)
    case .agent(let ref): path.append(ref)
    case .shell(let target): path.append(target)
    case .viewer(let ref): path.append(ref)
    case .editor(let ref): path.append(ref)
    case .macromail(let ref): path.append(ref)
    case .pacer(let ref): path.append(ref)
    case .providers(let ref): path.append(ref)
    case .audit(let ref): path.append(ref)
    case .resuming(let ref): path.append(ref)
    case .reminder(let ref): path.append(ref)
    }
  }

  /// Its screen, as the phone's stack shows it.
  @MainActor @ViewBuilder var screen: some View {
    switch self {
    case .nano(let ref): NanoConversationScreen(id: ref.id)
    case .agent(let ref): HarnessAgentScreen(ref: ref)
    case .shell(let target): HarnessShellScreen(target: target)
    case .viewer(let ref): HarnessViewerScreen(ref: ref)
    case .editor(let ref): HarnessEditorScreen(ref: ref)
    case .macromail(let ref): MacromailScreen(ref: ref)
    case .pacer(let ref): PacerScreen(ref: ref)
    case .providers(let ref): ProvidersScreen(ref: ref)
    case .audit(let ref): AuditScreen(ref: ref)
    case .resuming(let ref): ResumingScreen(ref: ref)
    case .reminder(let ref): ReminderScreen(ref: ref)
    }
  }

  /// The shared window it belongs to, for its colour (`windowColorBar`); none for a nano
  /// conversation, which is the phone's own.
  var window: UUID? {
    switch self {
    case .nano: nil
    case .agent(let ref): ref.pairingID
    case .shell(let target): target.ref.pairingID
    case .viewer(let ref): ref.pairingID
    case .editor(let ref): ref.pairingID
    case .macromail(let ref): ref.pairingID
    case .pacer(let ref): ref.pairingID
    case .providers(let ref): ref.pairingID
    case .audit(let ref): ref.pairingID
    case .resuming(let ref): ref.pairingID
    case .reminder(let ref): ref.pairingID
    }
  }
}

/// Where the user was in a shared window: the phone's stack, or on the iPad the sidebar's
/// stack and the session beside it, and the level screens on it. Kept per window
/// (`WindowStacks`).
struct WindowPlace {
  var path = NavigationPath()
  var sidebar = NavigationPath()
  var detail: DetailRoute?
  var levels = LevelStack()
}

/// A row that opens a session: on the phone a link pushing it, as before; on
/// the iPad a row that shows it beside the sidebar, highlighted while it's there. Its
/// chevron column (`RowColumns`): the phone's ›, drawn in place of the system's so it lines
/// up with the microspace rows' fold chevrons; empty on the iPad, which has none.
struct DetailLink<Label: View>: View {
  @Environment(\.sharedWindowActions) private var actions
  let route: DetailRoute
  @ViewBuilder let label: () -> Label

  init(_ route: DetailRoute, @ViewBuilder label: @escaping () -> Label) {
    self.route = route
    self.label = label
  }

  /// Whether a row for `route` shows as selected while `selected` is beside the sidebar.
  nonisolated static func isLit(_ route: DetailRoute, selected: DetailRoute?) -> Bool {
    selected == route
  }

  private var lit: Bool { Self.isLit(route, selected: actions.selected) }

  var body: some View {
    if actions.isSplit {
      Button {
        actions.openDetail(route)
      } label: {
        HStack(spacing: RowColumns.spacing) {
          label().frame(maxWidth: .infinity, alignment: .leading)
          RowChevron(shown: false)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .listRowBackground(lit ? Color.standardBlue.opacity(0.2) : nil)
      .accessibilityAddTraits(lit ? .isSelected : [])
    } else {
      Group {
        switch route {
        case .nano(let ref): NavigationLink(value: ref, label: chevroned)
        case .agent(let ref): NavigationLink(value: ref, label: chevroned)
        case .shell(let target): NavigationLink(value: target, label: chevroned)
        case .viewer(let ref): NavigationLink(value: ref, label: chevroned)
        case .editor(let ref): NavigationLink(value: ref, label: chevroned)
        case .macromail(let ref): NavigationLink(value: ref, label: chevroned)
        case .pacer(let ref): NavigationLink(value: ref, label: chevroned)
        case .providers(let ref): NavigationLink(value: ref, label: chevroned)
        case .audit(let ref): NavigationLink(value: ref, label: chevroned)
        case .resuming(let ref): NavigationLink(value: ref, label: chevroned)
        case .reminder(let ref): NavigationLink(value: ref, label: chevroned)
        }
      }
      .navigationLinkIndicatorVisibility(.hidden)
    }
  }

  /// The phone's label: the row, then its › in the chevron column.
  private func chevroned() -> some View {
    HStack(spacing: RowColumns.spacing) {
      label().frame(maxWidth: .infinity, alignment: .leading)
      RowChevron()
    }
  }
}

/// The detail pane with nothing picked yet.
struct DetailPlaceholder: View {
  var body: some View {
    ContentUnavailableView {
      Label("No Agent Open", systemImage: "sidebar.left")
    } description: {
      Text("Pick an agent in the navigation column to watch and answer it here.")
    }
    .accessibilityIdentifier("detail-placeholder")
  }
}

extension View {
  /// On the iPad, Return on a hardware keyboard sends (Shift-Return still makes a new
  /// line). Nothing changes on the phone, where Return in a message makes a new line.
  func returnSends(_ send: @escaping () -> Void) -> some View {
    modifier(ReturnSends(send: send))
  }
}

private struct ReturnSends: ViewModifier {
  let send: () -> Void

  func body(content: Content) -> some View {
    if UIDevice.current.userInterfaceIdiom == .pad {
      content.onKeyPress(.return, phases: .down) { press in
        guard !press.modifiers.contains(.shift) else { return .ignored }
        send()
        return .handled
      }
    } else {
      content
    }
  }
}
