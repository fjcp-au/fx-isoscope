import XCTest

/// The Providers row and screen (isos-1 of fx-agents-arch
/// `docs/2026-11-29-providers-item-design.md`): the row under Audit Trail's, `Providers` alone
/// until a session reports figures, then the active account's limiting window; the usage gauge
/// on its screen, no longer at the top of the list. The demo sends no `claude-accounts` line
/// (an older harness's case), so the row names no account and the screen has no Claude Code
/// section.
@MainActor
final class ProvidersUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// Until a session reports figures the row reads `Inference` alone (greyed), and its
  /// screen, titled `Providers`, holds the gauge's placeholder; the list no longer shows the gauge.
  func testTheRowReadsProvidersAloneAndTheScreenHoldsThePlaceholder() {
    launch()
    let row = byID("providers-row")
    revealService(row)
    XCTAssertTrue(row.label.hasPrefix("Inference"), row.label)
    XCTAssertFalse(row.label.hasPrefix("Inference Providers"), row.label)
    XCTAssertFalse(row.label.contains("·"), row.label)
    XCTAssertFalse(byID("usage-gauge-placeholder").exists, "the gauge is off the list")
    row.tap()
    waitFor(app.navigationBars["Providers"])
    let placeholder = app.staticTexts["usage-gauge-placeholder"]
    waitFor(placeholder)
    XCTAssertEqual(placeholder.value as? String, "No usage figures yet")
    XCTAssertFalse(app.otherElements["usage-gauge"].exists)
  }

  /// The demo's agent sessions report usage limits as they attach: back on the list the row
  /// names the limiting window, and its screen's gauge shows every window.
  func testTheRowAndTheScreenShowTheFiguresOnceASessionReportsThem() {
    launch()
    openAgent("Phone notifications")
    backToWindow()  // past the agent's screen (item 070313)
    waitFor(app.navigationBars["fx-agents"])
    let row = byID("providers-row")
    revealService(row)
    let named = NSPredicate(format: "label CONTAINS %@", "Inference · 5-hour 24%")
    expectation(for: named, evaluatedWith: row)
    waitForExpectations(timeout: 10)
    row.tap()
    waitFor(app.navigationBars["Providers"])
    let gauge = app.otherElements["usage-gauge"]
    waitFor(gauge)
    XCTAssertFalse(app.staticTexts["usage-gauge-placeholder"].exists, "the figures replace the placeholder")
    let value = gauge.value as? String ?? ""
    XCTAssertTrue(value.contains("5-hour 24%"), value)
    XCTAssertTrue(value.contains("Weekly 83%"), value)
  }
}
