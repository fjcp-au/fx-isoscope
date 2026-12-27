import SwiftUI
import UIKit

/// Settings › Locator (081549; named for the doer, 134429): the switch, Share Location with Agents (on by default), and
/// what the agents see. iPhone only: an iPad never reports a place, so it has no section.
struct LocationSection: View {
  @Environment(AppState.self) private var state
  @Environment(\.openURL) private var openURL

  var body: some View {
    @Bindable var place = state.placeReporter
    Section {
      Toggle("Share Location with Agents", isOn: $place.enabled)
        .accessibilityIdentifier("settings-share-location")
      LabeledContent("Agents see:") {
        Text(Self.words(place.agentsSee()))
          .multilineTextAlignment(.trailing)
          .accessibilityIdentifier("settings-agents-see")
      }
      if place.enabled, place.authorization == .denied {
        Button("Open Settings") {
          if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
      }
    } header: {
      Text("Locator")
    } footer: {
      Text(
        "While FXIsoscope is open, your agents on the Mac and on this iPhone are told where "
          + "you are, when it is new to them. The Mac takes it only from the iPhone you chose there.")
    }
  }

  /// The "Agents see:" line in words.
  static func words(_ seen: PlaceReporter.AgentsSee) -> String {
    switch seen {
    case .place(let place): PlaceRules.words(place)
    case .off: "Nothing: sharing is off"
    case .notAllowed: "Not allowed in Settings"
    case .notConnected: "Nothing: FXIsoscope isn't connected"
    case .notTheSource: "Nothing: this device isn't the Mac's location source"
    case .noSourceYet: "Nothing: the Mac hasn't chosen a source yet"
    case .needsNewerMac: "Needs a newer FXMacroscope"
    case .waiting: "Waiting for the location"
    }
  }
}
