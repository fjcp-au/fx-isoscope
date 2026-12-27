import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// Rename… (fx-macroharness `rename-conversation`, scopekit 6.29.0): offered only when the
/// hub's `hello` names it, the request by stamp, the list asked for again, a pending
/// rename, a refusal's text, the alert's field and warning, and the rows keyed by the stamp
/// a rename keeps.
@MainActor
struct HarnessRenameConversationTests {
  nonisolated private static let stamp = "2026-11-05-100000+1100"
  nonisolated private static let helloRenaming =
    #"{"type":"hello","protocol":1,"version":"1.125.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1,"features":["rename-conversation"]}"#

  nonisolated private static func item(_ slug: String) -> String {
    #"{"location":"ms","id":"\#(stamp)-\#(slug)","stamp":"\#(stamp)","short":"\#(slug)","slug":"\#(slug)","last_active":1793833200,"active_elsewhere":false}"#
  }

  /// A harness online, its list naming the conversation `tabs` until a rename, then the
  /// name the rename asked for. `answer` is the rename's reply line, without its `req`.
  private func online(
    _ fake: FakeHarness, hello: String = helloRenaming, answer: String? = nil
  ) async -> HarnessConnection {
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(3, resumed: false), hello], stayOpen: true)
    ]
    let slug = Locked("tabs")
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      switch type {
      case "conversations":
        return .init(
          status: 200,
          lines: [
            #"{"type":"conversations","req":"\#(req)","items":[\#(Self.item(slug.current))]}"#
          ])
      case "rename-conversation":
        let name = object["name"] as? String ?? ""
        let line =
          answer
          ?? #"{"type":"conversation-renamed","location":"ms","conversation":"\#(Self.stamp)-tabs","renamed":"\#(Self.stamp)-\#(name)","stamp":"\#(Self.stamp)"}"#
        if answer == nil { slug.withLock { $0 = name } }
        return .init(status: 200, lines: [line.replacingOccurrences(of: "{", with: #"{"req":"\#(req)","#, options: .anchored)])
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

  @Test func offeredOnlyWhenTheHubSaysSo() async {
    let older = FakeHarness()
    let without = await online(older, hello: FakeHarness.hello)
    #expect(!without.canRenameAgents)
    #expect(await without.renameConversation(Self.stamp, at: "ms", to: "x") != .renamed)
    #expect(requests(older, "rename-conversation").isEmpty)
    without.suspend()

    let newer = FakeHarness()
    let with = await online(newer)
    #expect(with.canRenameAgents)
    with.suspend()
  }

  @Test func renamingSendsTheStampAndTheRowKeepsItsKey() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let before = harness.conversations.items ?? []
    #expect(await harness.renameConversation(Self.stamp, at: "ms", to: "Wire types") == .renamed)
    let sent = requests(fake, "rename-conversation")
    #expect(sent.count == 1)
    #expect(sent.first?["conversation"] as? String == Self.stamp)
    #expect(sent.first?["location"] as? String == "ms")
    #expect(sent.first?["name"] as? String == "Wire types")
    // The list is asked for again, so the inactive row shows its new name under the same key.
    #expect(await eventually { harness.conversations.items?.first?.short == "Wire types" })
    let after = harness.conversations.items ?? []
    #expect(before.map(\.id) != after.map(\.id))
    #expect(before.map(\.stamp) == after.map(\.stamp))
    harness.suspend()
  }

  @Test func aRunningAgentsRenameIsPending() async {
    let fake = FakeHarness()
    let harness = await online(
      fake,
      answer:
        #"{"type":"conversation-renamed","location":"ms","conversation":"\#(Self.stamp)-tabs","renamed":"","stamp":"\#(Self.stamp)","pending":true}"#
    )
    #expect(await harness.renameConversation(Self.stamp, at: "ms", to: "wire") == .pending)
    #expect(RenameOutcome.pendingNote == "Renames at its next prompt")
    harness.suspend()
  }

  @Test func aRefusalComesBackAsItsText() async {
    let fake = FakeHarness()
    let harness = await online(
      fake, answer: #"{"type":"error","message":"Another conversation is called wire."}"#)
    #expect(
      await harness.renameConversation(Self.stamp, at: "ms", to: "wire")
        == .refused("Another conversation is called wire."))
    #expect(harness.conversations.items?.first?.short == "tabs")
    harness.suspend()
  }

  @Test func aNameNeedsALetterOrADigit() {
    #expect(RenameTarget.canName("wire"))
    #expect(RenameTarget.canName("Wire types 2"))
    #expect(RenameTarget.canName("7"))
    #expect(RenameTarget.canName("café"))
    #expect(!RenameTarget.canName(""))
    #expect(!RenameTarget.canName("   "))
    #expect(!RenameTarget.canName("--- !?"))
  }

  @Test func anInactiveRowsFieldStartsWithItsSlug() {
    let named = HarnessConversation(
      location: "ms", id: Self.stamp + "-tabs", stamp: Self.stamp, short: "tabs", slug: "tabs")
    let target = RenameTarget.forInactive(named)
    #expect(target.stamp == Self.stamp)
    #expect(target.prefill == "tabs")
    #expect(target.name == "tabs")
    #expect(target.warning == nil)
    let unnamed = HarnessConversation(
      location: "ms", id: Self.stamp, stamp: Self.stamp, short: "10:00")
    #expect(RenameTarget.forInactive(unnamed).prefill == "")
  }

  @Test func anAddressedAgentIsWarned() {
    let list = [
      HarnessConversation(
        location: "ms", id: Self.stamp + "-engineer", stamp: Self.stamp, short: "engineer",
        slug: "engineer")
    ]
    func info(_ summary: HarnessSessionSummary?) -> HarnessSessionInfo {
      HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1, summary: summary)
    }
    let helper = HarnessSessionSummary(
      title: "engineer", conversation: Self.stamp,
      starter: "arch/coordinator", role: .coding, package: "engineer.agent")
    let warned = RenameTarget.forSession(
      info(helper), summary: helper, among: list, code: "isos")
    #expect(warned?.stamp == Self.stamp)
    #expect(warned?.prefill == "engineer")
    #expect(
      warned?.warning
        == "Other agents mail this one as isos/engineer; after the rename that address stops working.")
    #expect(
      RenameTarget.forSession(info(helper), summary: helper, among: list, code: nil)?.warning
        == "Other agents mail this one as engineer; after the rename that address stops working.")

    let plain = HarnessSessionSummary(title: "engineer", conversation: Self.stamp, package: "engineer.agent")
    #expect(RenameTarget.forSession(info(plain), summary: plain, among: list, code: "isos")?.warning == nil)
    // Before MICA names its conversation there is nothing to rename.
    let starting = HarnessSessionSummary(state: "working")
    #expect(RenameTarget.forSession(info(starting), summary: starting, among: list, code: nil) == nil)
  }

  @Test func anUnknownAgentIsNeverCalledByItsStamp() throws {
    func info(_ summary: HarnessSessionSummary?) -> HarnessSessionInfo {
      HarnessSessionInfo(session: "s1", kind: "agent", location: "ms", watchers: 1, summary: summary)
    }
    let helper = HarnessSessionSummary(
      conversation: Self.stamp, starter: "arch/coordinator", role: .coding)
    let target = try #require(
      RenameTarget.forSession(info(helper), summary: helper, among: nil, code: "isos"))
    #expect(target.stamp == Self.stamp, "the request still names it by its stamp")
    #expect(target.name == "")
    #expect(target.title == "Rename Agent")
    #expect(
      target.warning
        == "Other agents mail this one by name; after the rename that address stops working.")
    let named = RenameTarget(
      stamp: Self.stamp, location: "ms", name: "engineer", prefill: "engineer", warning: nil)
    #expect(named.title == "Rename “engineer”")
  }

  @Test func theAlertSaysTheRefusalThenTheWarning() {
    var target = RenameTarget(
      stamp: Self.stamp, location: "ms", name: "engineer", prefill: "engineer",
      warning: "Other agents mail this one as isos/engineer; after the rename that address stops working.")
    #expect(target.message.hasPrefix("Other agents"))
    target.refusal = "Another conversation is called wire."
    #expect(target.message.hasPrefix("Another conversation is called wire.\n\nOther agents"))
  }

  @Test func theDemoSlugsAsMICADoes() {
    #expect(DemoHarness.slug("  Wire types! ") == "wire-types")
    #expect(DemoHarness.slug("a--b") == "a-b")
    #expect(DemoHarness.slug("--") == "")
  }
}
