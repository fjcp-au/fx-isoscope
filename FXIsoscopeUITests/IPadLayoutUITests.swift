import XCTest

/// The iPad's layout (arch backlog 20261108233411): the list in a sidebar, and a session
/// picked in it shown beside it, the list staying on screen. Only on an iPad: on a phone
/// these skip, since its layout is the one stack the other suites drive.
@MainActor
final class IPadLayoutUITests: DemoUITestCase {
  override func setUp() async throws {
    try await super.setUp()
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's layout")
  }

  func testNothingIsBesideTheListAtFirst() {
    launch()
    waitFor(row("Phone notifications"))
    waitFor(app.staticTexts["No Agent Open"])
    // Settings at the top left of the sidebar's list, not in a bottom bar.
    let settings = app.navigationBars.buttons["Settings"]
    waitFor(settings)
    XCTAssertLessThan(settings.frame.midX, app.windows.firstMatch.frame.width / 2)
  }

  func testASessionOpensBesideTheListAndTheListStays() {
    launch()
    openAgent("Release notes")
    // Since item 070313 the sidebar shows the agent's own screen (its Conversation row, its
    // shells and reminders), not the list of rows: the Conversation row is the lit one.
    XCTAssertTrue(
      app.navigationBars["Release notes"].exists, "the sidebar shows the agent's screen beside it")
    XCTAssertTrue(conversationRow.isSelected, "and its Conversation row is highlighted")
    XCTAssertFalse(app.staticTexts["No Agent Open"].exists)
  }

  func testPickingAnotherSessionReplacesTheOneBeside() {
    launch()
    openAgent("Release notes")
    let title = app.staticTexts.matching(identifier: "session-title").firstMatch
    XCTAssertTrue(eventually { title.label == "Release notes" }, "the pane beside shows the first")
    // Back in the sidebar to the list, then the other agent.
    app.navigationBars["Release notes"].buttons.firstMatch.tap()
    openAgent("Rust port")
    // The first agent's transcript still shows beside, so `openAgent` stops at the new
    // agent's screen: its Conversation row opens its transcript there.
    XCTAssertTrue(eventually { app.navigationBars["Rust port"].exists }, "the other agent's screen")
    if !conversationRow.isSelected { conversationRow.tap() }
    XCTAssertTrue(eventually { conversationRow.isSelected }, "the other agent's Conversation row is lit")
    XCTAssertTrue(
      eventually { app.staticTexts.matching(identifier: "session-title").firstMatch.label == "Rust port" },
      "the pane beside shows the other session")
  }

  /// The merge on a regular width is the Mac's: Yours and On disk beside each other, a bar of
  /// previous, next, Mine and Disk's, Keep All Mine, Take All from Disk and Done. (SwiftUI's
  /// size class chooses it, not the device.)
  func testAMergeIsSideBySide() {
    launch()
    let row = app.buttons.matching(
      NSPredicate(format: "identifier == 'file-session:docs/design.md'")
    ).firstMatch
    reveal(row)
    row.tap()
    let text = app.descendants(matching: .any)["editor-text"]
    waitFor(text)
    waitFor(app.buttons["editor-take-over"])
    app.buttons["editor-take-over"].tap()
    waitForGone(app.buttons["editor-take-over"])
    typeKeys("disk-changes")

    waitFor(app.descendants(matching: .any)["editor-merge"])
    waitFor(app.descendants(matching: .any)["editor-merge-yours"])
    waitFor(app.descendants(matching: .any)["editor-merge-disk"])
    XCTAssertFalse(
      app.descendants(matching: .any)["editor-merge-mine-card"].exists, "no stacked cards")
    XCTAssertEqual(app.staticTexts["editor-merge-position"].label, "Difference 1 of 2")
    waitFor(app.buttons["editor-merge-keep-all-mine"])
    waitFor(app.buttons["editor-merge-take-all"])
    app.buttons["editor-merge-next"].tap()
    XCTAssertTrue(eventually { app.staticTexts["editor-merge-position"].label == "Difference 2 of 2" })
    app.buttons["Disk's"].tap()
    app.buttons["editor-merge-done"].tap()
    waitForGone(app.descendants(matching: .any)["editor-merge"])
    XCTAssertTrue(
      eventually { (text.value as? String)?.contains("let answer = 43") == true },
      "the disk's answer at the second difference: \(String(describing: text.value))")
  }

  func testTheSessionWorksBesideTheList() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    waitForText("All the unit tests passed.")
  }
}
