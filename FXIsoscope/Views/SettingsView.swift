import SwiftUI
import UIKit

/// The gear's sheet: the shared windows (swipe to forget one), adding another, the
/// editor context, the location (on an iPhone), the settings file (`settings.toml`, which holds the rest), the nanoagents'
/// providers and keys, the notifications' permission, the app's version, and the connection log.
struct SettingsView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @State private var pairing = false
  @AppStorage(EditorContextSetting.key) private var sendsEditorContext = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(state.harnessMacs) { mac in
            ForEach(mac.windows) { harness in
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  HarnessStatusDot(status: harness.status)
                  Text(harness.name).font(.body.weight(.medium))
                }
                Text("\(mac.name) · \(harness.pairing.hostName)")
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
              .swipeActions {
                Button("Forget", role: .destructive) { state.forget(harness) }
              }
            }
          }
          Button("Add a Shared Window", systemImage: "qrcode.viewfinder") { pairing = true }
        } header: {
          Text("Shared Windows")
        } footer: {
          Text(
            "Swipe to forget a window. Forgetting one leaves it: agents only this phone "
              + "was watching end. If a window is shared again with a new token, scan its "
              + "new QR code: it replaces the old pairing.")
        }
        Section {
          Toggle("Send the open file with messages", isOn: $sendsEditorContext)
            .accessibilityIdentifier("settings-editor-context")
        } header: {
          Text("Editor")
        } footer: {
          Text(
            "A message to an agent of the same project carries the file the phone's editor "
              + "was last in, with its selection, as a chip over the message field. Off by default, "
              + "as on the Mac.")
        }
        if state.placeReporter.reports { LocationSection() }
        Section {
          NavigationLink("Settings File") { PhoneSettingsEditorScreen(settings: state.phoneSettings) }
            .accessibilityIdentifier("settings-file")
        } footer: {
          Text(
            "settings.toml holds the rest: the Live Activity, each window's notifications, which "
              + "answers from agents on this iPhone notify, the providers' kinds and models, and the car's voice. "
              + "An agent on this iPhone can change them too.")
        }
        NanoSettingsSection()
        // Switches to find the title judder's cause (145432); the next release removes them.
        TitleJudderDiagnosticsSection()
        // There with no window paired too (1.33.0); never in the demo, which leaves the
        // system's notifications alone.
        if !state.isDemo { NotificationsSection() }
        Section("About") {
          LabeledContent("Version", value: AppVersion.current)
          NavigationLink("Connection Log") { ConnectionLogScreen() }
            .accessibilityIdentifier("settings-connection-log")
        }
      }
      .textCase(nil)
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .sheet(isPresented: $pairing) { PairingSheet() }
    }
  }
}
