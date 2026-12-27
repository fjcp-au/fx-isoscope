import AVFAudio
import Foundation
import Speech
import UIKit

/// The voice and speaking rate the car reads answers with (Settings → Nanoagents → CarPlay).
struct CarSpeechSettings: Equatable, Sendable {
  /// An `AVSpeechSynthesisVoice` identifier; nil is the system's voice for the phone's language.
  var voiceID: String?
  var rate: Float

  static let voiceKey = "car.voice"
  static let rateKey = "car.rate"
  static let rates: ClosedRange<Float> = 0.35...0.65
  static let defaultRate: Float = AVSpeechUtteranceDefaultSpeechRate

  static func load(_ defaults: UserDefaults = .standard) -> CarSpeechSettings {
    let rate = defaults.object(forKey: rateKey) == nil ? defaultRate : defaults.float(forKey: rateKey)
    return CarSpeechSettings(
      voiceID: defaults.string(forKey: voiceKey), rate: min(max(rate, rates.lowerBound), rates.upperBound))
  }

  func save(to defaults: UserDefaults = .standard) {
    defaults.set(voiceID, forKey: Self.voiceKey)
    defaults.set(rate, forKey: Self.rateKey)
  }

  var voice: AVSpeechSynthesisVoice? {
    voiceID.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
      ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
  }

  /// The voices on this phone in the phone's language, best quality first.
  static func availableVoices() -> [AVSpeechSynthesisVoice] {
    let language = AVSpeechSynthesisVoice.currentLanguageCode().prefix(2)
    return AVSpeechSynthesisVoice.speechVoices()
      .filter { $0.language.hasPrefix(language) }
      .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
  }
}

/// The permissions the car's listening needs. They are asked for from the phone (Settings →
/// Nanoagents → CarPlay): a prompt can't be answered from the car's screen.
enum CarSpeechPermission {
  static var microphone: Bool { AVAudioApplication.shared.recordPermission == .granted }
  static var speech: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }
  static var granted: Bool { microphone && speech }

  /// What to do when one is missing, in plain words; nil when both are granted.
  static var problem: String? {
    granted ? nil : "Allow the microphone and speech recognition in FXIsoscope's settings on your iPhone."
  }

  static func request() async {
    _ = await AVAudioApplication.requestRecordPermission()
    _ = await requestSpeech()
  }

  private static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
  }
}

/// The audio session while the car conversation is in use: speaking and listening, with other
/// audio (the car's music, a podcast) turned down while an answer is spoken.
@MainActor
final class AppleCarAudioSession: CarAudioSession {
  var onInterrupted: (@MainActor () -> Void)?

  /// Whether the last try failed: the next one uses the plain mode instead of `.spokenAudio`.
  private var failedBefore = false

  /// Observes for as long as the object lives (it is weakly captured, so a dropped one does
  /// nothing; the tokens are not kept, as they aren't Sendable). iOS 27's notifications
  /// (item 110955): the session made inactive by the system is the interruption; the
  /// resumption recommendation is only logged, as the loop never resumes by itself.
  init() {
    NotificationCenter.default.addObserver(
      forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main
    ) { [weak self] note in
      let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
      guard Self.interrupts(source: context?.source) else { return }
      let reason = context?.interruptionContext.map { "reason \($0.reason.rawValue)" } ?? "no reason"
      MainActor.assumeIsolated {
        CarAudioLog.record("audio interrupted (\(reason))")
        self?.onInterrupted?()
      }
    }
    NotificationCenter.default.addObserver(
      forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main
    ) { note in
      let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
      let resume = context.map { $0.recommendation == .shouldResume ? "resume" : "don't resume" } ?? "none"
      MainActor.assumeIsolated { CarAudioLog.record("audio may resume (recommendation: \(resume))") }
    }
  }

  /// Whether the session going inactive interrupts the loop: only when the system made it so
  /// (another app's audio, a call), not this app's own `setActive(false)`. No context: not.
  nonisolated static func interrupts(source: AVAudioSession.DeactivationSource?) -> Bool {
    source == .system
  }

