import SwiftUI
import Testing

@testable import FXIsoscope

/// The ask's own scroll view (arch backlog 20261103223916): as tall as a short ask, and
/// capped for a long one, so the answer field and buttons below it always fit.
struct AskScrollTests {
  @Test func aShortAskTakesItsOwnHeight() {
    #expect(AskScroll<EmptyView>.height(content: 60, max: 250) == 60)
  }

  @Test func aLongAskStopsAtTheCap() {
    #expect(AskScroll<EmptyView>.height(content: 1_800, max: 250) == 250)
  }
}
