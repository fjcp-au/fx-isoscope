import XCTest

/// Test E of fx-agents-arch's `docs/2026-12-02-swift-bugs-investigation.md` (backlog
/// 20261201104325, step isos-4): does the app stop going idle after many trips into a
/// working agent's screen and back? A long run once waited 60 s for the app to idle after
/// Back out of "Publish hardening", whose cog spins while it works.
///
/// Thirty rounds of open, then Back, each allowed 10 s. A slow round fails with its
/// number and time, and the base class attaches the app's tree. Passing alone proves
/// little: it aims at what a long run does. It runs outside the sandbox, as every UI test
/// does, and only on the user's approval.
final class OpenBackRoundsUITests: DemoUITestCase {
  private static let rounds = 30
  /// 10 s a round on a Mac; 15 s on GitHub's slow runner, where a round took 11.2 s (open
  /// 6.6 s, back 4.7 s). `ci.yml` sets `FX_ON_GITHUB` there (as `TEST_RUNNER_FX_ON_GITHUB`).
  private static let allowance: TimeInterval =
    ProcessInfo.processInfo.environment["FX_ON_GITHUB"] == nil ? 10 : 15
  /// One line per round, attached in teardown: a failed assert stops the test
  /// (`continueAfterFailure` is off), and a `defer` isn't sure to run then.
  private var times: [String] = []

  func testOpenAndBackThirtyTimesEachRoundUnderTenSeconds() {
    // Thirty rounds outlast `xcode-test`'s two-minute default allowance.
    executionTimeAllowance = 900
    launch()
    let title = "Publish hardening"
    let back = app.navigationBars.buttons.element(boundBy: 0)
    addTeardownBlock { @MainActor in
      let log = XCTAttachment(string: self.times.joined(separator: "\n"))
      log.name = "round times"
      log.lifetime = .keepAlways
      self.add(log)
    }
    for round in 1...Self.rounds {
      let start = Date.now
      openAgent(title)
      let opened = Date.now
      back.tap()
      // Back from the transcript leaves the agent's screen (item 070313), not the list.
      let listed = eventually(Self.allowance, { onScreen(conversationRow) })
      let end = Date.now
      let open = opened.timeIntervalSince(start)
      let backTime = end.timeIntervalSince(opened)
      times.append(String(format: "round %d: open %.2f s, back %.2f s", round, open, backTime))
      XCTAssertTrue(listed, "round \(round): the agent's screen never came back after Back")
      XCTAssertLessThan(
        end.timeIntervalSince(start), Self.allowance,
        "round \(round) took \(String(format: "%.1f", end.timeIntervalSince(start))) s "
          + "(open \(String(format: "%.1f", open)) s, back \(String(format: "%.1f", backTime)) s)")
    }
    // One more open: the tap waits for the app to idle after the last Back.
    let start = Date.now
    openAgent(title)
    let last = Date.now.timeIntervalSince(start)
    times.append(String(format: "after round %d: open %.2f s", Self.rounds, last))
    XCTAssertLessThan(last, Self.allowance, "the open after the last Back took \(String(format: "%.1f", last)) s")
  }
}
