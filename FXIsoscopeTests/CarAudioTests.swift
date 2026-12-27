import AVFAudio
import Foundation
import Testing

@testable import FXIsoscope

/// The car's audio failures: what each is called, what the car says, which are tried again, and
/// the log the user reads off the phone.
struct CarAudioFailureTests {
  @Test func eachFailureHasItsOwnWordsForTheCar() {
    let all: [CarAudioFailure] = [.microphoneOff, .speechOff, .busy, .recordingRefused, .other]
    #expect(Set(all.map(\.words)).count == all.count)
    #expect(CarAudioFailure.other.words == "I couldn't use the audio. Try again in a moment.")
    #expect(CarAudioFailure.microphoneOff.words.contains("iPhone"))
    #expect(CarAudioFailure.speechOff.words.contains("Speech recognition"))
    #expect(CarAudioFailure.busy.words.contains("Another app"))
  }

  @Test func onlyTheOnesThatMayPassAreTriedAgain() {
    #expect(CarAudioFailure.busy.retryable)
    #expect(CarAudioFailure.recordingRefused.retryable)
    #expect(!CarAudioFailure.microphoneOff.retryable)
    #expect(!CarAudioFailure.speechOff.retryable)
    #expect(!CarAudioFailure.other.retryable)
  }

  @Test func permissionsAreCheckedMicrophoneFirst() {
    #expect(CarAudioFailure.permission(microphone: true, speech: true) == nil)
    #expect(CarAudioFailure.permission(microphone: false, speech: true) == .microphoneOff)
    #expect(CarAudioFailure.permission(microphone: true, speech: false) == .speechOff)
    #expect(CarAudioFailure.permission(microphone: false, speech: false) == .microphoneOff)
  }

  @Test func sessionErrorCodesAreSortedByTheirFourCharacterNames() {
    // '!pri' insufficient priority, '!int' can't interrupt others, '!act' busy,
    // '!res' resource not available, '!pla' can't start playing, 'siri'.
    for code in [561_017_449, 560_557_684, 560_030_580, 561_145_203, 561_015_905, 1_936_290_409] {
      #expect(CarAudioFailure.classify(code: code) == .busy)
    }
    // '!rec' can't start recording.
    #expect(CarAudioFailure.classify(code: 561_145_187) == .recordingRefused)
    // -50 (a bad parameter), and anything unknown.
    #expect(CarAudioFailure.classify(code: -50) == .other)
    #expect(CarAudioFailure.classify(code: 0) == .other)
  }

  @Test func theCodesAreTheFourCharactersReadAsANumber() {
    func code(_ name: String) -> Int { name.utf8.reduce(0) { $0 << 8 | Int($1) } }
    #expect(code("!pri") == 561_017_449)
    #expect(code("!int") == 560_557_684)
    #expect(code("!act") == 560_030_580)
    #expect(code("!res") == 561_145_203)
    #expect(code("!pla") == 561_015_905)
    #expect(code("siri") == 1_936_290_409)
    #expect(code("!rec") == 561_145_187)
  }

  /// iOS 27's `didBecomeInactiveNotification` (item 110955): only the system making the
  /// session inactive interrupts the car's loop, never the app's own deactivation.
  @Test func onlyTheSystemMakingTheSessionInactiveInterrupts() {
    #expect(AppleCarAudioSession.interrupts(source: .system))
    #expect(!AppleCarAudioSession.interrupts(source: .app))
    #expect(!AppleCarAudioSession.interrupts(source: nil))
  }
}

struct CarAudioLogTests {
  private func defaults() -> UserDefaults {
    let suite = "CarAudioLogTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  @Test func linesAreKeptNewestFirstWithTheirTime() {
    let defaults = defaults()
    #expect(CarAudioLog.lines(defaults: defaults).isEmpty)
    CarAudioLog.record("first", defaults: defaults)
    CarAudioLog.record("second", defaults: defaults)
    let lines = CarAudioLog.lines(defaults: defaults)
    #expect(lines.count == 2)
    #expect(lines[0].hasSuffix("second"))
    #expect(lines[1].hasSuffix("first"))
    #expect(lines[0].count > "second".count)
  }

  @Test func onlyTheLastFewAreKept() {
    let defaults = defaults()
    for number in 1...(CarAudioLog.limit + 5) { CarAudioLog.record("line \(number)", defaults: defaults) }
    let lines = CarAudioLog.lines(defaults: defaults)
    #expect(lines.count == CarAudioLog.limit)
    #expect(lines[0].hasSuffix("line \(CarAudioLog.limit + 5)"))
  }

  @Test func clearingEmptiesIt() {
    let defaults = defaults()
    CarAudioLog.record("something", defaults: defaults)
    CarAudioLog.clear(defaults: defaults)
    #expect(CarAudioLog.lines(defaults: defaults).isEmpty)
  }
}
