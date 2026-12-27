import Foundation

/// What the recogniser tells the loop.
enum SpeechRecognitionEvent: Equatable, Sendable {
  /// The words heard so far in this turn.
  case partial(String)
  /// A pause ended the turn, with the words (empty when nothing was said).
  case finished(String)
  /// Listening can't go on, in plain words with what to do about it.
  case failed(String)
}

/// Listens for one turn at a time: `AppleSpeechRecognizer` in the app, a fake in tests.
@MainActor
protocol SpeechRecognizing: AnyObject {
  func start(_ onEvent: @escaping @MainActor (SpeechRecognitionEvent) -> Void)
  func stop()
}

/// Speaks sentences in order: `AppleSpeechSynthesizer` in the app, a fake in tests.
@MainActor
protocol SpeechSynthesizing: AnyObject {
  /// Called when everything queued has been spoken.
  var onIdle: (@MainActor () -> Void)? { get set }
  var isSpeaking: Bool { get }
  func speak(_ sentence: String)
  /// Drops what is queued and cuts off what is being said; `onIdle` doesn't follow.
  func stopSpeaking()
}

/// Why the audio session couldn't be had, with what to say about it in the car.
enum CarAudioFailure: Equatable, Sendable {
  /// The microphone isn't allowed (denied, or never asked for).
  case microphoneOff
  /// Speech recognition isn't allowed.
  case speechOff
  /// Something else holds the audio at a higher priority (the car's own audio or Siri, a call).
  case busy
  /// The phone refused to start the microphone (it asks for the app to be in front).
  case recordingRefused
  /// Anything else; the log has the error.
  case other

  /// Said in the car, in plain words with what to do about it.
  var words: String {
    switch self {
    case .microphoneOff: "The microphone is off. Allow it in FXIsoscope's settings on your iPhone."
    case .speechOff: "Speech recognition is off. Allow it in FXIsoscope's settings on your iPhone."
    case .busy: "Another app is using the audio. Try again in a moment."
    case .recordingRefused: "The iPhone wouldn't start the microphone. Try again in a moment."
    case .other: "I couldn't use the audio. Try again in a moment."
    }
  }

  /// Whether a second try a moment later may work (the other holder may let go).
  var retryable: Bool { self == .busy || self == .recordingRefused }

  /// The permission problem, if either is missing; the microphone first.
  static func permission(microphone: Bool, speech: Bool) -> CarAudioFailure? {
    if !microphone { return .microphoneOff }
    if !speech { return .speechOff }
    return nil
  }

  /// Sorts an audio session error by its code (`AVAudioSession.ErrorCode`, four characters read
  /// as a number: `!pri` insufficient priority, `!int` can't interrupt others, `!act` busy,
  /// `!res` resource not available, `!pla` can't start playing, `siri` Siri is recording,
  /// `!rec` can't start recording).
  static func classify(code: Int) -> CarAudioFailure {
    switch code {
    case 561_017_449, 560_557_684, 560_030_580, 561_145_203, 561_015_905, 1_936_290_409: .busy
    case 561_145_187: .recordingRefused
    default: .other
    }
  }
}

/// The audio session, held only while the car conversation is in use.
@MainActor
protocol CarAudioSession: AnyObject {
  /// Why the session can't be had; nil when it is active.
  func activate() -> CarAudioFailure?
  /// Lets the session go; false when the phone refused (it is still held: I/O still running).
  func deactivate() -> Bool
  /// Called when something else takes the audio (a phone call, Siri). Never resumes by itself.
  var onInterrupted: (@MainActor () -> Void)? { get set }
}

enum CarVoiceState: Equatable, Sendable {
  /// Nothing was said for a while: waiting, with Talk.
  case idle
  case listening
  case thinking
  case speaking
  /// Something went wrong, in plain words (spoken too), with Retry.
  case failed(String)
  case ended
}

/// The car conversation's turns: listen, send, speak the answer sentence by sentence as it
/// streams, listen again. The recogniser, the synthesiser, the audio session and the
/// conversation are behind protocols, so the loop is tested with fakes.
@MainActor
final class CarVoiceLoop {
  private(set) var state: CarVoiceState = .idle {
    didSet { if oldValue != state { onState?(state) } }
  }
  /// What has been heard of the turn being listened to.
  private(set) var heard = "" {
    didSet { if oldValue != heard { onHeard?(heard) } }
  }
  /// Told as the words heard so far change (the phone's trial screen shows them; the car doesn't).
  var onHeard: (@MainActor (String) -> Void)?
  /// The conversation in use, for the scene's Recent list.
  var conversationID: String? { answerer?.conversationID }

