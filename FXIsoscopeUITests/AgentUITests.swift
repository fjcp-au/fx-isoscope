import XCTest

/// An agent session's screen: its transcript, and answering MICA's gates (an approval, a
/// question, the prompt) and its queue, each proved by what the pretend harness sends back.
@MainActor
final class AgentUITests: DemoUITestCase {
  private var messageField: XCUIElement { app.descendants(matching: .any)["message-field"] }

  /// A minute a test, the shortest allowance that changes anything (it rounds up to whole
  /// minutes): a late flake hit the run's 2-minute one, waiting out a tap on a hung app
  /// (arch backlog 20261201104325). The taken-back-line test is the one long chain (49 s
  /// alone, over the minute on a loaded Mac, regression round 2), so it gets 3 minutes.
  override func setUp() async throws {
    try await super.setUp()
    executionTimeAllowance = name.contains("testATakenBackLineSentAgain") ? 180 : 60
  }

  func testTheTranscriptShowsTheHistory() {
    launch()
    openAgent("Phone notifications")
    waitForText("Notifications are in.")
    // The user's words are a button now: a tap on the bubble opens its detail screen (142116).
    XCTAssertTrue(element(app.buttons, containing: "Add phone notifications").exists)
  }

  /// The microspace's name is centred under the conversation's title, its icon hanging to
  /// the left outside the centring (15 Nov).
  func testTheSubtitleIsCentredUnderTheTitle() {
    launch()
    openAgent("Phone notifications")
    let title = app.staticTexts["session-title"]
    let subtitle = app.staticTexts["session-subtitle"]
    waitFor(title)
    waitFor(subtitle)
    XCTAssertEqual(subtitle.frame.midX, title.frame.midX, accuracy: 2)
    // And the pair sits in the middle of the bar, not pushed to the left.
    let bar = app.navigationBars.firstMatch
    let buttons = bar.buttons.allElementsBoundByIndex.map { "\($0.label)@\($0.frame)" }
    XCTAssertEqual(
      title.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 20,
      "title \(title.frame) bar \(bar.frame) buttons \(buttons)")
    XCTAssertGreaterThan(subtitle.frame.minX, app.navigationBars.buttons.element(boundBy: 0).frame.maxX)
  }

