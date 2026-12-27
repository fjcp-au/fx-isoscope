import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// Agents starting agents on the phone (arch's `docs/agent-starting-design.md`, step 6;
/// fx-microprotocol 5.3.0): the "started by" words of a session's row and header. (The
/// agent records that Reports showed are the audit trail's `agent` entries now.)
@MainActor
struct AgentStartingTests {
  // MARK: Started by

  @Test func anAgentStartedByAnAgentSaysSoWithItsRole() {
    let summary = HarnessSessionSummary(starter: "ARCH/arch", role: .review)
    #expect(HarnessRowText.startedBy(summary) == "started by ARCH/arch, review")
    #expect(
      HarnessRowText.startedBy(HarnessSessionSummary(starter: "ARCH/arch", role: .coding))
        == "started by ARCH/arch, coding")
  }

  @Test func theRoleOtherAndAnAbsentRoleAreLeftOut() {
    #expect(
      HarnessRowText.startedBy(HarnessSessionSummary(starter: "ARCH/arch", role: .other))
        == "started by ARCH/arch")
    #expect(
      HarnessRowText.startedBy(HarnessSessionSummary(starter: "ARCH/arch")) == "started by ARCH/arch")
    // A role a newer build sends reads as `other`.
    #expect(HarnessAgentRole(wire: "gardening") == .other)
  }

  @Test func userOrNoStarterShowsNothing() {
    #expect(HarnessRowText.startedBy(HarnessSessionSummary(starter: HarnessSessionSummary.starterHuman, role: .coding)) == nil)
    #expect(HarnessRowText.startedBy(HarnessSessionSummary(starter: "")) == nil)
    // An older harness sends neither, and a row has no summary yet.
    #expect(HarnessRowText.startedBy(HarnessSessionSummary(state: "idle")) == nil)
    #expect(HarnessRowText.startedBy(nil) == nil)
  }

  @Test func theRowIsSaidWithItsStarterOnlyWhenThereIsOne() {
    let info = HarnessSessionInfo(session: "s1", kind: "agent", location: ".", watchers: 1)
    var plain = HarnessSessionSummary(provider: "anthropic")
    plain.package = "tabs.agent"  // the name is the package folder's (153922)
    var started = HarnessSessionSummary(provider: "anthropic", starter: "ARCH/arch", role: .review)
    started.package = "tabs.agent"
    let before = HarnessRowText.agentLabel(info, plain, words: "idle")
    #expect(!before.contains("started by"))
    #expect(
      HarnessRowText.agentLabel(info, started, words: "idle")
        == before.replacingOccurrences(of: "tabs", with: "tabs, started by ARCH/arch, review"))
  }
}
