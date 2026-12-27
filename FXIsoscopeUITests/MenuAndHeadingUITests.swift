import XCTest

/// The Mac's conventions on the phone (231939): a row's long-press menu lists only what can
/// act, with Receive Mail and the shells; a heading is in title style, not iOS's capitals.
/// Each keeps a screenshot with the run.
@MainActor
final class MenuAndHeadingUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func keepScreenshot(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// A running agent's row (fx-research's "Reading list", with a shell open and its
  /// microspace's mail recipient by hand): no Start and no Archive, Restart, one of Sleep or
  /// Wake, New Shell and New Unsandboxed Shell, and Receive Mail ticked.
  func testARunningAgentsRowListsOnlyWhatCanAct() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    pickView("Active agents")
    let agent = row("Reading list")
    waitFor(agent)
    agent.press(forDuration: 1.2)
    waitFor(app.buttons["Restart"].firstMatch)
    XCTAssertFalse(app.buttons["Start"].exists, "it runs")
    XCTAssertFalse(app.buttons["Archive"].exists, "it runs")
    XCTAssertNotEqual(
      app.buttons["Sleep"].exists, app.buttons["Wake"].exists, "one of Sleep or Wake")
    XCTAssertTrue(app.buttons["New Shell"].exists)
    XCTAssertTrue(app.buttons["New Unsandboxed Shell"].exists)
    let mail = app.buttons["Receive Mail"].firstMatch
    XCTAssertTrue(mail.exists, "ticked, so it stays")
    // (A context menu's item doesn't report its accessibility value to XCUITest.)
    XCTAssertFalse(mail.isEnabled, "nothing more to do on the recipient")
    keepScreenshot("running-agent-row-menu")
  }

  /// A running agent that isn't its microspace's recipient (coord-code; coord-analysis is):
  /// Receive Mail is there and enabled, with the value Off. It once hid on every such row,
  /// since the phone looked for the mover's report, which it holds only on the Mailer screen.
  func testReceiveMailShowsEnabledOnARowThatIsNotTheRecipient() {
    launch("marks", fresh: true)
    pickView("All agents")
    let agent = row("coord-code")
    for _ in 0..<6 where !agent.exists { app.swipeUp() }
    waitFor(agent)
    agent.press(forDuration: 1.2)
    let mail = app.buttons["Receive Mail"].firstMatch
    waitFor(mail)
    XCTAssertTrue(mail.isEnabled, "a tap makes it the recipient")
    keepScreenshot("not-the-recipient-row-menu")
  }

  /// Settings' headings keep their title style.
  func testSettingsHeadingsAreInTitleStyle() {
    launch()
    waitFor(app.buttons["Settings"])
    app.buttons["Settings"].tap()
    let about = app.staticTexts["About"]
    for _ in 0..<8 where !(about.exists && about.isHittable) { app.swipeUp() }
    waitFor(about)
    XCTAssertFalse(app.staticTexts["ABOUT"].exists)
    keepScreenshot("settings-headings")
  }

  /// The Auditor's filter sheet keeps "Time" in title style.
  func testTheAuditorsFilterSheetHeadingsAreInTitleStyle() {
    launch()
    revealService(byID("audit-row"))
    byID("audit-row").tap()
    waitFor(app.navigationBars["Auditor"])
    byID("audit-filter").tap()
    waitFor(byID("audit-filter-done"))
    let time = app.staticTexts["Time"]
    for _ in 0..<5 where !(time.exists && time.isHittable) { app.swipeUp() }
    waitFor(time)
    XCTAssertFalse(app.staticTexts["TIME"].exists)
    keepScreenshot("auditor-filter-headings")
  }

  /// The Pacer's headings keep their title style.
  func testThePacersHeadingsAreInTitleStyle() {
    launch()
    revealService(byID("pacer-row"))
    byID("pacer-row").tap()
    waitFor(app.navigationBars["Pacer"])
    // The screenshot is what shows the style; XCUITest may not report the capitals at all.
    // The demo harness sends pacing figures, so the Policy section's heading shows (231939).
    waitFor(byID("pacer-screen"))
    XCTAssertFalse(byID("pacer-empty").exists, "the demo pacer has figures")
    waitFor(app.staticTexts["Policy"])
    for heading in ["POLICY", "SLOTS", "WINDOWS", "RESERVE", "ACCOUNTS"] {
      XCTAssertFalse(app.staticTexts[heading].exists, heading)
    }
    keepScreenshot("pacer-headings")
  }
}