  var onState: (@MainActor (CarVoiceState) -> Void)?

  /// Turns in a row with nothing said before the loop waits for Talk.
  static let maxSilentTurns = 3

  private let recognizer: any SpeechRecognizing
  private let synthesizer: any SpeechSynthesizing
  private let audio: any CarAudioSession
  private let newAnswerer: () -> (any CarAnswering)?
  private let resumeAnswerer: (String) -> (any CarAnswering)?

  private var answerer: (any CarAnswering)?
  private var splitter = SpeechSentenceSplitter()
  /// Whether an answer is on its way (sent, not yet finished).
  private var answering = false
  /// Whether the answer has ended; the turn is over once it has been spoken too.
  private var answerDone = false
  /// The number of the answer in hand, given at each ask; what an older answer reports late
  /// (after Stop, or an interruption) carries an older number and is dropped.
  private var answerNumber = 0
  private var silentTurns = 0
  /// Tells a listening turn from an older one, whose events arrive late.
  private var turn = 0
  /// Where "note that …" is kept; nil: notes aren't taken, and those words go to the model.
  private let notes: (any CarNoteKeeping)?
  /// The note made by the turn just before, which "scratch that" takes back.
  private var lastNote: UUID?
  /// Whether an aside ("Noted: …") is being spoken: the loop listens again once it is done.
  private var asideSpeaking = false

  /// How long to wait before the one second try at the audio.
  static let audioRetryDelay: Duration = .seconds(1)

  /// Runs work after a delay: a `Task` in the app, the test's own clock in tests.
  typealias Scheduler = (Duration, @escaping @MainActor () -> Void) -> Void

  nonisolated static func afterDelay(_ delay: Duration, _ work: @escaping @MainActor () -> Void) {
    Task { @MainActor in
      try? await Task.sleep(for: delay)
      work()
    }
  }

  private let after: Scheduler
  /// The app's log of what went wrong with the car's audio (`CarAudioLog`).
  private let audioLog: (String) -> Void
  /// Tells an opening whose audio try is waiting from the one that replaced it, or ended it.
  private var openToken = 0

  init(
    recognizer: any SpeechRecognizing, synthesizer: any SpeechSynthesizing, audio: any CarAudioSession,
    notes: (any CarNoteKeeping)? = nil,
    after: @escaping Scheduler = CarVoiceLoop.afterDelay,
    log: @escaping (String) -> Void = { CarAudioLog.record($0) },
    newAnswerer: @escaping () -> (any CarAnswering)?, resumeAnswerer: @escaping (String) -> (any CarAnswering)?
  ) {
    self.after = after
    self.audioLog = log
    self.notes = notes
    self.recognizer = recognizer
    self.synthesizer = synthesizer
    self.audio = audio
    self.newAnswerer = newAnswerer
    self.resumeAnswerer = resumeAnswerer
    synthesizer.onIdle = { [weak self] in self?.spoken() }
    audio.onInterrupted = { [weak self] in self?.interrupted() }
  }

  // MARK: Starting and ending

  /// A new conversation, listening at once.
  func begin() {
    open(newAnswerer(), missing: "Set up a provider in FXIsoscope's settings on your iPhone first.")
  }

  /// Carries on a conversation from the Recent list.
  func carryOn(_ id: String) {
    open(resumeAnswerer(id), missing: "I couldn't open that conversation.")
  }

  /// Ends the conversation: nothing listens or speaks, the audio session is let go.
  func end() {
    turn += 1
    openToken += 1
    recognizer.stop()
    synthesizer.stopSpeaking()
    answerNumber += 1
    if answering { answerer?.stopAnswer() }
    answerer?.onProgress = nil
    answerer?.driving = false  // the phone's sends carry the conversation's own prompt again
    answerer = nil
    answering = false
    asideSpeaking = false
    lastNote = nil
    state = .ended
    releaseAudio()
  }

  /// How long to wait before the one second try at letting the audio go.
  static let audioReleaseDelay: Duration = .milliseconds(500)

