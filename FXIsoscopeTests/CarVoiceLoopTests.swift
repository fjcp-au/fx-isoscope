import Foundation
import Testing

@testable import FXIsoscope

// MARK: Fakes

@MainActor
final class FakeRecognizer: SpeechRecognizing {
  private(set) var handlers: [@MainActor (SpeechRecognitionEvent) -> Void] = []
  private(set) var stops = 0
  var starts: Int { handlers.count }

  func start(_ onEvent: @escaping @MainActor (SpeechRecognitionEvent) -> Void) { handlers.append(onEvent) }
  func stop() { stops += 1 }

  /// An event for the turn being listened to now.
  func emit(_ event: SpeechRecognitionEvent) { handlers.last?(event) }
}

@MainActor
final class FakeSynthesizer: SpeechSynthesizing {
  var onIdle: (@MainActor () -> Void)?
  private(set) var isSpeaking = false
  private(set) var spoken: [String] = []
  private(set) var stops = 0

  func speak(_ sentence: String) {
    spoken.append(sentence)
    isSpeaking = true
  }

  func stopSpeaking() {
    stops += 1
    isSpeaking = false
  }

  /// Everything queued has been said.
  func finishSpeaking() {
    isSpeaking = false
    onIdle?()
  }
}

@MainActor
final class FakeAudio: CarAudioSession {
  var canActivate = true
  /// Why it can't be had.
  var failure: CarAudioFailure = .other
  /// When set, only the tries up to this many (counting from the first) fail, the later ones work.
  var failTries: Int?
  var onInterrupted: (@MainActor () -> Void)?
  private(set) var activations = 0
  private(set) var deactivations = 0

  /// Something else (a phone call, Siri) takes the audio.
  func interrupt() { onInterrupted?() }

  func activate() -> CarAudioFailure? {
    activations += 1
    if let failTries { return activations <= failTries ? failure : nil }
    return canActivate ? nil : failure
  }

  /// How many of the next tries to let go the phone refuses (the I/O is still winding down).
  var refusals = 0

  func deactivate() -> Bool {
    deactivations += 1
    if refusals > 0 {
      refusals -= 1
      return false
    }
    return true
  }
}

/// The loop's wait before its second try at the audio, run by hand.
@MainActor
final class FakeClock {
  private(set) var waits: [Duration] = []
  private var work: [@MainActor () -> Void] = []
  var pending: Int { work.count }

  func schedule(_ delay: Duration, _ job: @escaping @MainActor () -> Void) {
    waits.append(delay)
    work.append(job)
  }

  /// Everything waiting is due now.
  func fire() {
    let due = work
    work = []
    for job in due { job() }
  }
}

@MainActor
final class LogLines {
  var lines: [String] = []
}

@MainActor
final class FakeAnswerer: CarAnswering {
  var onProgress: (@MainActor (_ answer: Int, _ progress: CarAnswerProgress) -> Void)?
  var failureWords: String?
  var canRetryLast = true
  var conversationID: String
  var asksSucceed = true
  var driving = false
  var retrySucceeds = true
  private(set) var asked: [String] = []
  /// The number the loop gave each ask or retry, in order.
  private(set) var numbers: [Int] = []
  private(set) var retries = 0
  private(set) var stopCalls = 0

  init(id: String = "c1") { conversationID = id }

  func ask(_ text: String, answer: Int) -> Bool {
    asked.append(text)
    numbers.append(answer)
    return asksSucceed
  }

  func retryLast(answer: Int) -> Bool {
    retries += 1
    numbers.append(answer)
    return retrySucceeds
  }

  func stopAnswer() { stopCalls += 1 }

  /// Progress of the latest answer, or of the one numbered `answer` (an older one, late).
  func text(_ total: String, answer: Int? = nil) {
    onProgress?(answer ?? numbers.last ?? 0, .text(total))
  }

  func finish(_ total: String = "", cutOff: Bool = false, failure: String? = nil, answer: Int? = nil) {
    onProgress?(answer ?? numbers.last ?? 0, .finished(text: total, cutOff: cutOff, failure: failure))
  }
}

/// Notes that can't be saved.
@MainActor
final class FailingNotes: CarNoteKeeping {
  func add(_ text: String, conversation: String?) -> UUID? { nil }
  func remove(_ id: UUID) {}
}

