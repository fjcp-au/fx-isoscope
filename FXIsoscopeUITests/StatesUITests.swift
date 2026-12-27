import XCTest

/// The app's other states: no window yet, adding one by pasting its link (a bad link, a
/// refused token), a window that stops answering, and forgetting one.
@MainActor
final class StatesUITests: DemoUITestCase {
  /// The pairing sheet's link field: a text field or a text view, depending on the iOS.
  private var linkField: XCUIElement { app.descendants(matching: .any)["pairing-link"] }

  private func pasteLink(_ text: String) {
    waitFor(linkField)
    linkField.tap()
    linkField.typeText(text)
    app.buttons["Add"].tap()
  }

  private func startAdding() {
    launch("unpaired")
    let add = app.buttons["Add a Shared Window"].firstMatch
    // Tappable, not just there: a tap during the first launch's settling was lost.
    XCTAssertTrue(eventually { onScreen(add) }, "never tappable: \(add)")
    add.tap()
  }

  // MARK: Adding a window

  func testFirstRunOffersToAddAWindow() {
    launch("unpaired")
    waitFor(app.staticTexts["No Shared Window"])
    XCTAssertTrue(app.buttons["Add a Shared Window"].firstMatch.exists)
  }

  func testABadLinkIsRefused() {
    startAdding()
    pasteLink("not a link")
    waitForText("isn't an FXMacroscope pairing link")
    app.buttons["Cancel"].tap()
    waitFor(app.staticTexts["No Shared Window"])
  }

  func testARefusedTokenSaysSo() {
    startAdding()
    pasteLink("http://home-mac.local:8801/?t=expired")
    waitForText("refused that link's token")
  }

  func testAPastedLinkAddsTheWindow() {
    startAdding()
    pasteLink("http://fx-mac-studio.local:8801/?t=new")
    waitFor(app.navigationBars["fx-mac-studio"])
    // An empty macrospace: its root has no row (12 Nov).
    waitForText("No microspaces are in this window.")
  }

  // MARK: Windows that aren't answering

  func testAWindowThatIsntAnsweringSaysSo() {
    launch("offline")
    showSwitcher()
    waitForText("isn't listening")
    pickWindow("fx-research")
    waitFor(row("Reading list"))
  }

  // MARK: Forgetting

  func testForgettingAWindow() {
    launch()
    waitFor(app.buttons["Settings"])
    app.buttons["Settings"].tap()
    let home = app.staticTexts["fx-home"]
    waitFor(home)
    home.swipeLeft()
    waitFor(app.buttons["Forget"])
    app.buttons["Forget"].tap()
    waitForGone(home)
    app.buttons["Done"].tap()
    showSwitcher()
    waitFor(app.navigationBars["3 Shared Windows"])
  }
}