  /// Lets the audio session go. The phone refuses while speech or the microphone is still
  /// winding down, which left the audio held (others ducked) after an End or a Stop; so it is
  /// logged, and tried once more a moment later if the loop is still waiting or ended.
  private func releaseAudio() {
    if audio.deactivate() { return }
    audioLog("audio not let go (still in use); trying again in a moment")
    let token = openToken
    after(Self.audioReleaseDelay) { [weak self] in
      guard let self, self.openToken == token, self.state == .ended || self.state == .idle else { return }
      self.audioLog(self.audio.deactivate() ? "audio let go on the second try" : "audio still not let go")
    }
  }

  private func open(_ next: (any CarAnswering)?, missing: String) {
    if state != .ended && state != .idle { end() }
    openToken += 1
    activateAudio { [self] in
      guard let next else { return fail(missing) }
      answerer?.onProgress = nil
      answerer?.driving = false  // one left from before (the same conversation, or another)
      answerer = next
      next.driving = true
      next.onProgress = { [weak self] answer, progress in self?.progressed(answer, progress) }
      silentTurns = 0
      answering = false
      answerDone = false
      lastNote = nil
      listen()
    }
  }

  /// Takes the audio session, then goes on. When something else holds the audio (or the phone
  /// refuses the microphone) it tries once more after a short wait; any other failure, and the
  /// second, is said in the car and logged. An end or a newer opening during the wait drops it.
  private func activateAudio(attempt: Int = 1, then proceed: @escaping @MainActor () -> Void) {
    guard let failure = audio.activate() else {
      if attempt > 1 { audioLog("audio active on the second try") }
      return proceed()
    }
    if failure.retryable && attempt == 1 {
      audioLog("audio refused (\(failure)); trying again in a moment")
      let token = openToken
      after(Self.audioRetryDelay) { [weak self] in
        guard let self, self.openToken == token else { return }
        self.activateAudio(attempt: 2, then: proceed)
      }
      return
    }
    audioLog("audio refused (\(failure))\(attempt > 1 ? " again" : ""); said: \(failure.words)")
    fail(failure.words)
  }

  // MARK: The driver's buttons

  /// Stop: the thinking and the speaking are cut at once (an answer in progress is kept in the
  /// conversation, marked cut off), and the loop goes back to waiting, with Talk. It doesn't
  /// listen by itself: that looked like nothing had happened (1.128.2 listened again at once).
  func stop() {
    guard state == .thinking || state == .speaking else { return }
    turn += 1
    openToken += 1
    recognizer.stop()
    asideSpeaking = false
    synthesizer.stopSpeaking()
    if answering {
      answering = false
      // Whatever that answer still reports is dropped, even after a new question.
      answerNumber += 1
      answerer?.stopAnswer()
    }
    answerer?.driving = false  // paused, as for an interruption
    state = .idle
    releaseAudio()
  }

  /// Something else took the audio (a phone call, Siri): everything stops, an answer in
  /// progress is kept (cut off), and the loop waits for Talk. It never resumes by itself.
  private func interrupted() {
    switch state {
    case .ended, .idle: return
    default: break
    }
    turn += 1
    recognizer.stop()
    synthesizer.stopSpeaking()
    asideSpeaking = false
    if answering {
      answering = false
      answerNumber += 1
      answerer?.stopAnswer()
    }
    answerer?.driving = false  // paused: the phone's sends carry the conversation's own prompt
    state = .idle
    releaseAudio()
  }

  /// Retry after an error: the last message again, or listening again when there is none.
  func retry() {
    guard case .failed = state else { return }
    synthesizer.stopSpeaking()
    if answerer == nil { return begin() }
    answerer?.driving = true
    if answerer?.canRetryLast == true {
      beginAnswer()
      if answerer?.retryLast(answer: answerNumber) == true { return }
      answering = false
      return fail(answerer?.failureWords ?? "I couldn't send that again.")
    }
    listen()
  }

  /// Talk, from the waiting state.
  func talk() {
    switch state {
    case .idle, .ended, .failed: break
    default: return
    }
    if state == .ended || answerer == nil {
      begin()
      return
    }
    openToken += 1
    activateAudio { [self] in
      silentTurns = 0
      answerer?.driving = true  // Talk starts the drive's prompt again after a pause
      listen()
    }
  }

  // MARK: Listening

  private func listen() {
    turn += 1
    let mine = turn
    asideSpeaking = false
    heard = ""
    state = .listening
    recognizer.start { [weak self] event in
      guard let self, self.turn == mine else { return }
      self.recognized(event)
    }
  }