// MARK: The loop

/// The car conversation's turns, driven by fakes for the recogniser, the synthesiser, the audio
/// session and the conversation.
@MainActor
struct CarVoiceLoopTests {
  let recognizer = FakeRecognizer()
  let synthesizer = FakeSynthesizer()
  let audio = FakeAudio()
  let answerer = FakeAnswerer()
  let clock = FakeClock()
  let logged = LogLines()
  let loop: CarVoiceLoop
  /// The notes made by voice, kept in memory.
  let notes = CarNotes()
  /// How many times the loop asked for a new conversation.
  let made = Counter()

  @MainActor
  final class Counter {
    var count = 0
    var resumed: [String] = []
  }

  init() { self.init(newAnswerer: true, resumable: true) }

  init(newAnswerer: Bool, resumable: Bool) {
    let answerer = answerer
    let made = made
    let logged = logged
    loop = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio, notes: notes,
      after: clock.schedule, log: { logged.lines.append($0) },
      newAnswerer: {
        made.count += 1
        if newAnswerer { return answerer }
        return nil
      },
      resumeAnswerer: {
        made.resumed.append($0)
        if resumable { return answerer }
        return nil
      })
  }

  /// Begins, and says `said` as the driver's turn: the answer is on its way.
  func askSomething(_ said: String = "hello") {
    loop.begin()
    recognizer.emit(.finished(said))
  }

  // MARK: Starting

  @Test func beginningListensAtOnceWithTheAudioHeld() {
    var states: [CarVoiceState] = []
    loop.onState = { states.append($0) }
    loop.begin()
    #expect(loop.state == .listening)
    #expect(states == [.listening])
    #expect(recognizer.starts == 1)
    #expect(audio.activations == 1)
    #expect(loop.conversationID == "c1")
  }

  @Test func whatIsHeardSoFarIsKept() {
    loop.begin()
    recognizer.emit(.partial("what is"))
    #expect(loop.heard == "what is")
  }

  // MARK: A turn

  @Test func aTurnListensAsksSpeaksSentenceBySentenceAndListensAgain() {
    askSomething("hello")
    #expect(loop.state == .thinking)
    #expect(answerer.asked == ["hello"])
    #expect(recognizer.stops == 1)

    answerer.text("Hi there. How")
    #expect(loop.state == .speaking)
    #expect(synthesizer.spoken == ["Hi there."])

    answerer.text("Hi there. How are you?")
    #expect(synthesizer.spoken == ["Hi there."])
    answerer.finish("Hi there. How are you?")
    #expect(synthesizer.spoken == ["Hi there.", "How are you?"])
    // Still speaking: the turn isn't over until it has been said.
    #expect(loop.state == .speaking)
    #expect(recognizer.starts == 1)

    synthesizer.finishSpeaking()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  @Test func speakingThatEndsBeforeTheAnswerDoesNotStartListening() {
    askSomething()
    answerer.text("One. Two")
    synthesizer.finishSpeaking()
    #expect(loop.state == .speaking)
    #expect(recognizer.starts == 1)
    answerer.finish("One. Two")
    #expect(synthesizer.spoken == ["One.", "Two"])
    synthesizer.finishSpeaking()
    #expect(loop.state == .listening)
  }

  @Test func anAnswerWithNothingToSayListensAgainAtOnce() {
    askSomething()
    answerer.finish("")
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
    #expect(synthesizer.spoken.isEmpty)
  }

  @Test func anOldTurnsLateEventsAreIgnored() {
    loop.begin()
    let first = recognizer.handlers[0]
    recognizer.emit(.finished(""))
    #expect(recognizer.starts == 2)
    first(.finished("late words"))
    #expect(answerer.asked.isEmpty)
    #expect(loop.state == .listening)
  }

  // MARK: Silence

  @Test func silentTurnsListenAgainThenWaitForTalk() {
    loop.begin()
    recognizer.emit(.finished(""))
    recognizer.emit(.finished("  "))
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 3)
    recognizer.emit(.finished(""))
    #expect(loop.state == .idle)
    #expect(audio.deactivations == 1)
    #expect(recognizer.starts == 3)

    loop.talk()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 4)
    #expect(audio.activations == 2)
    #expect(made.count == 1)
  }

  @Test func wordsHeardClearTheSilentCount() {
    loop.begin()
    recognizer.emit(.finished(""))
    recognizer.emit(.finished(""))
    recognizer.emit(.finished("hello"))
    answerer.finish("Hi.")
    synthesizer.finishSpeaking()
    recognizer.emit(.finished(""))
    recognizer.emit(.finished(""))
    #expect(loop.state == .listening)
  }

  // MARK: Stop

  @Test func stopCutsTheAnswerShortAndWaitsForTalk() {
    askSomething()
    answerer.text("One. Two")
    #expect(loop.state == .speaking)
    loop.stop()
    #expect(synthesizer.stops == 1)
    #expect(answerer.stopCalls == 1)
    #expect(loop.state == .idle)
    #expect(!answerer.driving)
    // Nothing listens by itself, and the audio is let go.
    #expect(recognizer.starts == 1)
    #expect(audio.deactivations == 1)

    // The answer's own end, and any text still on its way, are dropped.
    answerer.text("One. Two. Three. ")
    answerer.finish("One.", cutOff: true)
    #expect(synthesizer.spoken == ["One."])
    #expect(loop.state == .idle)
    #expect(recognizer.starts == 1)
  }

  @Test func theSynthesisersIdleAfterStopDoesNotListen() {
    askSomething()
    answerer.text("One. Two")
    loop.stop()
    synthesizer.finishSpeaking()
    #expect(loop.state == .idle)
    #expect(recognizer.starts == 1)
  }

  @Test func stopWhileThinkingWorksToo() {
    askSomething()
    loop.stop()
    #expect(answerer.stopCalls == 1)
    #expect(loop.state == .idle)
    #expect(recognizer.starts == 1)
  }

  @Test func talkAfterStopListensAgainWithTheAudioAndThePromptTakenAgain() {
    askSomething()
    answerer.text("One. Two")
    loop.stop()
    loop.talk()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
    #expect(audio.activations == 2)
    #expect(answerer.driving)
  }

  @Test func whatTheOldTurnHearsAfterStopIsDropped() {
    askSomething()
    loop.stop()
    recognizer.handlers[0](.finished("late words"))
    #expect(answerer.asked == ["hello"])
    #expect(loop.state == .idle)
  }

  @Test func audioThePhoneWontLetGoIsTriedOnceMoreAfterAStop() {
    askSomething()
    answerer.text("One. Two")
    audio.refusals = 1
    loop.stop()
    #expect(audio.deactivations == 1)
    #expect(logged.lines.contains { $0.contains("not let go") })
    #expect(clock.pending == 1)
    clock.fire()
    #expect(audio.deactivations == 2)
    #expect(logged.lines.contains { $0.contains("second try") })
  }

  @Test func audioThePhoneWontLetGoIsTriedOnceMoreAfterAnEnd() {
    askSomething()
    answerer.text("One. Two")
    audio.refusals = 1
    loop.end()
    #expect(loop.state == .ended)
    #expect(clock.pending == 1)
    clock.fire()
    #expect(audio.deactivations == 2)
  }

  @Test func theSecondTryAtLettingGoIsDroppedWhenTalkTakesTheAudioAgain() {
    askSomething()
    answerer.text("One. Two")
    audio.refusals = 1
    loop.stop()
    loop.talk()
    clock.fire()
    #expect(audio.deactivations == 1)
    #expect(loop.state == .listening)
  }

  @Test func aSecondRefusalIsLoggedAndNotTriedAgain() {
    askSomething()
    audio.refusals = 2
    loop.end()
    clock.fire()
    #expect(audio.deactivations == 2)
    #expect(clock.pending == 0)
    #expect(logged.lines.contains { $0.contains("still not let go") })
  }

  @Test func stopMeansNothingWhileListening() {
    loop.begin()
    loop.stop()
    #expect(answerer.stopCalls == 0)
    #expect(recognizer.starts == 1)
  }

  @Test func aNewQuestionAfterStopGetsItsOwnAnswer() {
    askSomething()
    answerer.text("One. Two")
    loop.stop()
    answerer.finish("One.", cutOff: true)
    loop.talk()
    recognizer.emit(.finished("another"))
    #expect(answerer.asked == ["hello", "another"])
    answerer.text("Fresh answer. More")
    #expect(synthesizer.spoken == ["One.", "Fresh answer."])
  }

  @Test func aStoppedAnswersLateEndDoesNotTouchTheNextAnswer() throws {
    askSomething()
    answerer.text("One. Two")
    let old = try #require(answerer.numbers.last)
    loop.stop()
    // The driver asks again before the old answer has reported its end.
    loop.talk()
    recognizer.emit(.finished("another"))
    let new = try #require(answerer.numbers.last)
    #expect(new != old)
    #expect(loop.state == .thinking)

    answerer.finish("One.", cutOff: true, answer: old)
    answerer.text("Stale words. More", answer: old)
    #expect(loop.state == .thinking)
    #expect(synthesizer.spoken == ["One."])

    answerer.text("Fresh answer. More")
    #expect(synthesizer.spoken == ["One.", "Fresh answer."])
    answerer.finish("Fresh answer. More")
    #expect(synthesizer.spoken == ["One.", "Fresh answer.", "More"])
    synthesizer.finishSpeaking()
    #expect(loop.state == .listening)
  }

  // MARK: Interruptions

  @Test func anInterruptionStopsEverythingAndWaitsForTalk() {
    askSomething()
    answerer.text("One. Two")
    #expect(loop.state == .speaking)
    audio.interrupt()
    #expect(loop.state == .idle)
    #expect(synthesizer.stops == 1)
    #expect(answerer.stopCalls == 1)
    #expect(recognizer.stops == 2)
    #expect(audio.deactivations == 1)

    // The cut-off answer's end, and anything late, change nothing, and nothing resumes itself.
    answerer.finish("One.", cutOff: true)
    answerer.text("One. Two. Three")
    #expect(loop.state == .idle)
    #expect(synthesizer.spoken == ["One."])
    #expect(recognizer.starts == 1)

    loop.talk()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  @Test func anInterruptionWhileListeningIgnoresWhatTheOldTurnHears() {
    loop.begin()
    audio.interrupt()
    #expect(loop.state == .idle)
    #expect(answerer.stopCalls == 0)
    recognizer.handlers[0](.finished("late words"))
    #expect(answerer.asked.isEmpty)
    #expect(loop.state == .idle)
  }

  @Test func anInterruptionMeansNothingWhenNothingIsGoingOn() {
    audio.interrupt()
    #expect(loop.state == .idle)
    #expect(audio.deactivations == 0)
    loop.begin()
    loop.end()
    audio.interrupt()
    #expect(loop.state == .ended)
    #expect(audio.deactivations == 1)
  }

  // MARK: Errors and Retry

  @Test func anErrorIsSpokenAndRetryAsksAgain() {
    askSomething()
    answerer.finish("", failure: "I couldn't reach the provider. Check the connection.")
    #expect(loop.state == .failed("I couldn't reach the provider. Check the connection."))
    #expect(synthesizer.spoken == ["I couldn't reach the provider. Check the connection."])
    #expect(recognizer.starts == 1)

    loop.retry()
    #expect(answerer.retries == 1)
    #expect(loop.state == .thinking)
    answerer.text("Fine now. ")
    #expect(loop.state == .speaking)
  }

  @Test func retryWithNothingToResendListensAgain() {
    askSomething()
    answerer.finish("", failure: "Broken.")
    answerer.canRetryLast = false
    loop.retry()
    #expect(answerer.retries == 0)
    #expect(loop.state == .listening)
  }

  @Test func aRetryThatCannotBeSentFailsAgainWithItsWords() {
    askSomething()
    answerer.finish("", failure: "Broken.")
    answerer.retrySucceeds = false
    answerer.failureWords = "Wait a moment."
    loop.retry()
    #expect(loop.state == .failed("Wait a moment."))
  }

  @Test func anAnswerCutOffWithoutStopIsReportedWithRetry() {
    askSomething()
    answerer.text("Half of it. And")
    answerer.finish("Half of it. And", cutOff: true)
    #expect(loop.state == .failed("The answer was cut off. Choose Retry, or ask again."))
    #expect(synthesizer.spoken.last == "The answer was cut off. Choose Retry, or ask again.")
  }

  @Test func aMessageThatCannotBeSentIsAnError() {
    answerer.asksSucceed = false
    answerer.failureWords = "Wait for the answer."
    askSomething()
    #expect(loop.state == .failed("Wait for the answer."))
    #expect(synthesizer.spoken == ["Wait for the answer."])
  }

  @Test func theRecognisersFailureIsSpokenAndStopsListening() {
    loop.begin()
    recognizer.emit(.failed("Allow the microphone and speech recognition in FXIsoscope's settings on your iPhone."))
    #expect(loop.state == .failed("Allow the microphone and speech recognition in FXIsoscope's settings on your iPhone."))
    #expect(recognizer.stops == 1)
    #expect(synthesizer.spoken.count == 1)
  }

  @Test func withoutAProviderTheDriverIsToldAndRetryTriesAgain() {
    let rig = CarVoiceLoopTests(newAnswerer: false, resumable: true)
    rig.loop.begin()
    #expect(rig.loop.state == .failed("Set up a provider in FXIsoscope's settings on your iPhone first."))
    #expect(rig.synthesizer.spoken == ["Set up a provider in FXIsoscope's settings on your iPhone first."])
    #expect(rig.recognizer.starts == 0)
    rig.loop.retry()
    #expect(rig.made.count == 2)
  }

  @Test func anAudioSessionThatCannotBeHadIsAnError() {
    audio.canActivate = false
    loop.begin()
    #expect(loop.state == .failed("I couldn't use the audio. Try again in a moment."))
    #expect(recognizer.starts == 0)
    // Not a failure to wait out: no second try.
    #expect(clock.pending == 0)
    #expect(audio.activations == 1)
  }

  @Test func aMissingPermissionIsSaidAsThePermissionNotAsTheAudio() {
    audio.canActivate = false
    audio.failure = .microphoneOff
    loop.begin()
    #expect(loop.state == .failed("The microphone is off. Allow it in FXIsoscope's settings on your iPhone."))
    #expect(clock.pending == 0)
    #expect(logged.lines.contains { $0.contains("microphoneOff") })
  }

  @Test func audioHeldByAnotherAppIsTriedOnceMoreAfterAWait() {
    audio.failure = .busy
    audio.failTries = 1
    loop.begin()
    // Waiting: nothing said, nothing listening yet.
    #expect(loop.state == .idle)
    #expect(recognizer.starts == 0)
    #expect(synthesizer.spoken.isEmpty)
    #expect(clock.waits == [CarVoiceLoop.audioRetryDelay])
    clock.fire()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 1)
    #expect(audio.activations == 2)
    #expect(logged.lines.contains { $0.contains("trying again") })
    #expect(logged.lines.contains { $0.contains("second try") })
  }

  @Test func audioStillHeldOnTheSecondTryIsSaidInTheCar() {
    audio.failure = .busy
    audio.canActivate = false
    loop.begin()
    clock.fire()
    #expect(loop.state == .failed("Another app is using the audio. Try again in a moment."))
    #expect(synthesizer.spoken == ["Another app is using the audio. Try again in a moment."])
    // One retry only.
    #expect(clock.pending == 0)
    #expect(audio.activations == 2)
    #expect(recognizer.starts == 0)
  }

  @Test func aRefusedMicrophoneIsRetriedToo() {
    audio.failure = .recordingRefused
    audio.failTries = 1
    loop.begin()
    clock.fire()
    #expect(loop.state == .listening)
  }

  @Test func endingDuringTheWaitDropsTheSecondTry() {
    audio.failure = .busy
    audio.failTries = 1
    loop.begin()
    loop.end()
    clock.fire()
    #expect(loop.state == .ended)
    #expect(recognizer.starts == 0)
    #expect(audio.activations == 1)
  }

  @Test func aNewerOpeningTakesOverFromOneWaiting() {
    audio.failure = .busy
    audio.failTries = 2
    loop.begin()
    loop.begin()
    #expect(clock.pending == 2)
    clock.fire()
    // Only the newer opening goes on: one conversation, one listening turn.
    #expect(recognizer.starts == 1)
    #expect(loop.state == .listening)
  }

  @Test func talkAfterAPauseAlsoTriesTheAudioTwice() {
    loop.begin()
    audio.interrupt()
    #expect(loop.state == .idle)
    audio.failure = .busy
    audio.failTries = audio.activations + 1
    loop.talk()
    #expect(loop.state == .idle)
    clock.fire()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  // MARK: Ending and Recent

  @Test func endingReleasesEverythingAndCutsTheAnswer() {
    askSomething()
    answerer.text("One. Two")
    loop.end()
    #expect(loop.state == .ended)
    #expect(synthesizer.stops == 1)
    #expect(answerer.stopCalls == 1)
    #expect(answerer.onProgress == nil)
    #expect(audio.deactivations == 1)
    #expect(loop.conversationID == nil)
    // Nothing more is heard from the old turn.
    recognizer.emit(.finished("late"))
    #expect(answerer.asked == ["hello"])
  }

  @Test func theLoopDrivesItsConversationAndLetsGoOfItAtTheEnd() {
    #expect(!answerer.driving)
    askSomething()
    #expect(answerer.driving)
    loop.end()
    #expect(!answerer.driving)
  }

  @Test func anInterruptionLetsGoOfTheDrivingPromptAndTalkTakesItAgain() {
    askSomething()
    #expect(answerer.driving)
    audio.interrupt()
    #expect(loop.state == .idle)
    #expect(!answerer.driving)
    loop.talk()
    #expect(loop.state == .listening)
    #expect(answerer.driving)
  }

  @Test func silentTurnsLetGoOfTheDrivingPromptAndTalkTakesItAgain() {
    loop.begin()
    for _ in 0..<CarVoiceLoop.maxSilentTurns { recognizer.emit(.finished("")) }
    #expect(loop.state == .idle)
    #expect(!answerer.driving)
    loop.talk()
    #expect(loop.state == .listening)
    #expect(answerer.driving)
  }

  @Test func anErrorLetsGoOfTheDrivingPromptAndRetryTakesItAgain() {
    askSomething()
    answerer.finish(failure: "The model is unreachable.")
    #expect(loop.state == .failed("The model is unreachable."))
    #expect(!answerer.driving)
    loop.retry()
    #expect(answerer.driving)
  }

  @Test func talkAfterAnErrorTakesTheDrivingPromptAgain() {
    askSomething()
    answerer.finish(failure: "The model is unreachable.")
    #expect(!answerer.driving)
    loop.talk()
    #expect(loop.state == .listening)
    #expect(answerer.driving)
  }

  @Test func carryingOnTheSameConversationAgainDrivesItAgain() {
    loop.begin()
    loop.end()
    #expect(!answerer.driving)
    loop.carryOn("c1")
    #expect(answerer.driving)
    // Opening another while one is in use ends the first, which lets go of it.
    loop.carryOn("c1")
    #expect(answerer.driving)
  }

  @Test func talkAfterTheEndStartsANewConversation() {
    loop.begin()
    loop.end()
    loop.talk()
    #expect(loop.state == .listening)
    #expect(made.count == 2)
  }

  @Test func carryingOnOpensThatConversation() {
    loop.carryOn("abc")
    #expect(made.resumed == ["abc"])
    #expect(loop.state == .listening)
  }

  @Test func carryingOnAConversationThatIsGoneIsAnError() {
    let rig = CarVoiceLoopTests(newAnswerer: true, resumable: false)
    rig.loop.carryOn("gone")
    #expect(rig.loop.state == .failed("I couldn't open that conversation."))
  }

  @Test func openingAnotherConversationEndsTheOneInUse() {
    askSomething()
    loop.carryOn("abc")
    #expect(answerer.stopCalls == 1)
    #expect(loop.state == .listening)
    #expect(audio.deactivations == 1)
  }

  // MARK: Commands and notes

  @Test func aNoteIsKeptConfirmedAloudAndNeverAsked() {
    loop.begin()
    recognizer.emit(.finished("Note that the invoice is due on Friday"))
    #expect(notes.notes.map(\.text) == ["the invoice is due on Friday"])
    #expect(notes.notes.first?.conversation == "c1")
    #expect(answerer.asked.isEmpty)
    #expect(synthesizer.spoken == ["Noted: the invoice is due on Friday"])
    // The microphone is off while the aside is said, and Stop is there to cut it short.
    #expect(loop.state == .speaking)
    #expect(recognizer.starts == 1)
    #expect(recognizer.stops == 1)

    synthesizer.finishSpeaking()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  @Test func stopCutsAnAsideShortAndWaitsForTalk() {
    loop.begin()
    recognizer.emit(.finished("note that milk"))
    #expect(loop.state == .speaking)
    loop.stop()
    #expect(synthesizer.stops == 1)
    #expect(loop.state == .idle)
    #expect(recognizer.starts == 1)
    // Nothing said later by the cut-off aside listens.
    synthesizer.finishSpeaking()
    #expect(recognizer.starts == 1)
    #expect(loop.state == .idle)
  }

  @Test func aNoteThatCouldNotBeSavedIsSaidSoAndNotScratchable() {
    let rig = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio, notes: FailingNotes(),
      newAnswerer: { [answerer] in answerer }, resumeAnswerer: { _ in nil })
    rig.begin()
    recognizer.emit(.finished("note that milk"))
    #expect(synthesizer.spoken == ["I couldn't keep that note."])
    synthesizer.finishSpeaking()
    recognizer.emit(.finished("scratch that"))
    #expect(synthesizer.spoken.last == "There's no note to remove.")
  }

  @Test func theConfirmationNamesOnlyTheFirstWordsOfALongNote() {
    loop.begin()
    recognizer.emit(.finished("remember to call Sam about the invoice and the new contract on Monday morning"))
    #expect(synthesizer.spoken == ["Noted: call Sam about the invoice and the new…"])
    #expect(notes.notes.first?.text == "call Sam about the invoice and the new contract on Monday morning")
  }

  @Test func theAsideIsToldAsSpeakingAndThenListening() {
    var states: [CarVoiceState] = []
    loop.begin()
    loop.onState = { states.append($0) }
    recognizer.emit(.finished("make a note that I parked on level two"))
    #expect(states == [.speaking])
    synthesizer.finishSpeaking()
    #expect(states == [.speaking, .listening])
    #expect(loop.state == .listening)
  }

  @Test func lateEventsOfTheNoteTurnAreDroppedWhileTheAsideIsSaid() {
    loop.begin()
    let first = recognizer.handlers[0]
    recognizer.emit(.finished("note that milk"))
    first(.finished("something else"))
    #expect(answerer.asked.isEmpty)
    #expect(notes.notes.count == 1)
  }

  @Test func scratchThatRightAfterANoteTakesItBack() {
    loop.begin()
    recognizer.emit(.finished("note that milk"))
    synthesizer.finishSpeaking()
    recognizer.emit(.finished("Scratch that."))
    #expect(notes.notes.isEmpty)
    #expect(synthesizer.spoken == ["Noted: milk", "Removed."])
    #expect(answerer.asked.isEmpty)
    synthesizer.finishSpeaking()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 3)
  }

  @Test func scratchThatWithNoNoteJustBeforeRemovesNothing() {
    loop.begin()
    recognizer.emit(.finished("note that milk"))
    synthesizer.finishSpeaking()
    recognizer.emit(.finished("what is the capital of Peru"))
    answerer.finish("Lima.")
    synthesizer.finishSpeaking()
    recognizer.emit(.finished("scratch that"))
    #expect(notes.notes.count == 1)
    #expect(synthesizer.spoken.last == "There's no note to remove.")
    #expect(answerer.asked == ["what is the capital of Peru"])
  }

  @Test func stopWhileListeningAsksNothingAndListensAgain() {
    loop.begin()
    recognizer.emit(.finished("stop"))
    #expect(answerer.asked.isEmpty)
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  @Test func aQuestionGoesToTheModelAsHeard() {
    askSomething("remember when we met?")
    #expect(answerer.asked == ["remember when we met?"])
    #expect(notes.notes.isEmpty)
  }

  @Test func withoutNotesTheWordsGoToTheModel() {
    let rig = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio,
      newAnswerer: { [answerer] in answerer }, resumeAnswerer: { _ in nil })
    rig.begin()
    recognizer.emit(.finished("note that milk"))
    #expect(answerer.asked == ["note that milk"])
  }

  @Test func anInterruptionDuringTheAsideWaitsForTalk() {
    loop.begin()
    recognizer.emit(.finished("note that milk"))
    audio.interrupt()
    #expect(loop.state == .idle)
    // The note is kept; nothing listens by itself afterwards.
    #expect(notes.notes.count == 1)
    synthesizer.finishSpeaking()
    #expect(loop.state == .idle)
  }
}
