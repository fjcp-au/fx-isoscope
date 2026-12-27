import XCTest

/// Text a call showed the human (item 084235): a card in the transcript, under its call's line,
/// open to start with; its header closes and opens it. The demo's fx-research "Reading list"
/// agent has one (`output-show` of `cat reading-list.md`).
@MainActor
final class ShownCardUITests: DemoUITestCase {
  /// The card is open at first, with its label and its text drawn as markdown; a tap on its
  /// header closes it, and another opens it again.
  func testAShownCardOpensAndClosesFromItsHeader() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    openAgent("Reading list")
    let header = element(app.buttons, containing: "Output of cat reading-list.md")
    waitFor(header)
    let text = element(app.staticTexts, containing: "Building effective agents")
    waitFor(text)
    XCTAssertFalse(
      element(app.staticTexts, containing: "**Agents:**").exists, "drawn as markdown, not as written")
    header.tap()
    waitForGone(text)
    XCTAssertTrue(header.exists, "the header stays when closed")
    header.tap()
    waitFor(text)
  }
}
