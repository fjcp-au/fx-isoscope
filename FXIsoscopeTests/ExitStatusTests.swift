import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// How a session ended, shown as the Mac shows it (FXMacroscope v1.30.24, backlog
/// `20261107031539-phone-exit-code`): a clean exit the idle blue (grey before scopekit 12.3.0), a failed one (a non-zero code, or
/// none, killed by a signal) red, with the Mac's words.
@MainActor
struct ExitStatusTests {
  @Test(arguments: [
    (Int32(0) as Int32?, SessionStatusKind.exited, "Exited"),
    (1, .failed, "Exited (1)"),
    (nil, .failed, "Ended"),
  ])
  func aHarnessExitReadsTheCode(code: Int32?, status: SessionStatusKind, words: String) {
    #expect(HarnessExit(code: code).status == status)
    #expect(HarnessExit(code: code).label == words)
  }

  @Test func anAgentKeepsHowItEndedAfterTheEnding() {
    let watch = HarnessAgentWatch(session: "s1", sendInput: { _, _ in })
    watch.attached()
    watch.ended(nil)
    #expect(watch.hasEnded)
    #expect(watch.exit == nil, "session-ending doesn't say")
    watch.ended(HarnessExit(code: 3))
    #expect(watch.exit?.status == .failed)
    #expect(watch.exit?.label == "Exited (3)")
  }

  @Test func aTerminalKeepsHowItEnded() {
    let watch = HarnessTerminalWatch(session: "s3") { _, _ in }
    watch.ended(nil)
    watch.ended(HarnessExit(code: nil))
    #expect(watch.exit?.status == .failed, "killed by a signal")
    #expect(watch.exitCode == nil)
    #expect(watch.endedWords == "The terminal ended.")
  }
}