  private func recognized(_ event: SpeechRecognitionEvent) {
    switch event {
    case .partial(let words):
      heard = words
    case .failed(let words):
      recognizer.stop()
      fail(words)
    case .finished(let words):
      let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
      if said.isEmpty {
        silentTurns += 1
        if silentTurns >= Self.maxSilentTurns {
          recognizer.stop()
          answerer?.driving = false  // waiting for Talk is a pause too
          state = .idle
          releaseAudio()
        } else {
          listen()
        }
      } else {
        silentTurns = 0
        send(said)
      }
    }
  }

  // MARK: Answering

  /// What was said: a command the app handles itself, or a question for the model.
  private func send(_ said: String) {
    switch CarCommand.parse(said) {
    case .note(let text):
      if let notes { keep(text, in: notes) } else { ask(said) }
    case .scratchNote:
      scratchNote()
    case .stop:
      // Nothing is being said or answered while listening: just go on listening.
      recognizer.stop()
      lastNote = nil
      listen()
    case .ask(let words):
      ask(words)
    }
  }

  private func ask(_ said: String) {
    lastNote = nil
    recognizer.stop()
    beginAnswer()
    if answerer?.ask(said, answer: answerNumber) != true {
      answering = false
      fail(answerer?.failureWords ?? "I couldn't send that.")
    }
  }

  /// A note: kept, confirmed aloud, never sent to the model; then listening again.
  private func keep(_ text: String, in notes: any CarNoteKeeping) {
    endTurnForAside()
    if let id = notes.add(text, conversation: conversationID) {
      lastNote = id
      sayAside("Noted: \(Self.firstWords(of: text))")
    } else {
      lastNote = nil
      sayAside("I couldn't keep that note.")
    }
  }

  /// "Scratch that" takes back the note just made, if there is one.
  private func scratchNote() {
    endTurnForAside()
    if let id = lastNote, let notes {
      notes.remove(id)
      lastNote = nil
      sayAside("Removed.")
    } else {
      sayAside("There's no note to remove.")
    }
  }

  /// The turn just heard is over (what the recogniser reports late is dropped) and the
  /// microphone is off while the aside is spoken, so it isn't heard as the next turn.
  private func endTurnForAside() {
    turn += 1
    recognizer.stop()
  }

  /// Says `words` as an aside: the state is `.speaking` (Stop cuts it short), it is not the
  /// answer's first sentence, and the loop listens again when it has been said.
  private func sayAside(_ words: String) {
    asideSpeaking = true
    state = .speaking
    synthesizer.speak(words)
  }

  /// The first words of a note, enough to know which one it was.
  static func firstWords(of text: String, limit: Int = 8) -> String {
    let words = text.split(separator: " ", omittingEmptySubsequences: true)
    guard words.count > limit else { return words.joined(separator: " ") }
    return words.prefix(limit).joined(separator: " ") + "…"
  }

  private func beginAnswer() {
    splitter = SpeechSentenceSplitter()
    answering = true
    answerDone = false
    answerNumber += 1
    state = .thinking
  }

  private func progressed(_ answer: Int, _ progress: CarAnswerProgress) {
    guard answer == answerNumber else { return }
    switch progress {
    case .text(let total):
      guard answering else { return }
      for sentence in splitter.feed(total: total) { say(sentence) }
    case .finished(let total, let cutOff, let failure):
      answering = false
      // The whole answer, in case its last piece came with the end rather than as text.
      var rest = splitter.feed(total: total)
      rest += splitter.finish()
      for sentence in rest { say(sentence) }
      answerDone = true
      if let failure {
        fail(failure)
      } else if cutOff {
        fail("The answer was cut off. Choose Retry, or ask again.")
      } else if !synthesizer.isSpeaking {
        listen()
      }
    }
  }

  private func say(_ sentence: String) {
    if state == .thinking { state = .speaking }
    synthesizer.speak(sentence)
  }

  /// Everything queued has been spoken: the turn is over once the answer has ended too.
  private func spoken() {
    if asideSpeaking {
      asideSpeaking = false
      if state == .speaking { listen() }
      return
    }
    guard state == .speaking, answerDone else { return }
    listen()
  }

  private func fail(_ words: String) {
    turn += 1
    asideSpeaking = false
    answerer?.driving = false  // Retry or Talk sets it again
    state = .failed(words)
    synthesizer.speak(words)
  }
}
