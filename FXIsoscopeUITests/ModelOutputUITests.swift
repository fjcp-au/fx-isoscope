import XCTest

/// The Model Output sheet (item 094510; fx-agents-arch's `2026-12-10-074312` design): a tap on
/// the working line, or Options > Show Model Output, opens what the model has sent back this
/// turn. The demo's Publish hardening agent is mid-turn and has thought one line.
@MainActor
final class ModelOutputUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func checkSheet() {
    waitFor(app.navigationBars["Model Output"])
    let heading = byID("model-output.heading")
    waitFor(heading)
    XCTAssertEqual(heading.label, "Model — thinking")
    waitFor(element(app.staticTexts, containing: "Checking the listener's token first."))
    app.buttons["Done"].tap()
    waitForGone(app.navigationBars["Model Output"])
  }

  /// A tap on the working line opens the sheet with its heading and the thinking.
  func testATapOnTheWorkingLineOpensTheModelOutput() {
    launch()
    openAgent("Publish hardening")
    // Found by its words: the transcript's identifier names everything under it.
    let line = element(app.descendants(matching: .any), containing: "Working…")
    waitFor(line)
    line.tap()
    checkSheet()
  }

  /// Options > Show Model Output opens the same sheet.
  func testOptionsShowModelOutputOpensTheSheet() {
    launch()
    openAgent("Publish hardening")
    app.buttons["Options"].tap()
    let button = app.buttons["Show Model Output"]
    waitFor(button)
    button.tap()
    checkSheet()
  }

  /// An agent that has sent nothing this turn: the sheet says so.
  func testTheSheetSaysSoWhenThereIsNoOutput() {
    launch()
    openAgent("Rust port")
    app.buttons["Options"].tap()
    let button = app.buttons["Show Model Output"]
    waitFor(button)
    button.tap()
    waitFor(app.staticTexts["No model output yet"])
  }
}
