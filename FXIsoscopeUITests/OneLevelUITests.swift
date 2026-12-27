import UIKit
import XCTest

/// One level per screen, as the Files app has it (item 070313): an agent's row pushes the
/// agent's own screen (its Conversation, its shells, its reminders; no other agents, 013930) under its large
/// title; an inactive agent's row resumes it and pushes the same screen; the filter
/// bar's three filters change what a microspace lists, and a pushed screen's Filter menu offers
/// the same three. Each test launches on its own and passes alone. The folder screen's title
/// and its Back are `WindowListUITests.testDrillingDownTwoLevelsAndBack`'s; the reminder on
/// the agent's screen is `ReminderUITests`'.
@MainActor
final class OneLevelUITests: DemoUITestCase {
  private func attach(_ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Phone notifications' row pushes its screen: its large title below the back button, no
  /// trail (091655), its Conversation row and its shell; nothing opened under its row in the
  /// list. Conversation opens the transcript, and Back climbs to the screen,
  /// then to the window's.
  func testAnAgentsRowPushesItsScreen() {
    launch()
    pickView("All agents")  // the agent's row on the macrospace screen, at no folder
    openAgentScreen("Phone notifications")
    waitFor(app.navigationBars["Phone notifications"])
    XCTAssertTrue(hasLargeTitle("Phone notifications"), "its name below the back button")
    XCTAssertTrue(hasNoTrail, "no breadcrumbs")
    waitFor(firstShellRow)
    XCTAssertFalse(filterMenu.exists, "no Filter menu on an agent's screen (144916)")
    XCTAssertFalse(windowBar.exists, "the usage strip is the window's screen's alone")
    attach("1-agent-screen")
    conversationRow.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(conversationRow)
    backToWindow()
    waitFor(row("Phone notifications"))
    XCTAssertFalse(firstShellRow.exists, "no shell row under the agent's row in the list")
  }

  /// The bubble beside an agent row's chevron goes straight to the agent's conversation in one
  /// tap (item 093928); Back returns to the screen the bubble was tapped on, the list, not the
  /// agent's screen (133858).
  func testTheRowsConversationButtonOpensTheTranscript() {
    launch()
    pickView("All agents")
    let button = app.buttons.matching(identifier: "agent-row-conversation").firstMatch
    waitFor(button)
    attach("1-row-with-button")
    button.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(button)
    XCTAssertFalse(conversationRow.exists, "Back skipped the agent's screen")
    attach("2-back-on-the-list")
  }

  /// Tapping the row's state icon is the bubble's tap (041820): the conversation, and Back
  /// returns to the list.
  func testTheRowsIconOpensTheTranscriptLikeTheBubble() {
    launch()
    pickView("All agents")
    let bubble = app.buttons.matching(identifier: "agent-row-conversation").firstMatch
    waitFor(bubble)
    tapTheIconBeside(bubble)
    waitFor(app.descendants(matching: .any)["transcript"])
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(bubble)
    attach("1-back-on-the-list")
  }

  /// The icon's tap is not a second VoiceOver button (050316): the bubble is the row's one
  /// "open the conversation" button, so a row reads once.
  func testTheIconIsNotASecondVoiceOverButton() {
    launch()
    pickView("All agents")
    waitFor(app.buttons.matching(identifier: "agent-row-conversation").firstMatch)
    XCTAssertFalse(
      app.buttons["Open conversation from the icon"].exists, "the icon's button is hidden from VoiceOver")
  }

  /// Taps where the row's state icon is: left of the row, at the bubble's height.
  private func tapTheIconBeside(_ bubble: XCUIElement) {
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 34, dy: bubble.frame.midY)).tap()
  }

  /// At the default text size and the largest, a tap on the icon opens the transcript
  /// (041820 review); the screenshots show the row.
  func testTheIconTapWorksAtTheLargestTextSize() {
    launch()
    pickView("All agents")
    waitFor(app.buttons.matching(identifier: "agent-row-conversation").firstMatch)
    attach("1-default-size")
    app.terminate()
    useTheLargestTextSize()
    launch(fresh: true)
    pickView("All agents")
    let big = app.buttons.matching(identifier: "agent-row-conversation").firstMatch
    waitFor(big)
    attach("2-largest-size")
    tapTheIconBeside(big)
    waitFor(app.descendants(matching: .any)["transcript"])
  }

  /// The coord-* agent rows read in full and carry FXMacroscope's marks after the name
  /// (034448, 120153): coord-analysis shows the cup, both envelopes (the mail receiver's and
  /// the mail waiting) and the star, at the default text size and the largest. Each name is
  /// the row's whole label, never cut to "coord-..."; a screenshot of each size.
  func testTheCoordAgentRowsReadInFullWithTheirMarksAtBothTextSizes() {
    launch("marks", fresh: true)
    checkCoordRows(size: "default")
    app.terminate()
    useTheLargestTextSize()
    launch("marks", fresh: true)
    checkCoordRows(size: "largest")
  }

  /// 065743: at the largest text size no agent row runs wider than the screen, including
  /// coord-analysis with all its marks. A failure lists the row's parts' frames.
  func testNoAgentRowRunsWiderThanTheScreenAtTheLargestTextSize() {
    useTheLargestTextSize()
    launch("marks", fresh: true)
    pickView("All agents")
    let window = app.windows.firstMatch.frame
    for name in ["coord-analysis", "coord-code", "coord-design"] {
      let named = row(name)
      // The list is lazy and the usage strip (022955) takes room above it: scroll to the row.
      for _ in 0..<6 where !named.exists { app.swipeUp() }
      XCTAssertTrue(eventually { named.exists }, "\(name) is listed")
      let frame = named.frame
      let parts = named.descendants(matching: .any).allElementsBoundByIndex
        .map { "\($0.elementType.rawValue) \($0.identifier) \($0.frame)" }.joined(separator: "; ")
      attach("\(name)-at-the-largest-size")
      XCTAssertTrue(
        frame.minX >= window.minX - 0.5 && frame.maxX <= window.maxX + 0.5,
        "\(name): row \(frame) in window \(window); parts: \(parts)")
    }
  }

  /// The app is shared by every test of the process, so its launch arguments outlast this
  /// test: the text size is put back, and the app quit, when the test ends, or the tests
  /// after it would reset into a largest-size app.
  private func useTheLargestTextSize() {
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    let shared = app!
    addTeardownBlock {
      shared.launchArguments = []
      shared.terminate()
    }
  }

  private func checkCoordRows(size: String) {
    pickView("All agents")
    attach("\(size)-before-the-coord-rows")
    for name in ["coord-analysis", "coord-code", "coord-design"] {
      let named = row(name)
      // At the largest size a row can run wider than the screen (a separate item, filed), so
      // it is on screen only at the default size; at the largest it must exist, label in full.
      if size == "default" { reveal(named, agent: true) } else {
        // The list is lazy and the usage strip (022955) takes room above it: scroll to the row.
        for _ in 0..<6 where !named.exists { app.swipeUp() }
        XCTAssertTrue(eventually { named.exists }, "\(size): \(name) is listed")
      }
      XCTAssertTrue(named.label.hasPrefix(name), "\(size): the whole name \(name) is the label")
      XCTAssertFalse(named.label.hasPrefix(name + "..."), "\(size): \(name) is not cut")
    }
    // A name cut to one line keeps its whole accessibility label, so the label can't tell:
    // the long name's row must be taller than a short name's (two lines, not one) (120153).
    // At the largest size a row runs wider than the screen, so only the default size checks it.
    guard size == "default" else {
      attach("\(size)-coord-rows")
      return
    }
    let long = row("coordinator-of-the-code-review")
    reveal(long, agent: true)
    let short = row("coord-design")
    reveal(short, agent: true)
    XCTAssertGreaterThan(
      long.frame.height, short.frame.height, "\(size): the long name wraps to a second line")
    attach("\(size)-long-name")
    reveal(row("coord-analysis"), agent: true)
    for mark in ["stays-awake", "starred"] {
      XCTAssertTrue(
        eventually { self.app.descendants(matching: .any)[mark].exists },
        "\(size): the \(mark) mark is after the name")
    }
    XCTAssertTrue(
      eventually { self.app.descendants(matching: .any).matching(identifier: "mail-mark").count >= 2 },
      "\(size): both envelopes show")
    attach("\(size)-coord-rows")
  }

  /// An inactive agent's row resumes it and pushes its agent's screen, as a running agent's
  /// row does (083040: its reminders are there, not under its row); Conversation opens the
  /// transcript.
  func testAnInactiveAgentsRowResumesIt() {
    launch()
    pickView("All agents")
    let idea = row("old-idea")
    reveal(idea)
    idea.tap()
    waitFor(conversationRow)
    conversationRow.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
  }

  /// The three filters switch what fx-isoscope lists: All files its folders and its inactive
  /// old-idea, All agents old-idea but no folders, Active agents neither.
  func testTheThreeFiltersSwitchWhatAMicrospaceLists() {
    launch()
    let folders = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'browse-folder:scopes/fx-isoscope:'"))
    pickView("All files")
    reveal(folders.firstMatch)
    attach("1-all-files")
    pickView("All agents")
    reveal(row("old-idea"))
    XCTAssertTrue(eventually { folders.count == 0 }, "All agents lists no folders")
    attach("2-all-agents")
    pickView("Active agents")
    waitForGone(row("old-idea"))
    reveal(row("Phone notifications"))
    XCTAssertEqual(folders.count, 0, "Active agents lists no folders")
    attach("3-active-agents")
  }

  /// A pushed folder screen's Filter menu (`level-filter`) offers the same four filters.
  func testAPushedScreensFilterMenuOffersTheFourFilters() {
    launch()
    pickView("All files")
    let docs = app.buttons["browse-folder:tools/fx-microharness:docs"]
    reveal(docs)
    docs.tap()
    waitFor(app.navigationBars["docs"])
    let menu = app.buttons["level-filter"].firstMatch
    waitFor(menu)
    menu.tap()
    for title in Self.viewLevels {
      waitFor(app.buttons[title].firstMatch)
    }
    XCTAssertFalse(app.buttons["Selected"].exists, "Selected has left the phone")
    attach("level-filter")
  }

  /// The Filter menu holds Show Idle Agents (154511), and no Sleep Idle Agents is left in it.
  func testTheFilterMenuHasShowIdleAgents() {
    launch()
    let menu = filterMenu
    waitFor(menu)
    menu.tap()
    let toggle = app.buttons["show-idle-agents"].firstMatch
    waitFor(toggle)
    XCTAssertEqual(toggle.label, "Show Idle Agents")
    XCTAssertFalse(app.buttons["Sleep Idle Agents"].exists)
    attach("show-idle-agents")
  }

  /// Active hides an idle agent, then lists it once Show Idle Agents is on (154511). It is
  /// "coord-code" of the marks demo: idle, with no reminder, shell or mail to keep it listed
  /// ("Release notes" has a reminder, so Active lists it whatever its state).
  func testActiveHidesAnIdleAgentUntilShowIdleAgentsIsOn() {
    launch("marks", fresh: true)
    pickView("Active agents", showingIdle: false)
    // Shown first, so the row is known to be reachable: the list is lazy, and a row below
    // the fold doesn't exist yet, which would pass the hidden check for the wrong reason.
    setShowIdleAgents(true)
    reveal(row("coord-code"))
    setShowIdleAgents(false)
    // Hidden anywhere in the list: look at the top, then at each screen down to the end.
    let list = app.collectionViews.firstMatch
    for _ in 0..<4 { scrollUp(list) }
    for screen in 0..<6 {
      XCTAssertFalse(row("coord-code").exists, "an idle agent is hidden (screen \(screen))")
      scrollDown(list)
    }
    setShowIdleAgents(true)
    reveal(row("coord-code"))
  }

  /// Inside a group every row is one item of its level, flush (083040: "no expanding,
  /// contracting or indenting"): at All files, fx-isoscope's README.md starts where its docs
  /// folder does, not a column in as if it were the folder's child. A row is one accessibility
  /// element as wide as its cell, so its first ink is found by its pixels. The agent rows'
  /// leading edge is fix/flush-rows' test (isos/engineer).
  func testAFilesRowIsFlushWithAFoldersRow() throws {
    launch("file-agent")
    pickView("All files")
    let docs = app.buttons["browse-folder:scopes/fx-isoscope:docs"]
    let readme = app.buttons["browse-file:scopes/fx-isoscope:README.md"]
    reveal(docs)
    reveal(readme)
    attach("flush-rows")
    var folderInk: CGFloat?
    var fileInk: CGFloat?
    _ = eventually(3) {
      folderInk = Self.leadingInk(docs)
      fileInk = Self.leadingInk(readme)
      return folderInk != nil && fileInk != nil
    }
    let folder = try XCTUnwrap(folderInk, "no ink in the folder's row")
    let file = try XCTUnwrap(fileInk, "no ink in the file's row")
    // The two icons differ in width; an indent would be a whole icon column (28 points).
    XCTAssertLessThan(abs(file - folder), 10, "the file's row starts at the folder's")
  }

  /// Agents line up with folders (083040): at All files, fx-isoscope's running agent
  /// (attached to README.md, named for it) and its inactive old-idea start where its docs folder does,
  /// not a column (28 points) in.
  func testAgentRowsAreFlushWithAFoldersRow() throws {
    launch("file-agent")
    pickView("All files")
    let docs = app.buttons["browse-folder:scopes/fx-isoscope:docs"]
    let agent = row("README.md, attached to README.md")
    let inactive = row("old-idea")
    reveal(docs)
    let folder = try XCTUnwrap(ink(docs), "no ink in the folder's row")
    for (name, element) in [("README.md's agent", agent), ("old-idea", inactive)] {
      reveal(element)
      let start = try XCTUnwrap(ink(element), "no ink in \(name)'s row")
      XCTAssertLessThan(abs(start - folder), 10, "\(name)'s row starts at the folder's")
    }
    attach("flush-agents")
  }

  /// `leadingInk` once the row is drawn.
  private func ink(_ element: XCUIElement) -> CGFloat? {
    var found: CGFloat?
    _ = eventually(3) {
      found = Self.leadingInk(element)
      return found != nil
    }
    return found
  }

  /// The screen x of the leftmost strong ink (an icon, text) in the middle band of the
  /// element's rows of pixels, against its own background; nil for none.
  static func leadingInk(_ element: XCUIElement) -> CGFloat? {
    let frame = element.frame
    guard let image = element.screenshot().image.cgImage, frame.width > 0 else { return nil }
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn, height > 4 else { return nil }
    // The cell's own colour, at its middle row, just inside its right-hand third's start.
    let middle = height / 2
    let probe = (middle * width + width * 2 / 3) * 4
    let background = (Int(pixels[probe]), Int(pixels[probe + 1]), Int(pixels[probe + 2]))
    for x in 0..<width {
      for y in (height * 3 / 10)..<(height * 7 / 10) {
        let at = (y * width + x) * 4
        let distance =
          abs(Int(pixels[at]) - background.0) + abs(Int(pixels[at + 1]) - background.1)
          + abs(Int(pixels[at + 2]) - background.2)
        if distance > 150 {
          return frame.minX + CGFloat(x) * frame.width / CGFloat(width)
        }
      }
    }
    return nil
  }
}
