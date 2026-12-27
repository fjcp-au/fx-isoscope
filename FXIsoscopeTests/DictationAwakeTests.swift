import Foundation
import Testing

@testable import FXIsoscope

/// The user, 16 Nov: the phone must not auto-lock while FXDictate is recording (the red
/// microphone), and never stay unlocked-forever afterwards.
@MainActor final class FakeIdleTimer: IdleTimerControl {
  var isIdleTimerDisabled = false
}

@MainActor struct DictationAwakeTests {
  let timer = FakeIdleTimer()
  let awake: DictationAwake
  let first = UUID()
  let second = UUID()

  init() { awake = DictationAwake(timer: timer) }

  @Test func onlyARecordingOnScreenInFrontKeepsTheScreenAwake() {
    typealias Awake = DictationAwake
    #expect(Awake.keepsAwake(state: .recording, onScreen: true, sceneActive: true))
    #expect(!Awake.keepsAwake(state: .recording, onScreen: false, sceneActive: true), "screen closed")
    #expect(!Awake.keepsAwake(state: .recording, onScreen: true, sceneActive: false), "in the background")
    for state in [FXDictateClient.State.idle, .waiting, .transcribing, .unavailable] {
      #expect(!Awake.keepsAwake(state: state, onScreen: true, sceneActive: true), "\(state)")
    }
  }

  @Test func theTimerIsOffWhileRecordingAndBackOnWhenItEnds() {
    awake.report(first, awake: true)
    #expect(timer.isIdleTimerDisabled)
    awake.report(first, awake: false)
    #expect(!timer.isIdleTimerDisabled)
  }

  @Test func twoScreensKeepItOffUntilBothAreDone() {
    awake.report(first, awake: true)
    awake.report(second, awake: true)
    awake.report(first, awake: false)
    #expect(timer.isIdleTimerDisabled, "the other screen is still recording")
    awake.report(second, awake: false)
    #expect(!timer.isIdleTimerDisabled)
  }

  @Test func reportingTheSameThingTwiceChangesNothing() {
    awake.report(first, awake: true)
    awake.report(first, awake: true)
    awake.report(first, awake: false)
    #expect(!timer.isIdleTimerDisabled, "one button, one claim")
  }

  @Test func neverTouchesATimerSomethingElseSet() {
    timer.isIdleTimerDisabled = true
    awake.report(first, awake: false)
    #expect(timer.isIdleTimerDisabled, "nothing of ours to undo")
  }
}
