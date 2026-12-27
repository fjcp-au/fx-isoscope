import MacsSharedSwiftUI
import MacsSharedCore
import SwiftUI

extension AgentFilter {
  /// Whether the filter shows each microspace's files on disk (the harness's `browse` tree):
  /// All Files does, the dot files too with Show Hidden Files on; the others list agents only
  /// (scopekit's `listsFile`, which lists a file below All Files only when it is selected).
  var showsFileTree: Bool { self == .allFiles }

  /// The phone's filters (070313, 144916): scopekit's order, Needs attention, Active agents,
  /// All agents, All files. Selected, the Mac's fifth, left the phone's menu: with one level per
  /// screen, an agent's own screen is what Selected showed. The order has one home, scopekit.
  static let phoneFilters: [AgentFilter] = AgentFilter.allCases.filter { $0 != .selected }

  /// A filter's name on the phone, in sentence case as the mock-ups have it (070313).
  var phoneTitle: String {
    switch self {
    case .attention: "Needs attention"
    case .active: "Active agents"
    case .all: "All agents"
    case .allFiles: "All files"
    case .selected: title
    }
  }
}

/// What a list shows when its filter leaves nothing (Active with no agent running): says so,
/// and offers the next filter with something in it (All Agents, or All Files when only folders
/// are there).
struct NothingRunning: View {
  /// The filter the button chooses.
  let next: AgentFilter
  var title = "Nothing running"
  var caption = "No agent is active here."
  let show: () -> Void
  /// Set when idle agents are hidden and showing them would list something (154511): the
  /// list then offers Show Idle Agents too.
  var showIdle: (() -> Void)? = nil

  var body: some View {
    VStack(spacing: 10) {
      Text(title)
        .font(.headline)
      Text(caption)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      if let showIdle {
        Button("Show Idle Agents", action: showIdle)
          .buttonStyle(.bordered)
          .accessibilityIdentifier("nothing-running-show-idle")
      }
      Button("Show \(next.title)", action: show)
        .buttonStyle(.bordered)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 20)
    .listRowBackground(Color.clear)
    .accessibilityElement(children: .contain)
  }
}

extension AppState {
  /// The binding a shared window's filter picker edits.
  func filterBinding(window: UUID) -> Binding<AgentFilter> {
    Binding(get: { self.filter(window: window) }, set: { self.setFilter($0, window: window) })
  }

  /// The binding a shared window's Show Hidden Files toggle edits.
  func showsHiddenBinding(window: UUID) -> Binding<Bool> {
    Binding(
      get: { self.showsHidden(window: window) },
      set: { self.setShowsHidden($0, window: window) })
  }

  /// The binding a shared window's Show Idle Agents toggle edits (154511).
  func showsIdleBinding(window: UUID) -> Binding<Bool> {
    Binding(
      get: { self.showsIdle(window: window) },
      set: { self.setShowsIdle($0, window: window) })
  }
}