  /// The microphone and speech permissions are checked first (what the car says then is the
  /// permission, not "the audio"). The category is `.playAndRecord` with `.spokenAudio` and the
  /// others ducked, kept as it was: Apple's CarPlay guide wants recording only with the voice
  /// control template, which the scene now shows before the loop begins. The second try, after a
  /// failure, uses `.default` (valid with `.playAndRecord`), in case the mode is what is refused.
  /// Every failure is logged with the call that failed and the error's domain and code.
  func activate() -> CarAudioFailure? {
    if let missing = CarAudioFailure.permission(
      microphone: CarSpeechPermission.microphone, speech: CarSpeechPermission.speech)
    {
      CarAudioLog.record("audio not started: \(missing) (microphone \(CarSpeechPermission.microphone), speech \(CarSpeechPermission.speech))")
      return missing
    }
    let session = AVAudioSession.sharedInstance()
    let mode: AVAudioSession.Mode = failedBefore ? .default : .spokenAudio
    var call = "setCategory"
    do {
      try session.setCategory(.playAndRecord, mode: mode, options: [.duckOthers])
      call = "setActive"
      try session.setActive(true)
      failedBefore = false
      return nil
    } catch {
      failedBefore = true
      let failure = error as NSError
      let others = session.isOtherAudioPlaying ? "other audio playing" : "no other audio"
      let route = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
      CarAudioLog.record(
        "\(call) failed, mode \(mode.rawValue): \(failure.domain) \(failure.code) \(failure.localizedDescription); "
          + "app \(Self.appState), \(others), output \(route.isEmpty ? "none" : route)")
      return CarAudioFailure.classify(code: failure.code)
    }
  }

  private static var appState: String {
    switch UIApplication.shared.applicationState {
    case .active: "active"
    case .inactive: "inactive"
    case .background: "background"
    @unknown default: "unknown"
    }
  }

  func deactivate() -> Bool {
    do {
      try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      return true
    } catch {
      let failure = error as NSError
      CarAudioLog.record("setActive(false) failed: \(failure.domain) \(failure.code) \(failure.localizedDescription)")
      return false
    }
  }
}

/// Speaks sentences with the system's synthesiser, in order, in the chosen voice and rate.
@MainActor
final class AppleSpeechSynthesizer: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
  var onIdle: (@MainActor () -> Void)?
  var isSpeaking: Bool { !live.isEmpty }

  private let synthesizer = AVSpeechSynthesizer()
  private let settings: @MainActor () -> CarSpeechSettings
  /// The utterances queued or being spoken, by identity (held until they end).
  private var live: [ObjectIdentifier: AVSpeechUtterance] = [:]

  init(settings: @escaping @MainActor () -> CarSpeechSettings = { .load() }) {
    self.settings = settings
    super.init()
    synthesizer.delegate = self
  }

  func speak(_ sentence: String) {
    let current = settings()
    let utterance = AVSpeechUtterance(string: sentence)
    utterance.voice = current.voice
    utterance.rate = current.rate
    live[ObjectIdentifier(utterance)] = utterance
    synthesizer.speak(utterance)
  }

  func stopSpeaking() {
    // Emptied first, so the cancellations that follow are not taken for the end of a turn.
    live.removeAll()
    synthesizer.stopSpeaking(at: .immediate)
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in self.ended(id) }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in self.ended(id) }
  }

  private func ended(_ id: ObjectIdentifier) {
    guard live.removeValue(forKey: id) != nil, live.isEmpty else { return }
    onIdle?()
  }
}

/// What makes the phone's microphone usable by the recogniser.
enum CarMicrophone {
  /// What the car says when it isn't.
  static let unusableWords = "I can't reach a microphone from the car right now. Try again in a moment."

  /// A tap needs a real format: a sample rate and at least one channel.
  static func usable(sampleRate: Double, channels: Int) -> Bool {
    sampleRate > 0 && channels > 0
  }
}

/// Carries the recognition request to the audio thread's tap.
private final class RequestSink: @unchecked Sendable {
  let request: SFSpeechAudioBufferRecognitionRequest
  init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
  func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
}

/// Listens for one turn with the system's recogniser, on the phone only (no audio leaves it).
/// A pause after speech ends the turn; nothing said for a while ends it empty.
@MainActor
final class AppleSpeechRecognizer: SpeechRecognizing {
  /// Silence after speech that ends the turn.
  static let pause: Duration = .milliseconds(1600)
  /// Silence before any speech that ends the turn empty.
  static let waiting: Duration = .seconds(8)