  func testApprovingRunsTheCommand() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.staticTexts["ask-text"])
    XCTAssertTrue(app.staticTexts["ask-text"].label.contains("xcodebuild test"))
    // One command has no "Command 1 of 1" caption (the Mac's card).
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Command '")).firstMatch.exists)
    app.buttons["Approve"].tap()
    waitForText("All the unit tests passed.")
    waitForGone(app.buttons["Approve"])
  }

  /// An approval of several commands has a field each, captioned "Command 1 of 2" (the Mac's
  /// card); a single command has no caption.
  func testAnApprovalOfTwoCommandsHasAFieldEach() {
    launch("two-commands")
    openAgent("Phone notifications")
    waitFor(app.staticTexts["ask-text"])
    XCTAssertTrue(app.staticTexts["ask-text"].label.contains("xcodebuild test"))
    XCTAssertTrue(app.staticTexts["ask-text-2"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["ask-text-2"].label, "git status --short")
    XCTAssertTrue(app.staticTexts["Command 1 of 2"].exists)
    XCTAssertTrue(app.staticTexts["Command 2 of 2"].exists)
  }

  /// The call's network under its line (scopekit 7.3.0's `TranscriptRows`): one `Network:`
  /// line naming the hosts reached, then a `Blocked:` line for each refusal, once, never a
  /// plain `denied` line.
  func testAToolRowShowsItsNetworkAndOpensIt() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    // A line with no tap is static text (its copy menu may make it a button).
    _ = transcriptText("Network: developerservices2.apple.com/…")
    _ = transcriptText("Blocked: uploads.github.com:443")
    _ = transcriptText("Blocked: 203.0.113.7:22")
    XCTAssertFalse(element(app.staticTexts, containing: "denied ").exists, "each refusal once")
    XCTAssertFalse(element(app.buttons, containing: "denied ").exists, "each refusal once")
  }

  /// A replayed compaction: one `Compacted:` line with its figures, whose tap opens the
  /// summary; MICA's notice isn't drawn beside it.
  func testACompactionIsOneRowThatOpensToItsSummary() {
    launch()
    openAgent("Publish hardening")
    let row = element(app.buttons, containing: "Compacted: 266,842")
    waitFor(row)
    let summary = element(app.staticTexts, containing: "The user asked for the share listener")
    XCTAssertFalse(summary.exists, "closed")
    XCTAssertFalse(element(app.staticTexts, containing: "[compacted").exists, "no notice row")
    XCTAssertFalse(element(app.buttons, containing: "[compacted").exists, "no notice row")
    row.tap()
    waitFor(summary)
  }

  func testDenyingDoesnt() {
    launch()
    openAgent("Phone notifications")
    waitFor(app.buttons["Deny"])
    app.buttons["Deny"].tap()
    waitForText("not running it")
  }

  func testAnsweringAQuestion() {
    launch()
    openAgent("Rust port")
    let field = app.descendants(matching: .any)["answer-field"]
    waitFor(field)
    field.tap()
    field.typeText("micro-wire")
    app.buttons["Send Answer"].tap()
    waitForText("Thanks: going with micro-wire.")
  }

  /// A question is markdown (mitp's contract): the card draws its list and code spans,
  /// with no backticks or asterisks left showing.
  func testAQuestionIsDrawnAsMarkdown() {
    launch()
    openAgent("Rust port")
    waitForText("Which crate should hold the wire types?")
    waitForText("macroharness-core")
    waitForText("micro-wire")
    // One container carries the id, however many blocks the question has.
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "ask-text").count, 1)
    for text in app.staticTexts.allElementsBoundByIndex
    where text.label.contains("macroharness-core") || text.label.contains("micro-wire") {
      XCTAssertFalse(text.label.contains("`"), "\(text.label) shows a backtick")
      XCTAssertFalse(text.label.contains("**"), "\(text.label) shows asterisks")
    }
  }

  func testSendingAMessageAtThePrompt() {
    launch()
    openAgent("Release notes")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Add the iPad notes")
    app.buttons["Send"].tap()
    waitForText("Noted: Add the iPad notes")
  }

  // The send button is centred on the message box, with one line and with several
  // (15 Nov).
  func testTheSendButtonIsCentredOnTheMessageBox() {
    launch()
    openAgent("Release notes")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("One")
    let send = app.buttons["Send"]
    XCTAssertEqual(send.frame.midY, messageField.frame.midY, accuracy: 2)
    messageField.typeText(" two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twenty-one twenty-two twenty-three twenty-four twenty-five")
    // The field grows a moment after the typing returns, so wait for it.
    XCTAssertTrue(eventually { messageField.frame.height > 60 }, "the field grew: \(messageField.frame.height)")
    XCTAssertEqual(send.frame.midY, messageField.frame.midY, accuracy: 2)
  }

  // The prompt cache's countdown after the context percentage (1.94.0); the demo's cache
  // is an hour, so it reads in minutes.
  func testTheStatusLineCountsDownTheCache() {
    launch()
    openAgent("Release notes")
    let line = app.descendants(matching: .any)["status-line"]
    waitFor(line)
    XCTAssertTrue(
      eventually { line.label.contains("12% of context") && line.label.contains("cache 5") },
      "the countdown after the percentage, not \(line.label)")
  }

  // 175623: the status line shows the account's limits (the demo's weekly 83% and five-hour
  // 24%), and a tap on it opens the full gauge in a sheet.
  func testTheStatusLineShowsTheLimitsAndATapOpensTheGauge() {
    launch()
    openAgent("Release notes")
    let line = app.descendants(matching: .any)["status-line"]
    waitFor(line)
    XCTAssertTrue(
      eventually { line.label.contains("weekly 83%") && line.label.contains("5-hour 24%") },
      "the limits in the line, not \(line.label)")
    line.tap()
    waitFor(app.descendants(matching: .any)["agent-limits-sheet"])
  }

  func testAMessageWhileWorkingIsQueuedAndCanBeTakenBack() {
    launch()
    openAgent("Publish hardening")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Then the tests")
    app.buttons["Queue"].tap()
    let queued = app.descendants(matching: .any)["queued-line"]
    waitFor(queued)
    app.buttons["Take Back"].firstMatch.tap()
    waitForGone(queued)
  }

  // The user, 14 Nov: text taken back and sent again came back into the field each time he
  // returned to the session (its kept watch's old `recalled` applied again).
  func testATakenBackLineSentAgainDoesntComeBackWithTheScreen() {
    launch()
    openAgent("Publish hardening")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Then the docs")
    app.buttons["Queue"].tap()
    let queued = app.descendants(matching: .any)["queued-line"]
    waitFor(queued)
    app.buttons["Take Back"].firstMatch.tap()
    XCTAssertTrue(eventually { self.fieldText.contains("Then the docs") }, "back in the field")
    app.buttons["Queue"].tap()
    waitFor(queued)
    XCTAssertTrue(eventually { !self.fieldText.contains("Then the docs") }, "queued again, the field empty")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    openAgent("Publish hardening")
    waitFor(messageField)
    XCTAssertFalse(fieldText.contains("Then the docs"), "nothing sent comes back with the screen")
  }

  // 175627: the demo answers a queue late; the text leaves the field and shows as a sending
  // chip at once, and the queued line takes its place at the first summary after the reply.
  func testAQueuedSendShowsAsASendingChipAtOnce() {
    launch()
    openAgent("Publish hardening")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Then the changelog")
    app.buttons["Queue"].tap()
    let sending = app.descendants(matching: .any)["sending-line"]
    waitFor(sending)
    XCTAssertTrue(eventually { !self.fieldText.contains("Then the changelog") }, "the field cleared")
    waitFor(app.descendants(matching: .any)["queued-line"])
    waitForGone(sending)
  }

  private var fieldText: String { messageField.value as? String ?? "" }

  func testStoppingTheTurnReturnsToThePrompt() {
    launch()
    openAgent("Publish hardening")
    waitFor(app.buttons["Interrupt"])
    XCTAssertFalse(app.buttons["Stop"].exists, "no longer called Stop")
    app.buttons["Interrupt"].tap()
    waitForGone(app.buttons["Interrupt"])
    XCTAssertTrue(eventually { self.messageField.placeholderValue == "Message Micah" })
  }

  func testRestartingResumesTheConversationInPlace() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let restart = app.buttons["Restart"]
    waitFor(restart)
    restart.tap()
    // A live session asks first, with the Mac's question.
    let confirm = app.alerts.buttons["Restart"]
    waitFor(confirm)
    confirm.tap()
    // The new session resumes the same conversation, in this screen's place.
    waitForText("where Release notes stood")
  }

  /// A file tool's call is one `edit-file: path` line, and a tap on it opens a viewer on the
  /// file (the demo's viewer is the file's name as a heading).
  func testAnEditFileLineOpensItsFile() {
    launch()
    openAgent("Release notes")
    let edit = element(app.buttons, containing: "edit-file: docs/release-notes.md")
    reveal(edit)
    edit.tap()
    waitForGone(edit)
    waitForText("release-notes.md")
  }

  /// A file link in an answer opens a viewer on the file, read from the agent's microspace
  /// (the demo's viewer is the file's name as a heading).
  func testAFileLinkInAnAnswerOpensItsViewer() {
    launch()
    openAgent("Phone notifications")
    let link = transcriptText("docs/functional-design.md")
    link.tap()
    waitForGone(link)
    waitForText("functional-design.md")
  }

  /// A long press on a block of an answer offers the Mac's copies: the block, the answer,
  /// and from here; Copy Link only on a block that holds a link.
  func testALongPressOnAnAnswerOffersItsCopies() {
    launch()
    openAgent("Phone notifications")
    let paragraph = transcriptText("Notifications are in.")
    paragraph.press(forDuration: 1.2)
    let copyParagraph = app.buttons["Copy Paragraph"].firstMatch
    waitFor(copyParagraph)
    XCTAssertTrue(app.buttons["Copy Answer"].firstMatch.exists)
    XCTAssertTrue(app.buttons["Copy from Here"].firstMatch.exists)
    XCTAssertFalse(app.buttons["Copy Link"].firstMatch.exists, "this paragraph holds no link")
    copyParagraph.tap()
    waitForGone(copyParagraph)

    let link = transcriptText("docs/functional-design.md")
    link.press(forDuration: 1.2)
    let copyLink = app.buttons["Copy Link"].firstMatch
    waitFor(copyLink)
    copyLink.tap()
    waitForGone(copyLink)
  }

  /// A transcript's words, as a link where they're one, else as text, else as the button a
  /// context menu may make of them: typed queries only, never `descendants(matching: .any)`
  /// by label, whose slow snapshot hung a run (`hard-won-knowledge.md`, 6 Nov).
  private func transcriptText(
    _ words: String, file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let candidates = [app.links, app.staticTexts, app.buttons].map { element($0, containing: words) }
    XCTAssertTrue(
      eventually { candidates.contains { $0.exists } }, "never appeared: \(words)", file: file, line: line)
    return candidates.first { $0.exists } ?? candidates[1]
  }

  /// A typed message's long press copies it, named for its kind.
  func testALongPressOnAMessageOffersCopyMessage() {
    launch()
    openAgent("Phone notifications")
    let message = transcriptText("Add phone notifications")
    message.press(forDuration: 1.2)
    waitFor(app.buttons["Copy Message"].firstMatch)
    XCTAssertTrue(app.buttons["Copy from Here"].firstMatch.exists)
    XCTAssertFalse(app.buttons["Copy Paragraph"].firstMatch.exists, "a message isn't in blocks")
  }

  /// The transcript scrolls only up and down (16 Nov): rows that want more width
  /// than the screen (a long code line, a table cell, a path, a long command) stay within
  /// it (checked from the frames, with no swipe). A table too wide for the screen is the one
  /// exception, since scopekit 6.3.0: it scrolls inside itself (`TranscriptTableView`), so
  /// its cells, which the demo's seven-column table makes wider than the screen, are left out.
  func testTheTranscriptNeverScrollsSideways() {
    launch("wide")
    openAgent("Phone notifications")
    let transcript = app.scrollViews.firstMatch
    waitFor(transcript)
    // A still check, no swipe: a drag that ends over a call line or the user's message is read
    // as a tap and opens its screen (five failed runs, d8ff3859 to 07a6beb2). The column can
    // only scroll sideways if a row is wider than the screen, and that shows in the frames, so
    // every text's frame must lie inside the window, and the column itself no wider than it.
    // One snapshot gives every frame at one moment, from the whole app: the first run found
    // the column's own subtree held no static text (the "transcript" identifier names its rows).
    let screen = app.windows.firstMatch.frame
    // The rows come in after the screen opens ("Catching up with the Mac…"), so wait for the
    // demo's last answer before the one snapshot.
    waitFor(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'quoted'")).firstMatch)
    let tree = try? app.snapshot()
    guard let tree else { return XCTFail("no snapshot of the app") }
    var texts: [any XCUIElementSnapshot] = []
    var kinds: [String: Int] = [:]
    func collect(_ node: any XCUIElementSnapshot) {
      kinds["\(node.elementType.rawValue)", default: 0] += 1
      if node.elementType == .staticText { texts.append(node) }
      for child in node.children {
        collect(child)
      }
    }
    collect(tree)
    let column = try? transcript.snapshot()
    // A table too wide for the screen scrolls inside itself (`TranscriptTableView`), so the
    // demo's tables' cells (the seven columns, and the path cell of the two-column one), wider than the screen, are the one thing left out.
    let tableCells: Set<String> = [
      "Notifications", "Authorization", "Registration", "Environment", "Credentials",
      "Certificates", "Provisioning", "Path", "Note", "one", "short",
    ]
    var checked: [String] = []
    // A selectable ask text reports itself 4 pt out, as it does at rest (the gate's command).
    for text in texts where !tableCells.contains(text.label) && text.identifier != "ask-text"
      && !text.label.hasPrefix("a note with many words")
      && !text.label.hasPrefix("FXIsoscope/Views/HarnessAgentScreen")
    {
      checked.append(String(text.label.prefix(40)))
      XCTAssertGreaterThanOrEqual(
        text.frame.minX, screen.minX - 0.5, "\(text.label.prefix(40)) starts left of the screen")
      XCTAssertLessThanOrEqual(
        text.frame.maxX, screen.maxX + 0.5, "\(text.label.prefix(40)) runs past the screen's right edge")
    }
    if let column {
      XCTAssertLessThanOrEqual(column.frame.width, screen.width + 0.5, "the column is wider than the screen")
    } else {
      XCTFail("no scroll view in the tree")
    }
    // It must have looked at rows, or it proves nothing.
    XCTAssertGreaterThanOrEqual(checked.count, 10, "too few texts checked: \(checked); element types in the tree: \(kinds)")
  }

  /// Sleep, as on the Mac: the harness's `pause`, whose blank Enters at the prompt go on
  /// until MICA is away; then Wake is live and Sleep greyed (both always shown).
  func testPuttingAnIdleAgentToSleepPutsItToSleep() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let sleep = app.buttons["Sleep"]
    waitFor(sleep)
    XCTAssertTrue(sleep.isEnabled, "idle at its prompt")
    XCTAssertFalse(app.buttons["Wake"].isEnabled, "awake, so Wake greyed")
    sleep.tap()
    XCTAssertTrue(menuShowsEnabled("Wake"), "asleep, so Wake live")
    XCTAssertFalse(app.buttons["Sleep"].isEnabled, "asleep, so Sleep greyed")
  }

  /// Wake: the harness's `unpause` brings MICA back to its prompt, and Sleep is live again.
  func testWakingAnAsleepAgentBringsSleepBack() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let sleep = app.buttons["Sleep"]
    waitFor(sleep)
    sleep.tap()
    XCTAssertTrue(menuShowsEnabled("Wake"), "asleep")
    app.buttons["Wake"].tap()
    XCTAssertTrue(menuShowsEnabled("Sleep"), "back at its prompt")
  }

  /// Keep Awake (harmonise isos-7, the Mac's one checkmark): it sends `/stay-awake`, is
  /// ticked, and greys Sleep; unticking it brings Sleep back.
  func testKeepAwakeGreysSleep() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    let keepAwake = app.buttons["Keep Awake"]
    XCTAssertTrue(eventually { keepAwake.exists }, "Keep Awake in the menu")
    XCTAssertFalse(keepAwake.isSelected, "it may sleep at first")
    keepAwake.tap()
    XCTAssertTrue(menuShowsDisabled("Sleep"), "kept awake")
    XCTAssertTrue(eventually { keepAwake.isSelected }, "Keep Awake ticked")
    keepAwake.tap()
    XCTAssertTrue(menuShowsEnabled("Sleep"), "allowed to sleep again")
  }

  /// The agent's Options carry the Mac's run items and no Emergency item (harmonise isos-7).
  func testTheOptionsHaveTheMacsItemsAndNoEmergency() {
    launch()
    openAgent("Release notes")
    app.buttons["Options"].tap()
    for title in ["Start", "Restart", "Sleep", "Wake", "Stop Now", "Keep Awake"] {
      XCTAssertTrue(eventually { self.app.buttons[title].exists }, "\(title) in the menu")
    }
    XCTAssertFalse(app.buttons["Start"].isEnabled, "already running, so Start greyed")
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Emergency'")).firstMatch.exists,
      "no Emergency item")
  }

  /// The harness's notes on a line: a replayed `[resumed: …]` on a line with no text of its
  /// own, and a live `[restart: …]` on the user's next line, each drawn as a divider (`resumed
  /// HH:mm`, `restarted HH:mm`); the routine lines stay hidden and no empty row is drawn.
  func testTheHarnesssNotesShowAsTheirOwnRows() {
    launch()
    openAgent("Publish hardening")
    // A divider is static text (`TranscriptEventDivider` says so).
    waitFor(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'resumed '")).firstMatch)
    XCTAssertFalse(element(app.staticTexts, containing: "[now: ").exists, "the routine lines hidden")
    XCTAssertFalse(
      app.staticTexts.allElementsBoundByIndex.contains { $0.label.trimmingCharacters(in: .whitespaces) == "›" },
      "no empty line drawn for the note's own entry")
    backToWindow()  // past the agent's screen (item 070313)
    openAgent("Release notes")
    waitFor(messageField)
    messageField.tap()
    messageField.typeText("Check the notes")
    app.buttons["Send"].tap()
    waitFor(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'restarted '")).firstMatch)
    XCTAssertFalse(element(app.staticTexts, containing: "[cwd: ").exists, "the routine lines hidden")
  }

  /// Opens the Options menu until `title` shows in it enabled (the harness takes a moment),
  /// leaving it open; false after ten tries.
  private func menuShowsEnabled(_ title: String) -> Bool {
    let item = app.buttons[title]
    for _ in 0..<10 {
      // The menu may still be open from the last try (a dismissing tap that missed it):
      // then its item is read where it is, and Options (hidden behind it) isn't tapped.
      if !item.exists, app.buttons["Options"].exists { app.buttons["Options"].tap() }
      if item.waitForExistence(timeout: 2), item.isEnabled { return true }
      // Close it with a tap away from it, at the screen's top middle, and wait a moment.
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
      Thread.sleep(forTimeInterval: 1)
    }
    return item.exists && item.isEnabled
  }

  /// As `menuShowsEnabled`, for an item that should show greyed.
  private func menuShowsDisabled(_ title: String) -> Bool {
    let item = app.buttons[title]
    for _ in 0..<10 {
      if !item.exists, app.buttons["Options"].exists { app.buttons["Options"].tap() }
      if item.waitForExistence(timeout: 2), !item.isEnabled { return true }
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
      Thread.sleep(forTimeInterval: 1)
    }
    return item.exists && !item.isEnabled
  }
}
