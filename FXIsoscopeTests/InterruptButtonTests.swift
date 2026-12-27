import Testing
import UIKit

@testable import FXIsoscope

/// The interrupt button was a raised hand from 1.106.0 (the user kept hitting the red stop
/// meaning to stop dictating); the mic now pulses while it listens, so it is a plain stop
/// again (arch backlog 20261127222756).
struct InterruptButtonTests {
  @MainActor @Test func theInterruptIconIsAStopNotAHand() {
    #expect(HarnessAgentScreen.interruptSymbol == "stop.circle.fill")
    #expect(UIImage(systemName: HarnessAgentScreen.interruptSymbol) != nil, "a real symbol")
  }
}
