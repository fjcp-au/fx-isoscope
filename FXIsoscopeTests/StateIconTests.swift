import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

/// The working line's cog is the size of the rows' cog (item 131522), at every Dynamic Type
/// size, since each view declares its own `@ScaledMetric` from one shared `CogMetric`.
@MainActor
struct StateIconTests {
  private static let sizes: [UIContentSizeCategory] = [
    .extraSmall, .large, .extraExtraLarge, .accessibilityExtraExtraExtraLarge,
  ]

  @Test func theWorkingLinesCogIsTheRowsSize() {
    #expect(HarnessAgentScreen.workingCog == StateIcon.columnCog)
    for size in Self.sizes {
      #expect(
        HarnessAgentScreen.workingCog.side(at: size) == StateIcon.columnCog.side(at: size),
        "at \(size.rawValue)")
    }
  }

  @Test func theRowsCogIsTwentyPointsAtTheDefaultSizeAndFollowsDynamicType() {
    let cog = StateIcon.columnCog
    #expect(abs(cog.side(at: .large) - 20) < 0.5, "the + circle's diameter at body")
    #expect(cog.side(at: .extraSmall) < cog.side(at: .large))
    #expect(cog.side(at: .accessibilityExtraExtraExtraLarge) > cog.side(at: .extraExtraLarge))
  }
}
