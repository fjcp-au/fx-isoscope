import Foundation
import Observation

/// "Try a conversation": the car's `CarVoiceLoop` run on the phone's own speaker and microphone,
/// from Settings → Nanoagents → CarPlay. It is how the voice loop is tried on a device without a
/// car (and before Apple approves the entitlement), and the hardest case for echo. The same
/// loop, the same conversations (they carry the car mark), the same spoken answers; the screen
/// also shows the words heard and the conversation, which the car never does.
@MainActor
@Observable
final class CarTrial {
  private(set) var state: CarVoiceState = .idle
  /// The words heard so far in the turn being listened to.
  private(set) var heard = ""
  /// The conversation in use, for the transcript.
  private(set) var session: NanoChatSession?
  /// Whether the trial has been started (and not ended since).
  private(set) var running = false

  @ObservationIgnored private let loop: CarVoiceLoop
  @ObservationIgnored private let agents: NanoAgents
  @ObservationIgnored private let car: CarPlayConnection

  init(agents: NanoAgents, loop: CarVoiceLoop, car: CarPlayConnection = .shared) {
    self.agents = agents
    self.loop = loop
    self.car = car
  }

  /// A trial on the phone's speech, with the app's nanoagents.
  static func onThePhone(agents: NanoAgents = .shared) -> CarTrial {
    CarTrial(
      agents: agents,
      loop: CarVoiceLoop(
        recognizer: AppleSpeechRecognizer(), synthesizer: AppleSpeechSynthesizer(), audio: AppleCarAudioSession(),
        notes: CarNotes.shared,
        newAnswerer: { agents.newCarSession() }, resumeAnswerer: { agents.carSession(id: $0) }))
  }

  /// A new conversation, listening at once. Refused while the car is connected (it has the
  /// audio), and while one is running.
  func start() {
    guard !running, !car.connected else { return }
    running = true
    car.trial = self
    loop.onState = { [weak self] state in self?.changed(state) }
    loop.onHeard = { [weak self] words in self?.heard = words }
    loop.begin()
  }

  /// Ends the conversation and lets the audio go; the screen calls it as it closes, and when
  /// the app leaves the foreground. Ending an ended trial does nothing.
  func end() {
    guard running else { return }
    loop.onState = nil
    loop.onHeard = nil
    loop.end()
    state = .ended
    heard = ""
    running = false
  }

  func stop() { loop.stop() }
  /// Talk: listens again after a pause, or starts a new conversation after the trial ended.
  func talk() {
    if running { loop.talk() } else { start() }
  }
  func retry() { loop.retry() }

  /// The trial's words for a state, as the car's voice control shows them.
  var title: String {
    switch state {
    case .idle: "Tap Talk to speak"
    case .listening: "Listening…"
    case .thinking: "Thinking…"
    case .speaking: "Speaking…"
    case .failed(let words): words
    case .ended: "Ended"
    }
  }

  private func changed(_ state: CarVoiceState) {
    self.state = state
    session = loop.conversationID.flatMap { agents.session(id: $0) } ?? session
    if state == .listening { heard = "" }
  }
}

/// A sheet is presented by item (`NanoCarSettingsView`), so the trial is there on its first presentation.
extension CarTrial: Identifiable {}
