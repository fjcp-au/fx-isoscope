import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// A pushed screen's level (item 070313, one level at a time like the Files app). Its trail
/// of the levels above went with item 091655: the back button names them.
struct HarnessLevelRefTests {
  private static let window = UUID()
  private static let session: HarnessSessionID = "s1"

  /// An agent's screen opens no level on the Mac, so it has no row key to find.
  @Test func anAgentScreenIsNotAFolder() {
    let agent = HarnessLevelRef.agent(
      Self.session, title: "engineer", pairingID: Self.window,
      location: "scopes/fx-isoscope")
    #expect(agent.key == nil)
    #expect(agent.path.isEmpty)
    #expect(agent.title == "engineer")
  }
}
