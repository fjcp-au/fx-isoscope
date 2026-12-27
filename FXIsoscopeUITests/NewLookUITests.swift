import XCTest

/// The new-look transcript across its pieces (item 142118; design: analysis 120439): 44 pt
/// approval buttons (142117), and Back from a call's pushed screen (142116) returning to the
/// transcript. The demo's Phone notifications agent has a `run-shell` approval waiting.
/// The waiting call is found by its accessibility value (142117), not an identifier: the
/// transcript column's identifier names everything under it.
@MainActor
final class NewLookUITests: DemoUITestCase {
  private var waitingLine: XCUIElement {
    app.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Waiting for your approval"))
      .firstMatch
  }

  /// The call the approval is about says it waits; an answer ends that.
  func testTheApprovedCallStopsWaiting() {
    launch()
    openAgent("Phone notifications")
    waitFor(waitingLine)
    app.buttons["Approve"].tap()
    waitForGone(waitingLine)
  }

  /// The card's buttons are thumb-sized.
  func testTheApprovalButtonsAreThumbSized() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    for name in ["Deny", "Approve"] {
      XCTAssertGreaterThanOrEqual(app.buttons[name].frame.height, 44, "\(name) is a thumb's height")
    }
  }

  /// An answer takes the card away.
  func testApprovingTakesTheCardAway() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    waitForGone(app.buttons["Approve"])
  }

  /// A tap on a call pushes its own screen; Back returns to the transcript with the call
  /// still there. (A file tool's line opens its file instead, so this taps the web search.)
  func testBackFromACallsScreenReturnsToTheTranscript() {
    launch()
    openAgent("Release notes")
    let call = element(app.buttons, containing: "semver release notes")
    waitFor(call)
    call.tap()
    waitFor(app.navigationBars["web-search"])
    app.navigationBars["web-search"].buttons.firstMatch.tap()
    waitForGone(app.navigationBars["web-search"])
    waitFor(element(app.buttons, containing: "semver release notes"))
  }
}
