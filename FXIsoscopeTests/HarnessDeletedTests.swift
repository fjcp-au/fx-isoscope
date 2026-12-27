import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// A session whose conversation MICA deleted (fx-macroharness 1.1.0: `session-ending` and
/// `session-ended` with the reason `conversation-deleted`): its row goes with no ended
/// state, its conversation isn't listed as inactive, and a screen on it is told to leave.
@MainActor
struct HarnessDeletedTests {
  nonisolated private static let stamp = "2026-11-05-100000+1100"
  /// The conversations list as a snapshot taken before the session named it: inactive.
  nonisolated private static let tabs =
    #"{"location":"ms","id":"2026-11-05-100000+1100-tabs","stamp":"2026-11-05-100000+1100","short":"tabs","slug":"tabs","last_active":1793833200,"active_elsewhere":false}"#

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
      case "conversations":
        return .init(
          status: 200,
          lines: [#"{"type":"conversations","req":"\#(req)","items":[\#(Self.tabs)]}"#])
      case "attach":
        return .init(
          status: 200,
          lines: [
            #"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"agent","location":"ms"}"#
          ])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.conversations.items != nil })
    try? await Task.sleep(for: .milliseconds(100))  // the first list is in
    return harness
  }

  private func say(_ harness: HarnessConnection, _ line: String) {
    guard let message = HarnessMessage(line: line) else {
      Issue.record("not a message: \(line)")
      return
    }
    harness.handle(.message(message))
  }

  /// `s1`, an agent session running the conversation "Tabs work", watched on screen.
  private func running(_ harness: HarnessConnection) async -> HarnessAgentWatch {
    say(
      harness,
      #"{"type":"session-started","session":"s1","kind":"agent","location":"ms","summary":{"state":"idle","conversation":"\#(Self.stamp)","package":"Tabs work.agent"}}"#
    )
    let watch = harness.watch("s1")
    #expect(await eventually { watch.isAttached })
    #expect(harness.sessions.map(\.session) == ["s1"])
    #expect(harness.inactiveConversations.isEmpty, "the live session runs it")
    return watch
  }

  @Test func theReasonIsReadFromTheWire() {
    #expect(HarnessEndReason(wire: "conversation-deleted").isConversationDeleted)
    #expect(!HarnessEndReason(wire: "exited").isConversationDeleted)
    #expect(!HarnessEndReason(wire: "stopped").isConversationDeleted)
  }

  @Test func aDeletedConversationsSessionLeavesNoRow() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await running(harness)

    say(harness, #"{"type":"session-ending","session":"s1","reason":"conversation-deleted"}"#)
    #expect(harness.sessions.isEmpty, "no ended row")
    #expect(watch.conversationDeleted, "its screen goes back to the list")
    #expect(harness.deletion?.text == "“Tabs work” was deleted.")
    #expect(harness.inactiveConversations.isEmpty, "nor an inactive one")

    let notice = harness.deletion
    say(
      harness,
      #"{"type":"session-ended","session":"s1","reason":"conversation-deleted","code":0}"#)
    #expect(harness.deletion == notice, "said once")
    #expect(await eventually { harness.conversations.items != nil })
    #expect(harness.inactiveConversations.isEmpty, "the list catching up doesn't bring it back")

    harness.clearDeletion(notice!.id)
    #expect(harness.deletion == nil)
    harness.unwatch("s1")
    harness.suspend()
  }

  @Test func anOrdinaryEndIsAsBefore() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = await running(harness)
    say(harness, #"{"type":"session-ended","session":"s1","reason":"exited","code":0}"#)
    #expect(harness.sessions.isEmpty)
    #expect(watch.hasEnded)
    #expect(!watch.conversationDeleted, "its screen stays, saying it ended")
    #expect(harness.deletion == nil)
    #expect(
      await eventually { harness.inactiveConversations.map(\.stamp) == [Self.stamp] },
      "its conversation is inactive now")
    harness.unwatch("s1")
    harness.suspend()
  }

  @Test func aNameMICAHadntGivenReadsPlainly() {
    #expect(
      HarnessConnection.Deletion(session: "s1", title: nil).text == "The agent was deleted.")
  }
}
