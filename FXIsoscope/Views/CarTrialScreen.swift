import NanoChat
import SwiftUI

/// "Try a conversation": the car's voice loop on the phone, with the state, the words heard
/// and the conversation shown (the car shows none of it). Closing it ends the conversation, and
/// so does leaving the app (the microphone isn't kept in the background): Talk starts a new one
/// on return. The trial is made by whoever shows the screen, once, never by its body.
struct CarTrialScreen: View {
  @State private var trial: CarTrial
  @State private var allowed = CarSpeechPermission.granted
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  init(trial: CarTrial) { _trial = State(initialValue: trial) }

  var body: some View {
    NavigationStack {
      VStack(spacing: 16) {
        if allowed {
          transcript
          status
          buttons
        } else {
          ContentUnavailableView(
            "Allow the microphone",
            systemImage: "mic.slash",
            description: Text("Allow the microphone and speech recognition, then try again."))
          Button("Allow the Microphone and Speech Recognition") {
            Task {
              await CarSpeechPermission.request()
              allowed = CarSpeechPermission.granted
              if allowed { trial.start() }
            }
          }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("nano-trial-allow")
        }
      }
      .padding()
      .navigationTitle("Try a Conversation")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("End") { end() }.accessibilityIdentifier("nano-trial-end")
        }
      }
    }
    .onAppear { if allowed { trial.start() } }
    .onDisappear { trial.end() }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { trial.end() }
    }
    .onChange(of: CarPlayConnection.shared.connected) { _, connected in
      if connected { end() }
    }
    .interactiveDismissDisabled()
  }

  private func end() {
    trial.end()
    dismiss()
  }

  // MARK: The screen

  private var transcript: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(trial.session?.conversation.messages ?? []) { message in
          Text(message.text)
            .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
            .foregroundStyle(message.role == .user ? .secondary : .primary)
        }
        if let streaming = trial.session?.streamingText, !streaming.isEmpty {
          Text(streaming).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .frame(maxHeight: .infinity)
    .accessibilityIdentifier("nano-trial-transcript")
  }

  private var status: some View {
    VStack(spacing: 4) {
      Text(trial.title)
        .font(.headline)
        .accessibilityIdentifier("nano-trial-state")
      if trial.state == .listening, !trial.heard.isEmpty {
        Text(trial.heard).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder
  private var buttons: some View {
    HStack {
      switch trial.state {
      case .listening: EmptyView()
      case .thinking, .speaking:
        Button("Stop", systemImage: "stop.fill") { trial.stop() }
          .accessibilityIdentifier("nano-trial-stop")
      case .failed:
        Button("Retry", systemImage: "arrow.clockwise") { trial.retry() }
          .accessibilityIdentifier("nano-trial-retry")
      case .idle, .ended:
        // Idle after a pause; ended after the app left the foreground.
        Button("Talk", systemImage: "mic.fill") { trial.talk() }
          .accessibilityIdentifier("nano-trial-talk")
      }
    }
    .buttonStyle(.bordered)
  }
}
