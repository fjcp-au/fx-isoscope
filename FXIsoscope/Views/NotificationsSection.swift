import SwiftUI

/// Settings' notifications (phone notifications, fx-macroharness 1.2.0): asking the system
/// for them, or sending the user to the Settings app once it has said no. Which windows notify
/// is in the settings file (`notifications` in `settings.toml`, isos-3 step 2); off
/// unregisters this phone with that window's harness.
struct NotificationsSection: View {
  @Environment(\.openURL) private var openURL
  private var push: PushCenter { .shared }

  var body: some View {
    Section {
      switch push.authorization {
      case .notDetermined:
        Button("Allow Notifications", systemImage: "bell.badge") {
          Task { await push.requestPermission() }
        }
      case .denied:
        Button("Turn On in the Settings App", systemImage: "gear") {
          if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
      default:
        EmptyView()
      }
    } header: {
      Text("Notifications")
    } footer: {
      Text(footer)
    }
    // Changed in the Settings app since the app opened, perhaps.
    .task { await push.refresh() }
  }

  private var footer: String {
    switch push.authorization {
    case .denied:
      "Notifications are off for FXIsoscope in the Settings app."
    default:
      "An agent asking for approval or with a question notifies the phone, even with "
        + "FXIsoscope closed, unless it's on screen here or on the Mac. Each window's "
        + "notifications are in the settings file."
    }
  }
}
