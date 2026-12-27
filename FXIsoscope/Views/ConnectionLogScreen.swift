import SwiftUI

/// Settings → Connection log: what the links to the Macs did, newest first
/// (`ConnectionLog`), with Share (the whole log as text, oldest first, for a message or a
/// note) and Clear.
struct ConnectionLogScreen: View {
  @State private var lines: [String] = []

  var body: some View {
    List {
      Section {
        if lines.isEmpty {
          Text("Nothing logged yet.").foregroundStyle(.secondary)
        }
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(line).font(.caption.monospaced()).textSelection(.enabled)
        }
      } footer: {
        Text(
          "Each window's stream opening and dropping, the Mac found unreachable, each agent's "
            + "attach, catch-up and gate with their times, and where a notification's tap went. "
            + "Newest first; Share sends it oldest first.")
      }
      if !lines.isEmpty {
        Section {
          Button("Clear the Log", role: .destructive) {
            ConnectionLog.clear()
            lines = []
          }
          .accessibilityIdentifier("connection-log-clear")
        }
      }
    }
    .navigationTitle("Connection Log")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        ShareLink(item: ConnectionLog.text()) {
          Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(lines.isEmpty)
        .accessibilityIdentifier("connection-log-share")
      }
    }
    .refreshable { lines = ConnectionLog.lines() }
    .onAppear { lines = ConnectionLog.lines() }
  }
}
