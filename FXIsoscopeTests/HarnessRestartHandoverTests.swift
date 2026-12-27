import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// A `/restart` of MICA (fx-macroharness 1.97.0): the old session's end names its
/// replacement (`replaced_by`), and the screen on the old one moves to the new one with no
/// "session ended" state. An end without one is an end as usual.
@MainActor
struct HarnessRestartHandoverTests {
  nonisolated private static let stamp = "2026-11-05-100000+1100"

  private func online(_ fake: FakeHarness) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "attach":
        return .init(
          status: 200,
          lines: [
            #"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#
          ])
      case "conversations":
        return .init(
          status: 200, lines: [#"{"type":"conversations","req":"\#(req)","items":[]}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.conversations.items != nil })
    try? await Task.sleep(for: .milliseconds(100))
    return harness
  }

  /// One line as the stream delivers it (an end's `replaced_by` rides in its reason).
  private func say(_ harness: HarnessConnection, _ line: String) {
    guard let message = HarnessMessage(line: line) else {
      Issue.record("not a message: \(line)")
      return
    }
    harness.handle(.message(message))
  }

  private func started(_ harness: HarnessConnection, _ session: String) {
    say(
      harness,
      #"{"type":"session-started","session":"\#(session)","kind":"agent","location":"ms","summary":{"state":"idle","conversation":"\#(Self.stamp)","title":"Tabs work"}}"#
    )
  }

  @Test func aRestartHandsTheScreenOverWithoutEnding() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, "s1")
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })

    started(harness, "s2")
    say(
      harness,
      #"{"type":"session-ending","session":"s1","reason":"restarting","replaced_by":"s2"}"#)
    #expect(harness.handovers["s1"] == "s2")
    #expect(!watch.hasEnded, "no session ended state")
    #expect(harness.sessions.map(\.session) == ["s2"], "the row is the new session's")

    say(
      harness,
      #"{"type":"session-ended","session":"s1","reason":"restarting","code":0,"replaced_by":"s2"}"#
    )
    #expect(!watch.hasEnded)
    #expect(harness.handovers["s1"] == "s2")

    // The screen then watches the new session, whose history replays as usual.
    let next = harness.watch("s2")
    #expect(next !== watch)
    #expect(await eventually { next.isAttached })
    #expect(!next.hasEnded)
    harness.suspend()
  }

  /// The race macs met (arch backlog 20261124063850): the replacement's `session-started`
  /// comes first, with no summary yet, and a screen may open on it before the old session's
  /// `session-ending`. The phone draws no row of its own: the list is the registry's, so the
  /// old row goes at `session-ending`, the new one is the only one, and the screen opened on
  /// the replacement is the one the handover moves to; nothing ends.
  @Test func aScreenOnTheReplacementBeforeTheHandoverLeavesOneRow() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, "s1")
    let old = harness.watch("s1")
    #expect(await eventually { old.isAttached })

    say(harness, #"{"type":"session-started","session":"s2","kind":"agent","location":"ms"}"#)
    let early = harness.watch("s2")
    #expect(await eventually { early.isAttached })
    say(
      harness,
      #"{"type":"session-ending","session":"s1","reason":"restarting","replaced_by":"s2"}"#)
    #expect(harness.sessions.map(\.session) == ["s2"], "one row, the replacement's")
    #expect(harness.watch("s2") === early, "the handover moves to the screen already there")
    say(
      harness,
      #"{"type":"session-ended","session":"s1","reason":"restarting","code":0,"replaced_by":"s2"}"#
    )
    #expect(!old.hasEnded && !early.hasEnded, "nothing ends: no red cross")
    #expect(harness.sessions.map(\.session) == ["s2"])
    harness.suspend()
  }

  @Test func aRestartWithoutAReplacementEndsAsUsual() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, "s1")
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })

    say(harness, #"{"type":"session-ending","session":"s1","reason":"restarting"}"#)
    say(harness, #"{"type":"session-ended","session":"s1","reason":"restarting","code":1}"#)
    #expect(harness.handovers.isEmpty)
    #expect(watch.hasEnded)
    #expect(harness.sessions.isEmpty)
    harness.suspend()
  }

  @Test func aReplacementOnAnyOtherReasonIsNotAHandover() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    started(harness, "s1")
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })

    say(
      harness,
      #"{"type":"session-ended","session":"s1","reason":"exited","code":0,"replaced_by":"s2"}"#)
    #expect(harness.handovers.isEmpty)
    #expect(watch.hasEnded)
    harness.suspend()
  }
}
