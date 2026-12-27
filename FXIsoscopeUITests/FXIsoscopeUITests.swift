import XCTest

/// The app at a glance: the current window's sessions, the switcher's Macs and windows,
/// and Settings. The standard demo (`FX_DEMO=1`) has fx-agents and fx-research on the
/// MacBook Air and fx-home on the Mac mini.
@MainActor
final class FXIsoscopeUITests: DemoUITestCase {
  func testLaunchShowsTheFirstWindowsSessions() {
    launch("1", fresh: true)
    waitFor(app.navigationBars["fx-agents"])
    waitFor(row("Phone notifications"))
    XCTAssertTrue(element(app.buttons, containing: "needs approval").exists, "the state in words")
    reveal(row("Rust port"))  // further down, under its folder's heading
  }

  func testTheSwitcherGroupsWindowsByMac() {
    launch()
    showSwitcher()
    waitFor(element(app.staticTexts, containing: "Sam's MacBook Air"))
    XCTAssertTrue(element(app.staticTexts, containing: "Mac mini").exists)
    XCTAssertTrue(element(app.buttons, containing: "fx-research").exists)
    XCTAssertTrue(element(app.buttons, containing: "fx-home").exists)
    XCTAssertTrue(app.navigationBars["4 Shared Windows"].exists)
  }

  func testPickingAWindowShowsIt() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    waitFor(row("Reading list"))
    XCTAssertFalse(row("Phone notifications").exists)
  }

  /// A card with attention opens the first session asking for the user, on top of the
  /// window's list (12 Nov); one without comes back to the window's list.
  func testACardWithAttentionOpensTheFirstAskingSession() {
    launch()
    showSwitcher()
    pickWindow("fx-research")  // no attention: its list
    waitFor(row("Reading list"))
    showSwitcher()
    let card = element(app.buttons, containing: "fx-agents")
    waitFor(card)
    card.tap()
    // "Phone notifications" (scopes / fx-isoscope) comes before "Rust port" (tools / …).
    waitFor(app.descendants(matching: .any)["transcript"])
    waitForText("xcodebuild test")
    // The stack is built from the agent's place (item 145158): Back climbs a level at a time.
    // Only a row's tap pushes an agent's screen (item 070313), so the stack holds none.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(row("Phone notifications"))
    XCTAssertFalse(conversationRow.exists, "no agent's screen on the card's stack")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(app.navigationBars["fx-agents"])
  }

  /// The dot's tap finds the asking session whichever tab the window was left on.
  func testACardWithAttentionOpensTheAskingSessionFromAnyTab() {
    launch()
    pickView("All agents")
    showSwitcher()
    pickWindow("fx-research")
    showSwitcher()
    let card = element(app.buttons, containing: "fx-agents")
    waitFor(card)
    card.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
  }

  /// The switcher's pick leaves a conversation that is open: from inside one, a card with
  /// attention still lands on its asking session (15 Nov).
  func testACardWithAttentionLeavesAnOpenConversation() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    openAgent("Reading list")
    XCTAssertFalse(element(app.staticTexts, containing: "xcodebuild test").exists)
    showSwitcher()
    let card = element(app.buttons, containing: "fx-agents")
    waitFor(card)
    card.tap()
    waitForText("xcodebuild test")
    XCTAssertTrue(app.navigationBars.buttons.element(boundBy: 0).exists)
  }

  /// Mail waiting moves nobody (1.137.0): a card whose only attention is mail (fx-home's)
  /// comes back where you were, the session left open there, and the mail still waits in
  /// the list behind it.
  func testACardWithOnlyMailComesBackWhereYouWere() {
    launch()
    showSwitcher()
    pickWindow("fx-home")
    open("Backups")
    let transcript = app.descendants(matching: .any)["transcript"]
    waitFor(transcript)
    showSwitcher()
    pickWindow("fx-research")
    // Back to fx-home, where Backups was left open: still open, not the list at the mail.
    showSwitcher()
    let card = element(app.buttons, containing: "fx-home")
    waitFor(card)
    card.tap()
    waitFor(transcript)
    XCTAssertFalse(app.descendants(matching: .any)["mail-waiting"].exists, "not the list")
    // Back goes to the list, past the agent's screen (item 070313), where the mail still waits.
    backToWindow()
    waitFor(app.navigationBars["fx-home"])
    reveal(app.descendants(matching: .any)["mail-waiting"])
  }

  func testSettingsListsTheWindows() {
    launch()
    waitFor(app.buttons["Settings"])
    app.buttons["Settings"].tap()
    waitFor(app.staticTexts["fx-agents"])
    XCTAssertTrue(app.staticTexts["fx-home"].exists)
    XCTAssertTrue(app.buttons["Add a Shared Window"].exists)
    app.buttons["Done"].tap()
    waitFor(row("Phone notifications"))
  }

  /// Settings → Settings File (isos-3 step 2): settings.toml as written at launch, with the
  /// Live Activity's keys, and nothing to save until it is edited.
  func testSettingsFileOpensWithTheFile() {
    launch()
    waitFor(app.buttons["Settings"])
    app.buttons["Settings"].tap()
    let row = app.buttons["settings-file"]
    for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
    waitFor(row)
    row.tap()
    let text = app.textViews["settings-file-text"]
    waitFor(text)
    let written = text.value as? String ?? ""
    XCTAssertTrue(written.contains("[live_activity]"), written)
    XCTAssertTrue(written.contains("show_name = true"), written)
    // Nothing edited, nothing to save. XCUITest gets no keyboard focus in this TextEditor,
    // so the refused save is PhoneSettingsTests' `aBrokenSaveIsRefusedAndLeavesTheText`.
    XCTAssertFalse(app.buttons["settings-file-save"].isEnabled)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["Done"].tap()
  }

  func testMailWaitingShowsInItsMicrospace() {
    launch()
    // Down the list: the window's mail sits under its microspace, past the rows above it.
    reveal(app.descendants(matching: .any)["mail-waiting"])
  }
}
