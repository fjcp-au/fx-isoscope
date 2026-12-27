import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// "Try a conversation": the phone's trial of the car's loop, driven by the loop's fakes.
@MainActor
struct CarTrialTests {
  let recognizer = FakeRecognizer()
  let synthesizer = FakeSynthesizer()
  let audio = FakeAudio()
  let trial: CarTrial
  let loop: CarVoiceLoop

  init() {
    let answerer = FakeAnswerer()
    let loop = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio,
      newAnswerer: { answerer }, resumeAnswerer: { _ in answerer })
    self.loop = loop
    let agents = NanoAgents(
      store: NanoStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("fx-trial-tests-\(UUID().uuidString)", isDirectory: true)),
      keys: MemoryNanoKeys())
    trial = CarTrial(agents: agents, loop: loop)
  }

  @Test func startingListensAtOnce() {
    trial.start()
    #expect(trial.running)
    #expect(trial.state == .listening)
    #expect(trial.title == "Listening…")
    #expect(audio.activations == 1)
  }

  @Test func theWordsHeardAreShownAndClearedForTheNextTurn() {
    trial.start()
    recognizer.emit(.partial("what is"))
    #expect(trial.heard == "what is")
    recognizer.emit(.finished("what is two plus two"))
    #expect(trial.state == .thinking)
    #expect(trial.title == "Thinking…")
  }

  @Test func aFailureShowsItsWords() {
    trial.start()
    recognizer.emit(.failed("Allow the microphone."))
    #expect(trial.state == .failed("Allow the microphone."))
    #expect(trial.title == "Allow the microphone.")
  }

  @Test func startingTwiceDoesNotBeginASecondConversation() {
    trial.start()
    trial.start()
    #expect(recognizer.starts == 1)
  }

  @Test func endingLetsGoOfEverything() {
    trial.start()
    trial.end()
    #expect(!trial.running)
    #expect(trial.state == .ended)
    #expect(loop.state == .ended)
    #expect(audio.deactivations == 1)
    #expect(trial.heard == "")
    // Nothing the old turn hears reaches the screen.
    recognizer.emit(.partial("late"))
    #expect(trial.heard == "")
  }

  @Test func endWhileListeningStopsTheRecogniserAndDeactivatesTheAudio() {
    trial.start()
    #expect(trial.state == .listening)
    trial.end()
    #expect(recognizer.stops >= 1)
    #expect(audio.deactivations == 1)
    #expect(loop.state == .ended)
  }

  @Test func endingTwiceLetsGoOnlyOnce() {
    trial.start()
    trial.end()
    trial.end()
    #expect(audio.deactivations == 1)
    #expect(recognizer.stops == 1)
  }

  @Test func talkAfterTheEndStartsANewConversation() {
    trial.start()
    trial.end()
    trial.talk()
    #expect(trial.running)
    #expect(trial.state == .listening)
    #expect(recognizer.starts == 2)
  }

  @Test func theTrialIsRefusedWhileTheCarIsConnected() {
    let answerer = FakeAnswerer()
    let loop = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio,
      newAnswerer: { answerer }, resumeAnswerer: { _ in answerer })
    let agents = NanoAgents(
      store: NanoStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("fx-trial-tests-\(UUID().uuidString)", isDirectory: true)),
      keys: MemoryNanoKeys())
    let car = CarPlayConnection(connected: true)
    let refused = CarTrial(agents: agents, loop: loop, car: car)
    refused.start()
    #expect(!refused.running)
    #expect(recognizer.starts == 0)
    #expect(audio.activations == 0)
    car.connected = false
    refused.start()
    #expect(refused.running)
    #expect(recognizer.starts == 1)
  }

  /// The car connecting during a trial ends it before the connection call returns, so the
  /// audio session is let go before the car's own loop activates it.
  @Test func aCarThatConnectsDuringATrialEndsItAtOnce() {
    let answerer = FakeAnswerer()
    let loop = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio,
      newAnswerer: { answerer }, resumeAnswerer: { _ in answerer })
    let agents = NanoAgents(
      store: NanoStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("fx-trial-tests-\(UUID().uuidString)", isDirectory: true)),
      keys: MemoryNanoKeys())
    let car = CarPlayConnection()
    let running = CarTrial(agents: agents, loop: loop, car: car)
    running.start()
    #expect(running.running)
    car.connect()
    #expect(car.connected)
    #expect(!running.running)
    #expect(audio.deactivations == 1)
    // Ending again (the screen reacting to the connection) lets go of nothing more.
    running.end()
    #expect(audio.deactivations == 1)
    // And no trial starts while the car is connected.
    running.start()
    #expect(!running.running)
  }

  @Test func theButtonsDriveTheLoop() {
    trial.start()
    recognizer.emit(.finished("hello"))
    trial.stop()
    #expect(trial.state == .idle)
    trial.talk()
    #expect(trial.state == .listening)
    recognizer.emit(.failed("Broken."))
    trial.retry()
    #expect(trial.state == .thinking)
  }
}
