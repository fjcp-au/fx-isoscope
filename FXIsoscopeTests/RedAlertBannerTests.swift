import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The window keeps the hub's Red Alert for the banner above every pane (item 093440).
@MainActor
struct RedAlertBannerTests {
  private static let alert = RedAlert(
    topic: "stop all", started: "2026-12-22T20:05:00+11:00", held: ["isos/a", "macs/b"])

  private func harness() -> HarnessConnection {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  @Test func theBannerFollowsTheBroadcast() {
    let harness = harness()
    #expect(harness.redAlertBanner == nil, "none until a broadcast")
    harness.handle(.message(.redAlert(Self.alert)))
    #expect(harness.redAlertBanner?.alert == Self.alert)
    harness.handle(.message(.redAlert(nil)))
    #expect(harness.redAlertBanner == nil, "the alert ended")
  }

  @Test func aNewBroadcastKeepsAButtonsWait() {
    var waiting = RedAlertBanner(alert: Self.alert)
    let pressed = waiting.press(.off)
    #expect(pressed)
    var changed = Self.alert
    changed.held = ["isos/a"]
    let next = HarnessConnection.banner(after: changed, was: waiting)
    #expect(next?.alert.held == ["isos/a"])
    #expect(next?.showsSpinner(for: .off) == true)
    #expect(HarnessConnection.banner(after: nil, was: waiting) == nil)
  }
}
