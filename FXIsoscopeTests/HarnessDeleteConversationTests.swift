import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// The Move to Bin swipe (fx-macroharness's `delete-conversation`, which moves the package to
/// the Bin since 1.178.0, item 084233): the request, the row going on `conversation-removed`,
/// a refusal's text, and what a session row's swipe names and asks.
@MainActor
struct HarnessDeleteConversationTests {
  nonisolated private static let tabs =
    #"{"location":"ms","id":"2026-11-05-100000+1100-tabs","stamp":"2026-11-05-100000+1100","short":"tabs","slug":"tabs","last_active":1793833200,"active_elsewhere":false}"#
  nonisolated private static let other =
    #"{"location":"ms","id":"2026-11-06-090000+1100","stamp":"2026-11-06-090000+1100","short":"09:00","last_active":1793833200,"active_elsewhere":false}"#

  private func online(_ fake: FakeHarness, refusing: String? = nil) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      switch type {
      case "conversations":
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversations","req":"\#(req)","items":[\#(Self.tabs),\#(Self.other)]}"#
          ])
      case "delete-conversation":
        if let refusing {
          return .init(
            status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"\#(refusing)"}"#])
        }
        let name = object["conversation"] as? String ?? ""
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversation-removed","req":"\#(req)","location":"ms","conversation":"\#(name)-tabs","mail_recipient_cleared":false,"bin":"/Users/me/.Trash/tabs.agent"}"#
          ])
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

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func deletingSendsTheRequestAndTheRowGoes() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let name = "2026-11-05-100000+1100"
    #expect(await harness.deleteConversation(name, at: "ms") == nil)
    let sent = requests(fake, "delete-conversation")
    #expect(sent.count == 1)
    #expect(sent.first?["conversation"] as? String == name)
    #expect(sent.first?["location"] as? String == "ms")
    #expect(harness.conversations.items?.contains { $0.short == "tabs" } == false)
    #expect(harness.conversations.items?.contains { $0.short == "09:00" } == true)
    harness.suspend()
  }

  @Test func aRefusalComesBackAsItsTextAndTheRowStays() async {
    let fake = FakeHarness()
    let refusal = "agent not moved to the Bin (locked): another harness holds it"
    let harness = await online(fake, refusing: refusal)
    let text = await harness.deleteConversation("2026-11-05-100000+1100-tabs", at: "ms")
    #expect(text == refusal)
    #expect(harness.conversations.items?.count == 2)
    harness.suspend()
  }

  @Test func aSessionRowsSwipeNamesItsConversation() {
    let list = [
      HarnessConversation(
        location: "ms", id: "2026-11-05-100000+1100-tabs", stamp: "2026-11-05-100000+1100",
        short: "tabs", slug: "tabs")
    ]
    let known = HarnessScreen.deleteTarget(
      for: "2026-11-05-100000+1100", at: "ms", among: list)
    #expect(known?.id == "2026-11-05-100000+1100-tabs")
    #expect(known?.name == "tabs")
    let unknown = HarnessScreen.deleteTarget(for: "2026-11-09-100000+1100", at: "ms", among: nil)
    #expect(unknown?.id == "2026-11-09-100000+1100")
    #expect(unknown?.name == "", "the question never names the stamp")
    #expect(unknown?.title == "Move the agent to the Bin?")
    #expect(known?.title == "Move “tabs” to the Bin?")
    #expect(known?.message.contains("goes to the Bin with its conversation and files") == true)
    #expect(known?.message.contains("Put Back") == true)
    #expect(HarnessScreen.deleteTarget(for: nil, at: "ms", among: list) == nil)
  }
}

/// Archive in an inactive agent's menu (item 042951, scopekit 15.2.0's
/// `archive-conversation`): offered only by a hub that names the feature, the request, the
/// row going on `conversation-archived`, a refusal's text, and when the item is greyed.
@MainActor
struct HarnessArchiveConversationTests {
  nonisolated private static let tabs =
    #"{"location":"ms","id":"2026-11-05-100000+1100-tabs","stamp":"2026-11-05-100000+1100","short":"tabs","slug":"tabs","last_active":1793833200,"active_elsewhere":false}"#
  nonisolated private static let other =
    #"{"location":"ms","id":"2026-11-06-090000+1100","stamp":"2026-11-06-090000+1100","short":"09:00","last_active":1793833200,"active_elsewhere":false}"#
  nonisolated private static let helloArchiving =
    #"{"type":"hello","protocol":1,"version":"0.6.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1,"features":["archive-conversation"]}"#

  private func online(_ fake: FakeHarness, offers: Bool = true, refusing: String? = nil) async
    -> HarnessConnection
  {
    fake.streams = [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(3, resumed: false), offers ? Self.helloArchiving : FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      switch type {
      case "conversations":
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversations","req":"\#(req)","items":[\#(Self.tabs),\#(Self.other)]}"#
          ])
      case "archive-conversation":
        if let refusing {
          return .init(
            status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"\#(refusing)"}"#])
        }
        let name = object["conversation"] as? String ?? ""
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversation-archived","req":"\#(req)","location":"ms","conversation":"\#(name)","archived":"z_archive/tabs.agent","mail_recipient_cleared":false}"#
          ])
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

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func offeredOnlyWhenTheHubNamesIt() async {
    let offering = await online(FakeHarness())
    #expect(offering.canArchiveAgents)
    offering.suspend()
    let older = await online(FakeHarness(), offers: false)
    #expect(!older.canArchiveAgents)
    older.suspend()
  }

  @Test func archivingSendsTheRequestAndTheRowGoes() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let name = "2026-11-05-100000+1100-tabs"
    #expect(await harness.archiveConversation(name, at: "ms") == nil)
    let sent = requests(fake, "archive-conversation")
    #expect(sent.count == 1)
    #expect(sent.first?["conversation"] as? String == name)
    #expect(sent.first?["location"] as? String == "ms")
    #expect(harness.conversations.items?.contains { $0.short == "tabs" } == false)
    #expect(harness.conversations.items?.contains { $0.short == "09:00" } == true)
    harness.suspend()
  }

  @Test func aRefusalComesBackAsItsTextAndTheRowStays() async {
    let fake = FakeHarness()
    let harness = await online(fake, refusing: "It is running here: stop it first.")
    let text = await harness.archiveConversation("2026-11-05-100000+1100-tabs", at: "ms")
    #expect(text == "It is running here: stop it first.")
    #expect(harness.conversations.items?.count == 2)
    harness.suspend()
  }

  @Test func greyedWhileItRunsOrIsACopyOrOffline() {
    let idle = HarnessConversation(
      location: "ms", id: "2026-11-05-100000+1100-tabs", stamp: "2026-11-05-100000+1100",
      short: "tabs", slug: "tabs")
    #expect(HarnessScreen.canArchive(idle, online: true))
    #expect(!HarnessScreen.canArchive(idle, online: false), "offline")
    var elsewhere = idle
    elsewhere.activeElsewhere = true
    #expect(!HarnessScreen.canArchive(elsewhere, online: true), "running in another MICA")
    var running = idle
    running.session = "s1"
    #expect(!HarnessScreen.canArchive(running, online: true), "running here")
    var copy = idle
    copy.copy = true
    #expect(!HarnessScreen.canArchive(copy, online: true), "a copy of a package")
  }
}
