import Testing

@testable import FXIsoscope

/// The car scene going to the background and coming back, driven through the fake loop.
@MainActor
struct CarSceneLifecycleTests {
  let recognizer = FakeRecognizer()
  let synthesizer = FakeSynthesizer()
  let audio = FakeAudio()
  let answerer = FakeAnswerer()
  let loop: CarVoiceLoop
  let lifecycle: CarSceneLifecycle
  /// The states the car's screen was told to show.
  let shown = Shown()

  @MainActor
  final class Shown { var states: [CarVoiceState] = [] }

  init() {
    let answerer = answerer
    let loop = CarVoiceLoop(
      recognizer: recognizer, synthesizer: synthesizer, audio: audio, notes: CarNotes(),
      newAnswerer: { answerer }, resumeAnswerer: { _ in answerer })
    let shown = shown
    self.loop = loop
    lifecycle = CarSceneLifecycle(loop: loop, log: { _ in }) { shown.states.append($0) }
  }

  @Test func theBackgroundEndsTheLoopAndLetsGoOfTheAudio() {
    loop.begin()
    recognizer.emit(.finished("hello"))
    lifecycle.didEnterBackground()
    #expect(loop.state == .ended)
    #expect(audio.deactivations == 1)
    #expect(synthesizer.stops == 1)
    #expect(answerer.stopCalls == 1)
    #expect(shown.states == [.ended])
    // Nothing more is heard from the old turn.
    recognizer.emit(.finished("late"))
    #expect(answerer.asked == ["hello"])
  }

  @Test func comingBackShowsNewAndStartsNothing() {
    loop.begin()
    lifecycle.didEnterBackground()
    let starts = recognizer.starts
    lifecycle.willEnterForeground()
    #expect(shown.states == [.ended, .ended])
    #expect(loop.state == .ended)
    #expect(recognizer.starts == starts)
  }

  @Test func newAfterComingBackStartsANewConversation() {
    loop.begin()
    lifecycle.didEnterBackground()
    lifecycle.willEnterForeground()
    loop.talk()
    #expect(loop.state == .listening)
    #expect(recognizer.starts == 2)
  }

  // MARK: Starting

  @Test func theTemplateShownInFrontBeginsTheLoopOnce() {
    lifecycle.templateCompleted(shown: true, inFront: true, error: "")
    #expect(lifecycle.begun)
    #expect(recognizer.starts == 1)
    #expect(loop.state == .listening)
    // The fallback and a later foreground begin nothing more.
    lifecycle.completionTimedOut(inFront: true)
    lifecycle.willEnterForeground()
    #expect(recognizer.starts == 1)
    #expect(audio.activations == 1)
  }

  @Test func theForegroundBeforeTheCompletionBeginsNothing() {
    lifecycle.willEnterForeground()
    #expect(!lifecycle.begun)
    #expect(audio.activations == 0)
    // The completion then begins it.
    lifecycle.templateCompleted(shown: true, inFront: true, error: "")
    #expect(lifecycle.begun)
    #expect(recognizer.starts == 1)
  }

  @Test func theCompletionInTheBackgroundWaitsForTheForeground() {
    lifecycle.templateCompleted(shown: true, inFront: false, error: "")
    #expect(!lifecycle.begun)
    #expect(audio.activations == 0)
    lifecycle.willEnterForeground()
    #expect(lifecycle.begun)
    #expect(recognizer.starts == 1)
    // Coming back again does not begin it a second time.
    lifecycle.willEnterForeground()
    #expect(recognizer.starts == 1)
  }

  @Test func theFallbackInTheBackgroundBeginsNothingUntilTheForeground() {
    lifecycle.completionTimedOut(inFront: false)
    #expect(!lifecycle.begun)
    #expect(audio.activations == 0)
    lifecycle.willEnterForeground()
    #expect(lifecycle.begun)
    #expect(recognizer.starts == 1)
  }

  @Test func theFallbackInFrontBeginsTheLoop() {
    lifecycle.completionTimedOut(inFront: true)
    #expect(lifecycle.begun)
    #expect(recognizer.starts == 1)
    // A late completion changes nothing.
    lifecycle.templateCompleted(shown: true, inFront: true, error: "")
    #expect(recognizer.starts == 1)
  }

  @Test func aTemplateThatFailedToShowNeverBegins() {
    lifecycle.templateCompleted(shown: false, inFront: true, error: "refused")
    lifecycle.willEnterForeground()
    lifecycle.completionTimedOut(inFront: true)
    #expect(!lifecycle.begun)
    #expect(audio.activations == 0)
    #expect(recognizer.starts == 0)
  }

  @Test func leavingBeforeTheFirstBeginThenComingBackBegins() {
    lifecycle.templateCompleted(shown: true, inFront: false, error: "")
    lifecycle.didEnterBackground()
    #expect(audio.activations == 0)
    lifecycle.willEnterForeground()
    #expect(lifecycle.begun)
    #expect(loop.state == .listening)
  }

  @Test func theBackgroundBeforeAnythingStartedIsHarmless() {
    lifecycle.didEnterBackground()
    lifecycle.willEnterForeground()
    #expect(loop.state == .ended)
    #expect(audio.activations == 0)
  }
}
