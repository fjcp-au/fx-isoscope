import Foundation
import MacroHarness
import MacsShared
import MicroProtocol
import Testing

@testable import FXIsoscope

/// A line sent at the prompt is drawn at once (scki-5). When the send is refused (it lost the
/// race to the prompt), the watch puts it on the queue instead (item 102447):
/// - the queue refused too: the drawn row goes, and the text comes back to send again;
/// - the queue took it: the drawn row goes (`withdrawSentLine`, scopekit 25.3.0) while the
///   queued chip shows it, and the echo draws one fresh row where it really happened, after
///   any output between, whether or not it carries an `origin`.
@MainActor
struct PendingLineRefusedTests {
  /// What the watch sent as input (each send's refusal handler), and what it queued.
  final class Sent {
    var refusals: [@Sendable (String) -> Void] = []
    let queued = Locked<[String]>([])
  }

  /// A watch at an open prompt, whose `queue` is answered `queue`.
  private func watch(
    queue: Result<String, HarnessCallFailure>
  ) -> (HarnessAgentWatch, Sent) {
    let sent = Sent()
    let queued = sent.queued
    let calls = HarnessSessionCalls(
      queue: { _, text in
        queued.withLock { $0.append(text) }
        return queue
      },
      unqueue: { _, _ in .success(()) },
      pause: { _ in .success(()) })
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { _, refused in
      sent.refusals.append(refused)
    }
    watch.attached()
    watch.receive(.event(session: "s1", payload: Self.prompt))
    return (watch, sent)
  }

  private static let prompt =
    #"{"type":"prompt","percent":12,"marker":"","time":"t","provider":"claude","conversation":"101010"}"#

  /// The harness's live entry for `text`, with `origin` when it set one.
  private static func echo(_ text: String, origin: String? = nil, seq: Int = 7) -> String {
    let origin = origin.map { #","origin":"\#($0)""# } ?? ""
    return #"{"type":"entry","entry":{"kind":"user","seq":\#(seq),"at":"t","text":"\#(text)"\#(origin)}}"#
  }

  /// The screen's rows (`TranscriptRows`).
  private func allRows(_ watch: HarnessAgentWatch) -> [TranscriptRow] {
    TranscriptRows.rows(of: watch.transcript)
  }

  /// Whether `row` draws an entry that shows `text`.
  private func shows(_ row: TranscriptRow, _ text: String, in watch: HarnessAgentWatch) -> Bool {
    guard let id = row.entry, let entry = watch.transcript.entries.first(where: { $0.id == id }) else {
      return false
    }
    return "\(entry.content)".contains(text)
  }

  /// The rows the screen draws that show `text`.
  private func rows(showing text: String, in watch: HarnessAgentWatch) -> [TranscriptRow] {
    allRows(watch).filter { shows($0, text, in: watch) }
  }

  /// Sends "hello" at the prompt, and has the harness refuse the send.
  private func sendRefused(_ watch: HarnessAgentWatch, _ sent: Sent) throws {
    #expect(watch.submit("hello"))
    #expect(rows(showing: "hello", in: watch).count == 1, "drawn at once")
    let refuse = try #require(sent.refusals.last)
    refuse("another watcher answered the prompt")
  }

  @Test func aLineTheQueueRefusesTooIsNotLeftLookingSent() async throws {
    let (watch, sent) = watch(queue: .failure(HarnessCallFailure(message: "Queue full")))
    try sendRefused(watch, sent)
    #expect(await eventually { watch.transcript.returnedText?.text == "hello" })
    #expect(sent.queued.current == ["hello"])
    #expect(rows(showing: "hello", in: watch).isEmpty, "the drawn row goes")
    #expect(watch.transcript.pendingSubmissionRows.isEmpty)
  }

  @Test func aLineMovedToTheQueueIsNotDrawnWhileTheChipShowsIt() async throws {
    let (watch, sent) = watch(queue: .success("q1"))
    try sendRefused(watch, sent)
    #expect(await eventually { sent.queued.current == ["hello"] })
    #expect(rows(showing: "hello", in: watch).isEmpty, "the queued chip shows it")
    #expect(watch.transcript.returnedText == nil)
  }

  @Test func aQueuedLineWhoseEchoCarriesAnOriginShowsOnce() async throws {
    let (watch, sent) = watch(queue: .success("q1"))
    try sendRefused(watch, sent)
    #expect(await eventually { sent.queued.current == ["hello"] })
    watch.receive(.event(session: "s1", payload: Self.echo("hello", origin: "harness")))
    #expect(rows(showing: "hello", in: watch).count == 1)
  }

  @Test func aQueuedLineWhoseEchoClaimsTheRowShowsOnce() async throws {
    let (watch, sent) = watch(queue: .success("q1"))
    try sendRefused(watch, sent)
    #expect(await eventually { sent.queued.current == ["hello"] })
    watch.receive(.event(session: "s1", payload: Self.echo("hello")))
    #expect(rows(showing: "hello", in: watch).count == 1)
    #expect(watch.transcript.pendingSubmissionRows.isEmpty)
  }

  /// The refused send lets the other watcher's line take the prompt and its turn run; the
  /// queue delivers this line at the next prompt, so its row comes after the other line, not
  /// at the send. (A live assistant entry isn't drawn: answers come through the reply
  /// stream, so the other watcher's line is what shows between.)
  @Test func aQueuedLineShowsAfterTheTurnThatRanBeforeIt() async throws {
    let (watch, sent) = watch(queue: .success("q1"))
    try sendRefused(watch, sent)
    #expect(await eventually { sent.queued.current == ["hello"] })
    watch.receive(.event(session: "s1", payload: Self.echo("from the Mac", seq: 6)))
    watch.receive(.event(session: "s1", payload: Self.echo("hello")))
    let shown = allRows(watch)
    let other = try #require(shown.firstIndex { shows($0, "from the Mac", in: watch) })
    let hello = try #require(shown.firstIndex { shows($0, "hello", in: watch) })
    #expect(rows(showing: "hello", in: watch).count == 1)
    #expect(hello > other, "the line shows where it was really taken")
  }

  /// A line moved to the queue and echoed with an `origin` leaves nothing behind for a later
  /// line of the same text to claim.
  @Test func theSameTextQueuedThenSentShowsOnceEach() async throws {
    let (watch, sent) = watch(queue: .success("q1"))
    try sendRefused(watch, sent)
    #expect(await eventually { sent.queued.current == ["hello"] })
    watch.receive(.event(session: "s1", payload: Self.echo("hello", origin: "harness")))
    watch.receive(.event(session: "s1", payload: Self.prompt))
    #expect(watch.submit("hello"))
    watch.receive(.event(session: "s1", payload: Self.echo("hello", seq: 9)))
    #expect(rows(showing: "hello", in: watch).count == 2, "one each")
    #expect(watch.transcript.pendingSubmissionRows.isEmpty, "the second echo claimed its own row")
  }

  @Test func aLineSentWithoutARefusalIsDrawnAsBefore() {
    let (watch, _) = watch(queue: .success("q1"))
    #expect(watch.submit("hello"))
    #expect(rows(showing: "hello", in: watch).count == 1)
  }
}
