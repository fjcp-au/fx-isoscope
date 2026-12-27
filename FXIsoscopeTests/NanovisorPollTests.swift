import Testing

@testable import FXIsoscope

@MainActor struct NanovisorPollTests {
  /// 231937: the header polls every 5 s only while a command is acting, else every 30 s.
  @Test func pollsQuicklyOnlyWhileBusy() {
    #expect(NanovisorHeader.pollInterval(busy: true) == .seconds(5))
    #expect(NanovisorHeader.pollInterval(busy: false) == .seconds(30))
  }
}
