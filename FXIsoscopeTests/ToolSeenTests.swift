import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// When a session's tool call was first seen, for its row's tick (item 140832), and the
/// transcript's words while it ticks.
struct ToolSeenTests {
  @Test func anOpenCallKeepsTheTimeItWasFirstSeen() {
    var seen = ToolSeen()
    seen.saw("s1", open: true, at: 100)
    seen.saw("s1", open: true, at: 105)
    #expect(seen.toolSince("s1") == 100, "a later summary keeps the first time")
    #expect(seen.toolSince("s2") == nil)
  }

  @Test func aClosedCallOrAnEndedSessionClearsIt() {
    var seen = ToolSeen()
    seen.saw("s1", open: true, at: 100)
    seen.saw("s1", open: false, at: 101)
    #expect(seen.toolSince("s1") == nil, "closed")
    seen.saw("s1", open: true, at: 102)
    #expect(seen.toolSince("s1") == 102, "a new call starts again")
    seen.forget("s1")
    #expect(seen.toolSince("s1") == nil, "ended")
  }

  /// The connection feeds the store (isos/reviewer-2, 20261130002133): a `list` reply and a
  /// `session-updated` set and clear it, a session that ended or left the list goes, and a
  /// new client clears it.
  @MainActor
  @Test func theConnectionFeedsTheStoreFromEverySummary() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let both =
      #"[{"session":"s1","kind":"agent","location":"ms","watchers":1,"summary":{"state":"working","tool":true}},{"session":"s2","kind":"agent","location":"ms","watchers":1,"summary":{"state":"working"}}]"#
    let onlyS2 =
      #"[{"session":"s2","kind":"agent","location":"ms","watchers":1,"summary":{"state":"working","tool":true}}]"#
    final class Listing: @unchecked Sendable { var json = "" }
    let listing = Listing()
    listing.json = both
    fake.reply = { body in
      let req = FakeHarness.request(body).req
      return .init(
        status: 200,
        lines: [#"{"type":"sessions","req":"\#(req)","sessions":\#(listing.json)}"#])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.toolSeen.toolSince("s1") != nil }, "a listed open call")
    #expect(harness.toolSeen.toolSince("s2") == nil, "no call open")

    let first = harness.toolSeen.toolSince("s1")
    harness.handle(.message(.sessionUpdated(session: "s1", summary: HarnessSessionSummary(state: "working", tool: true))))
    #expect(harness.toolSeen.toolSince("s1") == first, "still open: the first time kept")
    harness.handle(.message(.sessionUpdated(session: "s1", summary: HarnessSessionSummary(state: "working"))))
    #expect(harness.toolSeen.toolSince("s1") == nil, "closed")
    harness.handle(.message(.sessionUpdated(session: "s1", summary: HarnessSessionSummary(state: "working", tool: true))))
    #expect(harness.toolSeen.toolSince("s1") != nil, "open again")

    listing.json = onlyS2
    await harness.refreshList()
    #expect(harness.toolSeen.toolSince("s1") == nil, "not in the list: dropped")
    #expect(harness.toolSeen.toolSince("s2") != nil, "the list's summary opens it")

    harness.handle(.stream(.opened(client: 4, resumed: false)))
    #expect(harness.toolSeen.since.isEmpty, "a new client clears it")

    await harness.refreshList()
    #expect(harness.toolSeen.toolSince("s2") != nil, "listed again")
    harness.handle(.message(.sessionEnding(session: "s2", reason: .stopped)))
    #expect(harness.toolSeen.toolSince("s2") == nil, "ended: forgotten")
  }

  @Test func theTranscriptSaysRunningAToolWhileItTicks() {
    #expect(HarnessAgentScreen.workingWords(look: .tool, activity: .working) == "Running a tool…")
    #expect(HarnessAgentScreen.workingWords(look: .working, activity: .working) == "Working…")
    #expect(HarnessAgentScreen.workingWords(look: .working, activity: nil) == "Connecting…",
      "not the agent state's Starting (item 153646)")
  }

  // Item 114834 (004716): Tool running names the call.
  @Test func theWorkingLineNamesTheOpenCall() {
    let call = OpenCall(tool: "release-gate", call: "c17", more: 2)
    #expect(
      HarnessAgentScreen.workingWords(look: .tool, activity: .working, openCall: call)
        == "Running release-gate and 2 more…")
    #expect(
      HarnessAgentScreen.workingWords(
        look: .tool, activity: .working, openCall: OpenCall(tool: "xcode-test", call: "c1"))
        == "Running xcode-test…")
    #expect(
      HarnessAgentScreen.workingWords(look: .working, activity: .working, openCall: call)
        == "Working…", "under the threshold the call isn't named")
  }

  @MainActor @Test func anAgentRowSaysToolRunningWithTheCallsName() {
    let info = HarnessSessionInfo(session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)
    let named = HarnessSessionSummary(
      state: "working", tool: true, openCall: OpenCall(tool: "release-gate", call: "c17"))
    let row = HarnessAgentRow(info: info, summary: named).sidebarRow
    #expect(row.note == "Tool running: release-gate", "note: \(row.note ?? "nil")")
    let more = HarnessSessionSummary(
      state: "working", tool: true, openCall: OpenCall(tool: "release-gate", call: "c17", more: 2))
    #expect(
      HarnessAgentRow(info: info, summary: more).sidebarRow.note
        == "Tool running: release-gate and 2 more")
    let unnamed = HarnessSessionSummary(state: "working", tool: true)
    #expect(HarnessAgentRow(info: info, summary: unnamed).sidebarRow.note == nil, "an older harness")
  }
}
