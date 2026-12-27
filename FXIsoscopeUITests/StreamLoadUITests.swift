import XCTest

/// Item 231937 (the iPhone gets hot): the CPU the app spends on a streamed reply must not
/// grow with the number of rows already in the transcript. `FX_DEMO=stream-load` seeds
/// `FX_DEMO_ROWS` rows, streams 200 chunks of 40 characters, 80 ms apart, and then adds an
/// entry "Stream done: cpu N ms". Only the ratio counts: the simulator's absolute numbers
/// are not the phone's. The CPU is the app's own process time (`CLOCK_PROCESS_CPUTIME_ID`),
/// read at the first chunk and after the last, not an `XCTCPUMetric`, so the figures come
/// back in the test and the catch-up of the seeded rows is left out.
@MainActor
final class StreamLoadUITests: DemoUITestCase {
  /// The app's CPU milliseconds for one streamed reply over `rows` earlier rows.
  private func cpuMilliseconds(rows: Int) -> Int {
    app.launchEnvironment["FX_DEMO_ROWS"] = String(rows)
    launch("stream-load", fresh: true)
    open("Release notes")
    let done = element(app.staticTexts, containing: "Stream done: cpu ")
    XCTAssertTrue(
      eventually(45) { done.exists }, "the stream finished over \(rows) rows")
    let digits = done.label.filter(\.isNumber)
    return Int(digits) ?? 0
  }

  /// A lazy column makes the row count irrelevant, so the ratio stays near 1; 1.5 leaves
  /// room for the simulator's noise.
  func testStreamingCostDoesNotGrowWithRows() {
    let few = cpuMilliseconds(rows: 20)
    let many = cpuMilliseconds(rows: 400)
    app.launchEnvironment["FX_DEMO_ROWS"] = nil
    XCTAssertGreaterThan(few, 0)
    XCTAssertLessThan(
      Double(many), Double(few) * 1.5,
      "CPU for 400 rows (\(many) ms) is over 1.5 times that for 20 rows (\(few) ms)")
  }
}
