import FXLog
import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// The app's log files (isos-9, arch's `docs/2026-12-05-better-logging-design.md`): the
/// `--log-level` launch argument and the folder the Files app shows.
struct AppLogTests {
  @Test func theLaunchArgumentNamesTheLevel() {
    #expect(AppLog.flagValue(["FXIsoscope"]) == nil)
    #expect(AppLog.flagValue(["FXIsoscope", "--log-level", "debug"]) == "debug")
    #expect(AppLog.flagValue(["FXIsoscope", "--log-level=trace"]) == "trace")
    #expect(AppLog.flagValue(["FXIsoscope", "--log-level"]) == "", "a bare flag is unset")
  }

  @Test func infoUnlessTheArgumentSaysOtherwise() {
    #expect(AppLog.level(["FXIsoscope"]).level == .info)
    #expect(AppLog.level(["FXIsoscope"]).unknown == nil)
    #expect(AppLog.level(["FXIsoscope", "--log-level", "debug"]).level == .debug)
    #expect(AppLog.level(["FXIsoscope", "--log-level", "  "]).level == .info, "blank is unset")
    #expect(AppLog.level(["FXIsoscope", "--log-level", "  "]).unknown == nil)
  }

  @Test func anUnknownLevelLogsAtInfoAndIsNamed() {
    let (level, unknown) = AppLog.level(["FXIsoscope", "--log-level", "loud"])
    #expect(level == .info)
    #expect(unknown == "loud")
  }

  @Test func anApprovalClickIsLoggedFromTheClickToTheAnswer() {
    #expect(
      AppLog.approvalAction(source: "banner", verdict: "five-minutes", ask: "A1", agent: "S1")
        == "banner action five-minutes: ask A1 agent S1")
    #expect(
      AppLog.approvalAction(source: "card", verdict: "approve", ask: nil, agent: "S1")
        == "card action approve: ask - agent S1")
    #expect(
      AppLog.approvalOutcome(ask: "A1", verdict: "approve", refusal: nil)
        == "decide sent: ask A1 approve")
    #expect(
      AppLog.approvalOutcome(ask: "A1", verdict: "five-minutes", refusal: "opens no pass")
        == "decide refused: ask A1 five-minutes: opens no pass")
  }

  @Test func theFilesGoInDocumentsLogs() throws {
    let documents = URL(fileURLWithPath: "/tmp/Documents", isDirectory: true)
    let folder = try AppLog.folder(documents: documents)
    #expect(folder.path == "/tmp/Documents/logs/fx-isoscope")
  }

  // MARK: The Agents list's counts (backlog 111451)

  private static func conversation(_ location: String, _ id: String) -> HarnessConversation {
    HarnessConversation(
      location: location, id: id, stamp: String(id.prefix(22)), short: "x", activeElsewhere: false)
  }

  @Test func theAgentListLineCountsEachLocation() {
    let line = AppLog.agentListCounts([
      Self.conversation("a", "2026-11-01-100000+1100-x"),
      Self.conversation("a", "2026-11-02-100000+1100-y"),
      Self.conversation("b", "2026-11-03-100000+1100-z"),
    ])
    #expect(line == "agents list: 3 conversations in 2 locations [a=2 b=1]")
  }

  @Test func theAgentListLineNamesARepeatedId() {
    let line = AppLog.agentListCounts([
      Self.conversation("a", "2026-11-01-100000+1100-x"),
      Self.conversation("b", "2026-11-01-100000+1100-x"),
    ])
    #expect(line.contains("repeated ids: 2026-11-01-100000+1100-xx2@a,b"))
    #expect(AppLog.agentListCounts([]) == "agents list: 0 conversations in 0 locations")
  }
}
