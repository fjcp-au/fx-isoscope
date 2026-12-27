import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// The cup after a stay-awake agent's name (isos-2, item 013528), as the Mac's: a running agent
/// by its summary, an inactive one by the listing's `stay_awake`.
@MainActor
struct StaysAwakeMarkTests {
  static let info = HarnessSessionInfo(
    session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0)

  static func inactive(stayAwake: Bool) -> HarnessConversation {
    var conversation = HarnessConversation(
      location: "ms", id: "2026-11-29-101010+1100-tabs", stamp: "2026-11-29-101010+1100",
      short: "tabs")
    conversation.stayAwake = stayAwake
    return conversation
  }

  @Test func theMacsSymbolAndWords() {
    #expect(StaysAwakeMark.symbol == "cup.and.saucer.fill")
    #expect(StaysAwakeMark.help == "Stays awake")
  }

  @Test func aRunningAgentSetToStayAwakeShowsTheCup() {
    let awake = HarnessAgentRow(
      info: Self.info, summary: HarnessSessionSummary(state: "idle", stayAwake: true)
    ).sidebarRow
    #expect(awake.staysAwake)
    let plain = HarnessAgentRow(info: Self.info, summary: HarnessSessionSummary(state: "idle")).sidebarRow
    #expect(!plain.staysAwake)
  }

  @Test func anInactiveAgentSetToStayAwakeShowsTheCup() {
    #expect(HarnessInactiveRow(conversation: Self.inactive(stayAwake: true)).sidebarRow.staysAwake)
    #expect(!HarnessInactiveRow(conversation: Self.inactive(stayAwake: false)).sidebarRow.staysAwake)
  }

  @Test func aScreenReaderHearsIt() {
    let label = HarnessSidebarRow.label(
      "engineer, Idle", recipientMark: nil, starred: true, staysAwake: true)
    #expect(label == "engineer, Idle, stays awake, starred")
    // Spoken in the drawn order: the bell before the star (104832).
    #expect(
      HarnessSidebarRow.label("engineer, Idle", recipientMark: nil, dismissed: true, starred: true)
        == "engineer, Idle, notification dismissed, starred")
    #expect(HarnessSidebarRow.label("engineer, Idle", recipientMark: nil) == "engineer, Idle")
  }

  /// The star comes last among the marks after the name, as the Mac's (104832).
  @Test func theStarIsTheLastMark() {
    #expect(HarnessSidebarRow.nameMarks(starred: true, staysAwake: true) == [.staysAwake, .star])
    #expect(
      HarnessSidebarRow.nameMarks(starred: true, staysAwake: true, emergency: true, dismissed: true)
        == [.staysAwake, .emergency, .dismissed, .star])
    #expect(HarnessSidebarRow.nameMarks(starred: false, staysAwake: true) == [.staysAwake])
    #expect(HarnessSidebarRow.nameMarks(starred: true) == [.star])
  }
}