  private let recognizer: SFSpeechRecognizer?
  /// A new engine for each listening: one made before the session changed keeps the input
  /// format it saw then, which the car's route may no longer have.
  private var engine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var timer: Task<Void, Never>?
  private var latest = ""
  private var tapInstalled = false
  private var onEvent: (@MainActor (SpeechRecognitionEvent) -> Void)?
  /// Tells this listening from an earlier one, whose results arrive late.
  private var generation = 0
  /// What a missing or unusable microphone says: the car's voice by default, the composer's
  /// own words when it listens there.
  private let unusableWords: String
  /// Where the microphone's route and failures are noted: the car's audio log by default.
  private let log: (String) -> Void

  init(
    locale: Locale = .current, unusableWords: String = CarMicrophone.unusableWords,
    log: @escaping (String) -> Void = { CarAudioLog.record($0) }
  ) {
    recognizer = SFSpeechRecognizer(locale: locale)
    self.unusableWords = unusableWords
    self.log = log
  }

  func start(_ onEvent: @escaping @MainActor (SpeechRecognitionEvent) -> Void) {
    stop()
    engine = AVAudioEngine()
    generation += 1
    let mine = generation
    if let problem = CarSpeechPermission.problem { return onEvent(.failed(problem)) }
    guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
      return onEvent(
        .failed("This iPhone can't recognise speech on its own for this language, so I can't listen."))
    }
    self.onEvent = onEvent
    latest = ""
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.requiresOnDeviceRecognition = true
    request.addsPunctuation = false
    self.request = request

    // The microphone's format is checked before the tap: a tap on an input with no sample rate
    // (no input on the car's route, the session not ready) throws an Objective-C exception that
    // ends the app, which is what the car shows as a drop back to its home screen.
    let session = AVAudioSession.sharedInstance()
    let route = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
    guard session.isInputAvailable else {
      log("no microphone input (route inputs: \(route.isEmpty ? "none" : route))")
      stop()
      return onEvent(.failed(unusableWords))
    }
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    log("microphone \(route.isEmpty ? "none" : route), \(Int(format.sampleRate)) Hz, \(format.channelCount) channels")
    guard CarMicrophone.usable(sampleRate: format.sampleRate, channels: Int(format.channelCount)) else {
      stop()
      return onEvent(.failed(unusableWords))
    }
    do {
      try Self.installTap(on: input, format: format, sink: RequestSink(request))
    } catch {
      log("microphone tap not installed: \((error as NSError).domain) \((error as NSError).code)")
      stop()
      return onEvent(.failed("I couldn't start the microphone."))
    }
    tapInstalled = true
    engine.prepare()
    do {
      try engine.start()
    } catch {
      log("microphone engine didn't start: \((error as NSError).domain) \((error as NSError).code)")
      stop()
      return onEvent(.failed("I couldn't start the microphone."))
    }
    task = Self.startTask(recognizer, request) { [weak self] text, isFinal, failed in
      Task { @MainActor in self?.recognized(mine, text: text, isFinal: isFinal, failed: failed) }
    }
    arm(Self.waiting)
  }

  func stop() {
    timer?.cancel()
    timer = nil
    if engine.isRunning { engine.stop() }
    // Only a tap this object installed is removed: the input node isn't touched otherwise.
    if tapInstalled {
      engine.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    request?.endAudio()
    task?.cancel()
    request = nil
    task = nil
    onEvent = nil
    generation += 1
  }

  // The tap and the recogniser's handler run on other threads: made here, outside the main
  // actor, so they carry no main-actor isolation to be checked there. iOS 27's tap (item
  // 110955) throws, and hands a read-only buffer: the request takes a copy of it.
  private nonisolated static func installTap(
    on node: AVAudioInputNode, format: AVAudioFormat, sink: RequestSink
  ) throws {
    try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      sink.append(AVAudioPCMBuffer(copying: buffer))
    }
  }

  private nonisolated static func startTask(
    _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
    handler: @escaping @Sendable (String?, Bool, Bool) -> Void
  ) -> SFSpeechRecognitionTask {
    recognizer.recognitionTask(with: request) { result, error in
      handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
    }
  }

  private func recognized(_ mine: Int, text: String?, isFinal: Bool, failed: Bool) {
    guard mine == generation else { return }
    if let text, !text.isEmpty {
      latest = text
      onEvent?(.partial(text))
      arm(Self.pause)
    }
    if isFinal || failed { endTurn() }
  }

  private func arm(_ after: Duration) {
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: after)
      guard !Task.isCancelled else { return }
      self?.endTurn()
    }
  }

  private func endTurn() {
    let words = latest
    let callback = onEvent
    stop()
    callback?(.finished(words))
  }
}
