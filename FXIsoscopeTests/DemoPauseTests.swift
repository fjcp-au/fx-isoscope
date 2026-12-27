import Foundation
import Testing

@testable import FXIsoscope

/// The demo harness's pause (`DemoHarness.pauseBlank`: a blank Enter every 0.2 s until MICA
/// is away), with its timers run by hand (arch backlog 20261201104325, test D).
struct DemoPauseTests {
  /// The timers `later` has set, in order, for the test to run.
  final class Ticks: @unchecked Sendable {
    var waiting: [@Sendable () -> Void] = []

    /// Runs the first timer waiting, if any; whether there was one.
    @discardableResult func runNext() -> Bool {
      guard !waiting.isEmpty else { return false }
      waiting.removeFirst()()
      return true
    }

    /// Runs the timers until none is left (at most `limit`, so a loop can't hang the test).
    func runAll(limit: Int = 20) {
      for _ in 0..<limit where runNext() {}
    }
  }

  /// A harness with one idle agent at its prompt, and its timers.
  private func harness() -> (DemoHarness, DemoSession, Ticks) {
    let ticks = Ticks()
    let harness = DemoHarness(
      mac: DemoHarness.Mac(id: "demo-test", name: "Test Mac"), host: "test.local", port: 8899,
      root: "/Users/me/Development/test", token: "demo-test",
      schedule: { _, work in ticks.waiting.append(work) })
    let agent = harness.add(
      .agent(at: ".", title: "Release notes", stamp: "20261202-070000", history: []))
    return (harness, agent, ticks)
  }

  /// A `pause` request for `agent`: its reply's type.
  private func pause(_ harness: DemoHarness, _ agent: DemoSession) -> String? {
    let (_, lines) = harness.answer(#"{"type":"pause","session":"\#(agent.id)"}"#, client: nil)
    let reply = lines.first.flatMap {
      try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
    return reply?["type"] as? String
  }

  @Test func aPauseAtAnIdlePromptEndsAway() {
    let (harness, agent, ticks) = harness()
    #expect(pause(harness, agent) == "pausing")
    ticks.runAll()
    #expect(agent.state == "paused")
    #expect(!agent.pausing)
  }

  /// MICA leaves its prompt before the first blank Enter (an approval or a question
  /// arrives), then comes back: the pause must not stay set for good, or `pause` refuses
  /// every later request.
  @Test func mICALeavingItsPromptEndsThePause() {
    let (harness, agent, ticks) = harness()
    #expect(pause(harness, agent) == "pausing")
    agent.gate = .reply("Which branch?")
    ticks.runNext()
    agent.gate = .prompt
    ticks.runAll()
    #expect(agent.state == "paused" || !agent.pausing, "the pause ended")
    #expect(pause(harness, agent) == "pausing", "a later pause is taken")
  }
}
