import XCTest

/// New Microspace…: the window's options menu (from the root) and a folder's `…` menu (from
/// that folder) open the folder browser; an eligible folder is chosen, an ineligible one shows
/// why and still opens; the address starts as the harness's default, a refusal shows as it
/// is, and Create brings the new microspace's row.
@MainActor
final class NewMicrospaceUITests: DemoUITestCase {
  private func folderRow(_ location: String) -> XCUIElement {
    app.buttons["folder-row:" + location]
  }

  private func openFromWindowOptions() {
    let options = app.buttons["Window Options"]
    waitFor(options)
    options.tap()
    let item = app.buttons["New Microspace…"]
    waitFor(item)
    item.tap()
    waitFor(folderRow("notes"))
  }

  /// Replaces what the field holds with `text`.
  private func retype(_ field: XCUIElement, _ text: String) {
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()  // the end
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2) + text)
  }

  func testChoosingAFolderMakesItAMicrospace() {
    launch()
    openFromWindowOptions()
    XCTAssertTrue(app.buttons["choose:notes"].exists, "a plain folder: eligible")
    let scopes = folderRow("scopes")
    XCTAssertTrue(scopes.label.contains("holds a microspace"), scopes.label)
    XCTAssertFalse(app.buttons["choose:scopes"].exists, "ineligible: no Choose")

    scopes.tap()
    waitFor(folderRow("scopes/sketches"))
    XCTAssertTrue(folderRow("scopes/fx-isoscope").label.contains("a microspace already"))
    app.buttons["choose:scopes/sketches"].tap()

    let field = app.textFields["microspace-address"]
    waitFor(field)
    XCTAssertEqual(field.value as? String, "sketches", "the harness's default")
    retype(field, "arch")
    app.buttons["Create"].tap()
    waitFor(app.descendants(matching: .any)["microspace-refusal"])

    retype(field, "sketches")
    app.buttons["Create"].tap()
    waitForGone(field)
    pickView("All files")  // an empty microspace is listed there
    reveal(app.descendants(matching: .any)["microspace:scopes/sketches"])
  }

  func testAnIneligibleFolderOpensInTheBrowserAndBackReturns() {
    launch()
    // The folder row's own … menu went (item 145158; its New Microspace… is on a microspace
    // heading's menus, which start in the microspace's folder): the window's menu opens the
    // browser, and the folder is opened in it.
    openFromWindowOptions()
    let tools = folderRow("tools")
    waitFor(tools)
    tools.tap()
    waitFor(folderRow("tools/fx-microharness"))
    XCTAssertFalse(app.buttons["choose:tools/fx-microharness"].exists, "a microspace already")
    // Back returns to the browser's first folder. Its button is on the folder's own bar: the
    // first of every bar's buttons is the root's Settings, behind the sheet.
    let back = app.navigationBars["tools"].buttons.firstMatch
    waitFor(back)
    back.tap()
    waitFor(tools)
    XCTAssertTrue(
      eventually { !self.folderRow("tools/fx-microharness").exists },
      "back at the first folder, tools's listing gone")
  }
}
