import SwiftUI

/// Settings → Nanoagents → CarPlay: the speaking rate the car reads answers in, and the
/// microphone and speech permissions its listening needs (a prompt can't be answered from the
/// car's screen, so they are asked for here). The voice is in the settings file
/// (`carplay.voice` in `settings.toml`, isos-3 step 2).
struct NanoCarSettingsView: View {
  @State private var rate = CarSpeechSettings.load().rate
  @State private var allowed = CarSpeechPermission.granted
  /// What went wrong with the car's audio, newest first.
  @State private var audioLog: [String] = []
  /// The trial being shown, made when Try a Conversation is tapped (never by a view's body); the
  /// sheet is presented by this item, so its first presentation always has the trial.
  @State private var trial: CarTrial?
  private var car = CarPlayConnection.shared

  var body: some View {
    Form {
      Section {
        if allowed {
          Label("Microphone and speech recognition allowed", systemImage: "checkmark.circle")
            .foregroundStyle(.secondary)
        } else {
          Button("Allow the Microphone and Speech Recognition") {
            Task {
              await CarSpeechPermission.request()
              allowed = CarSpeechPermission.granted
            }
          }
          .accessibilityIdentifier("nano-car-allow")
        }
      } header: {
        Text("Listening")
      } footer: {
        Text("What you say is recognised on this iPhone, and only while the car conversation is open.")
      }

      Section {
        Button("Try a Conversation", systemImage: "waveform") {
          trial = .onThePhone()
        }
        .disabled(car.connected)
        .accessibilityIdentifier("nano-car-trial")
      } header: {
        Text("Trying it")
      } footer: {
        Text(
          car.connected
            ? "The car is connected and has the conversation. Disconnect it to try one here."
            : "The car's conversation, on this iPhone's own speaker and microphone: the same listening, "
              + "answers read aloud and Stop as in the car, with the words shown here.")
      }

      Section {
        VStack(alignment: .leading) {
          Text("Speaking rate")
          Slider(value: rateBinding, in: CarSpeechSettings.rates)
            .accessibilityIdentifier("nano-car-rate")
        }
      } header: {
        Text("Speaking")
      } footer: {
        Text(
          "The voice is in the settings file. "
            + "CarPlay needs Apple's approval of the voice-based conversation entitlement for this app. "
            + "Until it is approved, the car shows nothing of the app.")
      }

      if !audioLog.isEmpty {
        Section {
          ForEach(Array(audioLog.enumerated()), id: \.offset) { _, line in
            Text(line).font(.caption.monospaced())
          }
          Button("Clear the Log", role: .destructive) {
            CarAudioLog.clear()
            audioLog = []
          }
          .accessibilityIdentifier("nano-car-log-clear")
        } header: {
          Text("Car audio log")
        } footer: {
          Text("What the car's connection and audio did, newest first: the reason when it says it couldn't use the audio.")
        }
      }
    }
    .sheet(item: $trial) { CarTrialScreen(trial: $0) }
    .navigationTitle("CarPlay")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      allowed = CarSpeechPermission.granted
      audioLog = CarAudioLog.lines()
    }
  }

  /// The rate alone: the voice is saved as it is now (the settings file may have changed it).
  private var rateBinding: Binding<Float> {
    Binding(
      get: { rate },
      set: {
        rate = $0
        var settings = CarSpeechSettings.load()
        settings.rate = $0
        settings.save()
      })
  }
}
