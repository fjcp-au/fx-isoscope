import XCTest

@testable import FXIsoscope

final class ThermalLogTests: XCTestCase {
  func testLineNamesTheStateAndLowPower() {
    XCTAssertEqual(
      ThermalLog.line(state: .serious, lowPower: false), "thermal: serious, low power: off")
    XCTAssertEqual(
      ThermalLog.line(state: .nominal, lowPower: true), "thermal: nominal, low power: on")
  }

  func testEveryStateHasAName() {
    let states: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
    XCTAssertEqual(states.map(ThermalLog.name), ["nominal", "fair", "serious", "critical"])
  }
}
