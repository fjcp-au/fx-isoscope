import CarPlay
import Foundation
import Testing
import UIKit

@testable import FXIsoscope

/// Carries a value to another thread in a test.
private final class Box<Value>: @unchecked Sendable {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// CarPlay may call a button's, a list item's or a template's handler on any thread; each must do
/// its work on the main thread without trapping (1.128.1 asserted the main actor, which trapped
/// off it).
struct CarCallbackTests {
  @Test func workCalledOffTheMainThreadRunsOnTheMainThread() async {
    let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      DispatchQueue.global().async {
        CarCallback.onMain { continuation.resume(returning: Thread.isMainThread) }
      }
    }
    #expect(onMain)
  }

  @MainActor @Test func workCalledOnTheMainThreadRunsAtOnce() {
    let flag = Box(false)
    CarCallback.onMain { flag.value = true }
    #expect(flag.value)
  }

  @MainActor @Test func aButtonCalledOffTheMainThreadWorksOnTheMainThread() async {
    let button = Box(CPButton(image: UIImage(), handler: nil))
    let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      let handler = Box(CarCallback.button { continuation.resume(returning: Thread.isMainThread) })
      DispatchQueue.global().async { handler.value(button.value) }
    }
    #expect(onMain)
  }

  @MainActor @Test func aBarButtonCalledOffTheMainThreadWorksOnTheMainThread() async {
    let button = Box(CPBarButton(title: "Recent", handler: nil))
    let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      let handler = Box(CarCallback.barButton { continuation.resume(returning: Thread.isMainThread) })
      DispatchQueue.global().async { handler.value(button.value) }
    }
    #expect(onMain)
  }

  @MainActor @Test func aListItemCalledOffTheMainThreadWorksOnTheMainThreadAndCompletes() async {
    let item = Box(CPListItem(text: "New conversation", detailText: nil))
    let completed = Box(false)
    let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      let handler = Box(CarCallback.listItem { continuation.resume(returning: Thread.isMainThread) })
      DispatchQueue.global().async { handler.value(item.value, { completed.value = true }) }
    }
    #expect(onMain)
    #expect(completed.value)
  }

  @Test func aCompletionCalledOffTheMainThreadReportsOnTheMainThreadWithTheErrorInWords() async {
    struct Refused: Error {}
    let heard = await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
      let handler = Box(
        CarCallback.completion { shown, error in
          continuation.resume(returning: ["\(shown)", error, "\(Thread.isMainThread)"])
        })
      DispatchQueue.global().async { handler.value(false, Refused()) }
    }
    #expect(heard[0] == "false")
    #expect(heard[1].contains("Refused"))
    #expect(heard[2] == "true")
  }

  @Test func aCompletionWithNoErrorSaysSo() async {
    let words = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
      let handler = Box(CarCallback.completion { _, error in continuation.resume(returning: error) })
      DispatchQueue.global().async { handler.value(true, nil) }
    }
    #expect(words == "no error")
  }
}

/// The phone's microphone as the recogniser needs it.
struct CarMicrophoneTests {
  @Test func aFormatNeedsASampleRateAndAChannel() {
    #expect(CarMicrophone.usable(sampleRate: 48_000, channels: 1))
    #expect(CarMicrophone.usable(sampleRate: 16_000, channels: 2))
    #expect(!CarMicrophone.usable(sampleRate: 0, channels: 1))
    #expect(!CarMicrophone.usable(sampleRate: 48_000, channels: 0))
    #expect(!CarMicrophone.usable(sampleRate: 0, channels: 0))
  }

  @Test func theCarSaysWhatIsWrongInPlainWords() {
    #expect(CarMicrophone.unusableWords.contains("microphone"))
  }
}
