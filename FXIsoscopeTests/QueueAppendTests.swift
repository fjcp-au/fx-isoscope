import Foundation
import MacroHarness
import Observation
import Testing

@testable import FXIsoscope

/// Send adds to the queued message, and a long press queues a new one (arch's agents-mail
/// design, item 2; scki 6.22.0's `queue(append:)` and `QueuedEntries.lastAppendable`).
@MainActor
struct QueueAppendTests {
  private func watch() -> (HarnessAgentWatch, Locked<[HarnessRequest]>) {
    let requests = Locked<[HarnessRequest]>([])
    let calls = HarnessSessionCalls(
      queue: { session, text in
        requests.withLock { $0.append(.queue(session: session, text: text)) }
        return .success("q9")
      },
      unqueue: { _, _ in .success(()) },
      pause: { _ in .success(()) },
      append: { session, text in
        requests.withLock { $0.append(.queue(session: session, text: text, append: true)) }
        return .success("q1")
      })
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { _, _ in }
    watch.attached()
    return (watch, requests)
  }

  private func busy(queued: [HarnessQueuedLine]) -> HarnessSessionSummary {
    HarnessSessionSummary(state: "running", activity: "working", queued: queued)
  }

  private let mine = HarnessQueuedLine(id: "q1", source: "watcher", client: 5, text: "first")

  /// An unchanged summary assigns nothing the screen observes, so it doesn't redraw
  /// (045059's isos-4).
  @Test func anUnchangedSummaryDoesNotRedraw() {
    let (watch, _) = watch()
    watch.summaryChanged(busy(queued: [mine]))
    let redrawn = Locked(false)
    withObservationTracking {
      _ = watch.queued
      _ = watch.harnessPausing
    } onChange: {
      redrawn.withLock { $0 = true }
    }
    watch.summaryChanged(busy(queued: [mine]))
    #expect(!redrawn.current)
    watch.summaryChanged(busy(queued: []))
    #expect(redrawn.current, "a change still redraws")
  }

  @Test func withNothingQueuedALineIsANewEntry() async {
    let (watch, requests) = watch()
    watch.summaryChanged(busy(queued: []))
    #expect(watch.appendTarget == nil)
    #expect(watch.submit("first"))
    #expect(await eventually { requests.current == [.queue(session: "s1", text: "first")] })
  }

  @Test func withSomethingQueuedSendAddsToIt() async {
    let (watch, requests) = watch()
    watch.summaryChanged(busy(queued: [mine]))
    #expect(watch.appendTarget == mine)
    #expect(watch.submit("second"))
    #expect(
      await eventually {
        requests.current == [.queue(session: "s1", text: "second", append: true)]
      })
  }

  @Test func queueAsNewMakesAnEntryOfItsOwn() async {
    let (watch, requests) = watch()
    watch.summaryChanged(busy(queued: [mine]))
    #expect(watch.submit("separate", asNew: true))
    #expect(await eventually { requests.current == [.queue(session: "s1", text: "separate")] })
  }

  @Test func mailsEntryAndAShellLineAreNotAddedTo() {
    let (watch, _) = watch()
    watch.summaryChanged(
      busy(queued: [HarnessQueuedLine(id: "m1", source: "mail", text: "check your macromail")]))
    #expect(watch.appendTarget == nil)
    watch.summaryChanged(
      busy(queued: [mine, HarnessQueuedLine(id: "q2", source: "watcher", text: "$ ls")]))
    #expect(watch.appendTarget == nil)
  }

  @Test func atThePromptNothingIsAppended() {
    let (watch, _) = watch()
    watch.summaryChanged(busy(queued: [mine]))
    watch.receive(
      .event(
        session: "s1",
        payload:
          #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#
      ))
    #expect(watch.transcript.gate != nil)
    #expect(watch.appendTarget == nil)
  }

  @Test func anEndedSessionHasNothingToAddTo() {
    let (watch, _) = watch()
    watch.summaryChanged(busy(queued: [mine]))
    watch.ended(nil)
    #expect(watch.appendTarget == nil)
  }

  @Test func theHintSaysHowToQueueANewOne() {
    #expect(HarnessAgentScreen.appendHint.contains("Hold Send"))
  }
}
