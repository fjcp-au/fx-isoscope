import MicroProtocol
import Testing

@testable import FXIsoscope

/// The approval card follows the Mac, with thumb-sized buttons (142117).
struct ApprovalButtonHeightTests {
  @Test func approvalButtonsAre44PointsTall() {
    #expect(HarnessAgentScreen.approvalButtonHeight == 44)
  }

  /// A field per command: the non-blank lines of the text (the Mac's `ToolCallsLook.commands`).
  @Test func anApprovalSplitsIntoOneCommandPerLine() {
    #expect(HarnessAgentScreen.approvalCommands("git status") == ["git status"])
    #expect(HarnessAgentScreen.approvalCommands("a\nb") == ["a", "b"])
    #expect(HarnessAgentScreen.approvalCommands("a\n\n  \n b \n") == ["a", " b "])
    #expect(HarnessAgentScreen.approvalCommands("  ") == ["  "])
  }

  /// The waiting call, as the Mac's `StaticSharedRows.waiting` decides it.
  @Test func onlyTheLatestRunningCallWaitsWhileAnApprovalIsOpen() {
    func call(_ id: Int, running: Bool) -> CallDetail {
      CallDetail(entryID: id, name: "RUN SHELL", args: "x", running: running, ok: running ? nil : true)
    }
    typealias Mark = TranscriptLook.ResultMark
    #expect(Mark.isWaiting(call(2, running: true), approving: true, latestEntry: 2))
    #expect(!Mark.isWaiting(call(2, running: false), approving: true, latestEntry: 2), "ended")
    #expect(!Mark.isWaiting(call(2, running: true), approving: false, latestEntry: 2), "no approval")
    #expect(!Mark.isWaiting(call(1, running: true), approving: true, latestEntry: 2), "an earlier running call")
    #expect(!Mark.isWaiting(nil, approving: true, latestEntry: 2), "not a call")
    #expect(Mark.of(failed: false, call: call(2, running: true), waiting: true) == .waiting)
    #expect(Mark.of(failed: false, call: call(2, running: true)) == .running)
  }
}
