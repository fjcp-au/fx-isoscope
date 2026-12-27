import MacroHarness
import SwiftUI

/// One of an agent's shells, on a screen of its own (arch backlog 20261127085858): opened
/// from the shell's row under its agent in the tree, or from a command's line in the agent's
/// transcript. It shares the agent's watch (`HarnessConnection.watch` counts the screens on
/// it), so the agent's screen and its shells' screens see one stream; an attached agent's
/// shells are its own session's, as any agent's (design 084222). The title says the
/// shell, and under it the agent and the directory the shell's last command ended in.
struct HarnessShellScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  let target: HarnessShellTarget

  /// Whether this screen holds a count on the agent's watch, from `.task` to `onDisappear`.
  @State private var watching = false

  private var harness: HarnessConnection? { state.harness(target.ref.pairingID) }
  /// The agent's watch as the connection has it now (it replaces it after FXMacroscope
  /// relaunched).
  private var watch: HarnessAgentWatch? { harness?.watches[target.ref.session] }
  /// False until the harness is up and lists the session as an agent: the screen waits for
  /// it rather than watch a viewer or an editor as one (a restored detail can open before
  /// the list comes).
  private var isListedAgent: Bool {
    harness?.sessions.first(where: { $0.session == target.ref.session })?.kind
      == HarnessKinds.agent
  }
  private var shell: HarnessShell? { watch?.shells?.first { $0.name == target.shell } }

  /// The agent's session that replaced this one in a `/restart`, or after FXMacroscope
  /// relaunched: the screen moves to the same shell of the new session.
  private var handedOver: HarnessSessionID? {
    guard let harness else { return nil }
    return harness.handovers[target.ref.session] ?? harness.relocation(of: target.ref.session)
  }

  var body: some View {
    Group {
      if let watch {
        FolderTerminalPane(watch: watch, shell: target.shell)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) { header.centredInTheBar() }
    }
    .task(id: isListedAgent) {
      guard !watching, isListedAgent, let harness else { return }
      _ = harness.watch(target.ref.session)
      watching = true
    }
    .onDisappear {
      guard watching, let harness else { return }
      watching = false
      harness.unwatch(target.ref.session)
    }
    .onChange(of: handedOver, initial: true) { _, successor in
      guard let successor else { return }
      let new = HarnessShellTarget(
        ref: HarnessSessionRef(pairingID: target.ref.pairingID, session: successor),
        shell: target.shell)
      actions.replaceDetail(.shell(target), .shell(new))
    }
  }

  /// The shell's label, and under it its agent's name and the shell's directory.
  private var header: some View {
    VStack(spacing: 0) {
      ShellLabelView(name: target.shell, label: shell?.label)
        .font(.headline)
      if let detail = Self.detail(agent: agentTitle, directory: watch?.terminal(target.shell)?.directory) {
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("shell-screen-title")
  }

  /// The agent's name (`HarnessRowText.name`): MICA's title, else an attached agent's file's.
  private var agentTitle: String? {
    HarnessRowText.name(harness?.summary(target.ref.session))
  }

  /// The header's second line: `engineer · Sources`, either half alone, or nil.
  nonisolated static func detail(agent: String?, directory: String?) -> String? {
    let parts = [agent, directory].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
