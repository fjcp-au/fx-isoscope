import XCTest

/// The tool-call detail screen, pushed (items 142116, 131708; fx-agents-arch `docs/2026-12-02-tool-details-pane-design.md`):
/// Options > Show Details on the agent's screen opens the latest call in full, its arguments as
/// `key: value` lines and then its output. The demo's Release notes agent ends with a finished
/// `edit-file` call and its result; Rust port has made no call. utools-isos-2: a tap on a
/// call's line (or its long-press Show Call Details) pushes the screen on that call, and
/// Follow goes back to the latest.
@MainActor
final class ToolCallUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// A finished call: the heading says it is done, then its arguments and its output.
  func testTheScreenShowsTheLatestCallsArgumentsAndOutput() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let button = app.buttons["Show Details"]
    waitFor(button)
    button.tap()
    waitFor(byID("tool-call.heading"))
    let heading = byID("tool-call.heading")
    waitFor(heading)
    XCTAssertTrue(heading.label.contains("Done"), heading.label)
    XCTAssertTrue(app.navigationBars["edit-file"].exists, "the tool's name is the title")
    waitFor(element(app.staticTexts, containing: "path: docs/release-notes.md"))
    waitFor(element(app.staticTexts, containing: "old_string: - Pause from the phone"))
    waitFor(element(app.staticTexts, containing: "new_string: - Pause a session from the phone"))
    let output = byID("tool-call.output")
    waitFor(output)
    XCTAssertEqual(output.label, "edited docs/release-notes.md: 1 replacement, now 7 lines")
    app.navigationBars["edit-file"].buttons.firstMatch.tap()
    waitForGone(byID("tool-call.heading"))
  }

  /// A tap on the web-search line opens that call; Follow then shows the latest, edit-file.
  func testATapOnACallsLineShowsThatCallUntilFollow() {
    launch()
    openAgent("Release notes")
    let line = element(app.buttons, containing: "semver release notes")
    waitFor(line)
    line.tap()
    waitFor(byID("tool-call.heading"))
    let heading = byID("tool-call.heading")
    waitFor(heading)
    XCTAssertTrue(heading.label.contains("WEB SEARCH"), heading.label)
    waitFor(element(app.staticTexts, containing: "query: semver release notes"))
    let output = byID("tool-call.output")
    waitFor(output)
    XCTAssertEqual(output.label, "1. Semantic Versioning 2.0.0")
    let follow = app.buttons["Follow"]
    waitFor(follow)
    follow.tap()
    waitForGone(follow)
    XCTAssertTrue(heading.label.contains("EDIT FILE"), heading.label)
    XCTAssertEqual(output.label, "edited docs/release-notes.md: 1 replacement, now 7 lines")
    app.navigationBars["edit-file"].buttons.firstMatch.tap()
    waitForGone(byID("tool-call.heading"))
  }

  /// A file tool's line opens its file on a tap, so its long press offers Show Call Details.
  func testALongPressShowsAFileCallsDetails() {
    launch()
    openAgent("Release notes")
    let line = element(app.buttons, containing: "write-file: docs/release-notes.md")
    waitFor(line)
    line.press(forDuration: 1.2)
    let item = app.buttons["Show Call Details"]
    waitFor(item)
    item.tap()
    waitFor(byID("tool-call.heading"))
    let heading = byID("tool-call.heading")
    waitFor(heading)
    XCTAssertTrue(heading.label.contains("WRITE FILE"), heading.label)
    waitFor(element(app.staticTexts, containing: "content: # Release notes"))
    waitFor(app.buttons["Follow"])
  }

  /// Options > Show Details always opens the latest call, with no Follow.
  func testTheOptionsItemFollowsTheLatestCall() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let button = app.buttons["Show Details"]
    waitFor(button)
    button.tap()
    waitFor(byID("tool-call.heading"))
    XCTAssertFalse(app.buttons["Follow"].exists)
  }

  /// An agent that has made no call: the screen says so.
  func testTheScreenSaysSoWhenThereIsNoCall() {
    launch()
    openAgent("Rust port")
    app.buttons["Options"].tap()
    let button = app.buttons["Show Details"]
    waitFor(button)
    button.tap()
    waitFor(app.navigationBars["Details"])
    waitFor(app.staticTexts["No Details"])
  }

  /// Item 114834 (004716): while an approved command runs, the working line names it, and a
  /// tap on the line pushes the detail screen on that call, its arguments showing.
  func testATapOnTheWorkingLineOpensTheRunningCall() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    // The call must run a second before the line says "Running run-shell…".
    // Found by its words: the transcript's identifier names everything under it.
    let line = element(app.descendants(matching: .any), containing: "Running run-shell")
    waitFor(line)
    line.tap()
    waitFor(byID("tool-call.heading"))
    let heading = byID("tool-call.heading")
    waitFor(heading)
    waitFor(element(app.staticTexts, containing: "command: xcodebuild test"))
  }
}
