import XCTest

/// "On This iPhone": the phone's own nanoagents, against the fixture transport (no real
/// key, no network): the window's list, a conversation's answer, Stop, an error with Retry,
/// a swipe to delete, and the way to Settings with no provider set up.
@MainActor
final class NanoUITests: DemoUITestCase {
  private var messageField: XCUIElement { app.descendants(matching: .any)["message-field"] }
  private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

  /// The window "On This iPhone" from the switcher.
  private func openNanoWindow(file: StaticString = #filePath, line: UInt = #line) {
    showSwitcher(file: file, line: line)
    let card = any("nano-window-card")
    // Its card is at the foot of the switcher, in a lazy grid: below the demo's shared
    // windows it isn't made until it is scrolled to.
    for _ in 0..<4 where !card.waitForExistence(timeout: 1) { app.swipeUp() }
    waitFor(card, file: file, line: line)
    card.tap()
    waitFor(app.navigationBars["On This iPhone"], file: file, line: line)
  }

  /// A new conversation, one message typed and sent.
  private func startConversation(saying text: String, file: StaticString = #filePath, line: UInt = #line) {
    let new = any("nano-new-agent")
    waitFor(new, file: file, line: line)
    new.tap()
    waitFor(messageField, file: file, line: line)
    messageField.tap()
    messageField.typeText(text)
    any("nano-send").tap()
  }

  func testTheWindowListsItsConversationsNewestFirst() {
    launch()
    openNanoWindow()
    let rows = app.descendants(matching: .any).matching(identifier: "nano-row")
    waitFor(rows.firstMatch)
    XCTAssertEqual(rows.count, 3)
    XCTAssertTrue(
      rows.element(boundBy: 0).label.hasPrefix("Explain a closure"), "the newest one first")
  }

  /// A conversation longer than the screen opens at its latest message, and scrolled up it
  /// shows the agent transcript's capsule, which goes back down (arch backlog
  /// 20261122081552: it opened at its start, with no way down).
  func testALongConversationOpensAtItsLatestMessage() {
    launch()
    openNanoWindow()
    let row = app.descendants(matching: .any).matching(identifier: "nano-row")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Walk me through a sourdough bake")).firstMatch
    waitFor(row)
    row.tap()
    let last = element(app.staticTexts, containing: "let the loaf cool for an hour")
    waitFor(last)
    XCTAssertTrue(eventually { last.isHittable }, "opened at its latest message")
    XCTAssertFalse(any("jump-to-latest").exists, "no capsule at the end")

    let first = element(app.staticTexts, containing: "Walk me through a sourdough bake")
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<6 where !first.isHittable { scroll.swipeDown() }
    XCTAssertFalse(last.isHittable, "scrolled up, away from the end")
    let capsule = any("jump-to-latest")
    waitFor(capsule)
    capsule.tap()
    XCTAssertTrue(eventually { last.isHittable }, "the capsule goes back to the end")
  }

  func testANewAgentAnswersFromTheFixture() {
    launch()
    openNanoWindow()
    startConversation(saying: "Hello")
    waitForText("Hello")
    waitForText("Hello from the fixture.")
    XCTAssertTrue(any("nano-model").exists)
  }

  func testAnAnswerWithMarkdownIsDrawnAsMarkdown() {
    launch()
    openNanoWindow()
    startConversation(saying: "markdown please")
    waitForText("Here is some code:")
    waitForText("let answer = 42")
  }

  func testStopKeepsWhatCameMarkedCutOffWithRetry() {
    launch()
    openNanoWindow()
    startConversation(saying: "slow answer")
    let stop = any("nano-stop")
    waitFor(stop)
    waitForText("word1")
    stop.tap()
    waitFor(any("nano-problem"))
    XCTAssertTrue(element(app.staticTexts, containing: "word1").exists, "what came is kept")
    waitFor(any("nano-retry"))
    waitFor(any("nano-send"))
  }

  func testAnErrorIsInlineAndRetryTriesAgain() {
    launch()
    openNanoWindow()
    startConversation(saying: "flaky one")
    waitFor(any("nano-problem"))
    XCTAssertTrue(element(app.staticTexts, containing: "flaky one").exists, "the question stays")
    any("nano-retry").tap()
    waitForText("Hello from the fixture.")
    waitForGone(any("nano-problem"))
  }

  func testATooLongConversationSuggestsANewOne() {
    launch()
    openNanoWindow()
    startConversation(saying: "toolong")
    waitForText("new conversation")
  }

  func testSwipingDeletesAConversation() {
    launch()
    openNanoWindow()
    let rows = app.descendants(matching: .any).matching(identifier: "nano-row")
    waitFor(rows.firstMatch)
    let before = rows.count
    rows.element(boundBy: 0).swipeLeft()
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(eventually { rows.count == before - 1 }, "one fewer conversation")
  }

  func testWithNoProviderTheWindowPointsToSettings() {
    launch("unpaired")
    openNanoWindow()
    waitFor(any("nano-no-provider"))
    any("nano-open-settings").tap()
    waitFor(app.navigationBars["Settings"])
    // Below the Location section on an iPhone, so off the first screen.
    reveal(any("nano-add-provider"))
  }

  func testAProviderAddedInSettingsMakesNewAgentWork() {
    launch("unpaired")
    openNanoWindow()
    any("nano-open-settings").tap()
    let add = any("nano-add-provider")
    reveal(add)
    add.tap()
    let name = app.textFields["nano-provider-name"]
    waitFor(name)
    name.tap()
    name.typeText("Fixture")
    let key = app.secureTextFields["nano-provider-key"]
    key.tap()
    key.typeText("not-a-real-key")
    app.buttons["nano-provider-save"].tap()
    waitFor(element(app.staticTexts, containing: "key saved"))
    app.buttons["Done"].tap()
    waitFor(app.navigationBars["On This iPhone"])
    // A provider with no default model (it's in the settings file now): the conversation's
    // menu has the models fetched on saving it.
    let new = any("nano-new-agent")
    waitFor(new)
    new.tap()
    let menu = any("nano-model-menu")
    waitFor(menu)
    menu.tap()
    let large = app.buttons["Claude Demo Large"].firstMatch
    waitFor(large)
    large.tap()
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Hello")
    any("nano-send").tap()
    waitForText("Hello from the fixture.")
  }
}
