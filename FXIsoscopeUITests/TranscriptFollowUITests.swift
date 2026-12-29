import XCTest

/// Following or held, with MICA's output arriving all the time (`FX_DEMO=streaming`: an
/// output line every 0.5 s under the UI tests): arch's rule of 9 Nov. At the bottom it follows,
/// with no capsule; scrolling up holds it, with one capsule; reaching the bottom again by
/// any means (a drag, a fling into the bounce, the capsule, the user's own answer) follows at
/// once, with no capsule left and nothing more to tap. An approval that opens, or is open
/// when the screen opens, follows too, so its call is in view (arch's 144031).
@MainActor
final class TranscriptFollowUITests: DemoUITestCase {
  private var capsule: XCUIElement { app.buttons["jump-to-latest"] }
  private var messageField: XCUIElement { app.descendants(matching: .any)["message-field"] }

  /// The demo's line that has MICA ask, a few seconds later, to run this command
  /// (`DemoHarness.askLaterLine`, `askLaterCommand`).
  private static let askLaterLine = "Push when ready"
  private static let askLaterCommand = "git push origin release-1.15"

  /// The transcript's scroll view, not the ask's own (identifier "ask").
  private var scroll: XCUIElement {
    app.scrollViews.matching(NSPredicate(format: "identifier != 'ask'")).firstMatch
  }

  /// The streamed entries (every row is built under the UI tests, so also those off screen).
  private var outputs: XCUIElementQuery {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Output '"))
  }

  /// The entries the capsule counts as arrived since he held (the capsule's own count: the
  /// tree holds them too, but asking it for each costs the app its following).
  private var newWhileHeld: Int { Int(capsule.label.filter(\.isNumber)) ?? 0 }

  /// The highest-numbered streamed entry in the tree now, and whether it is on screen: wholly in
  /// the window, above the message field. From one snapshot of the whole tree: under the UI
  /// tests every row is built (a plain stack), so asking for each element in turn took seconds
  /// of the app's main thread, and the screen stopped following while the test looked.
  private func newestEntry() -> (label: String, frame: CGRect, onScreen: Bool)? {
    guard let root = try? app.snapshot() else { return nil }
    var best: (number: Int, label: String, frame: CGRect)?
    var fieldTop = root.frame.maxY
    var pending: [any XCUIElementSnapshot] = [root]
    while let element = pending.popLast() {
      pending.append(contentsOf: element.children)
      fieldTop = Self.bottomEdge(fieldTop, element)
      guard element.elementType == .staticText, element.label.hasPrefix("Output ") else { continue }
      let number = Int(element.label.dropFirst("Output ".count).prefix(while: \.isNumber)) ?? 0
      if best == nil || number > best!.number { best = (number, element.label, element.frame) }
    }
    guard let best else { return nil }
    let inside = best.frame.minY >= root.frame.minY && best.frame.maxY <= fieldTop
    return (best.label, best.frame, inside)
  }

  /// The lowest line the transcript's rows can be seen above: the message field's top, or, while
  /// an approval is open (it replaces the field), the top of the approval card: its heading,
  /// "... needs your approval to run outside the sandbox".
  private static func bottomEdge(_ edge: CGFloat, _ element: any XCUIElementSnapshot) -> CGFloat {
    switch element.identifier {
    case "message-field": min(edge, element.frame.minY)
    default:
      element.elementType == .staticText && element.label.contains("needs your approval")
        ? min(edge, element.frame.minY) : edge
    }
  }

  private var newestLabel: String? { newestEntry()?.label }

  private func newestIsOnScreen() -> Bool { newestEntry()?.onScreen ?? false }

  /// The label of the first entry (an earlier one or a streamed one) wholly on screen, above
  /// the message field, and within `band` of the window's height when given: from one snapshot.
  private func entryOnScreen(band: ClosedRange<CGFloat>? = nil) -> String? {
    guard let root = try? app.snapshot() else { return nil }
    var fieldTop = root.frame.maxY
    var found: [(label: String, frame: CGRect)] = []
    var pending: [any XCUIElementSnapshot] = [root]
    while let element = pending.popLast() {
      pending.append(contentsOf: element.children)
      fieldTop = Self.bottomEdge(fieldTop, element)
      guard element.elementType == .staticText,
        element.label.contains("Earlier") || element.label.hasPrefix("Output ")
      else { continue }
      found.append((element.label, element.frame))
    }
    let height = root.frame.height
    return found.sorted { $0.frame.minY < $1.frame.minY }.first { entry in
      let inBand = band.map { $0.contains(entry.frame.midY / height) } ?? true
      return entry.frame.minY >= root.frame.minY && entry.frame.maxY <= fieldTop && inBand
    }?.label
  }

  /// Where the newest entry is, for a failure's message.
  private var newestWhere: String {
    newestEntry().map { "'\($0.label)' at \($0.frame)" } ?? "no entry"
  }

  private func openStreaming() {
    launch("streaming")
    open("Release notes")
    waitFor(app.descendants(matching: .any)["transcript"])
    waitFor(element(app.staticTexts, containing: "Output "))
  }

  /// The streaming agent's approval, open from the start, answered: MICA is at its prompt.
  private func answerTheOpenApproval() {
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    waitFor(element(app.staticTexts, containing: "Pushed v1.15.0."))
    waitFor(messageField)
  }

  /// The user scrolls back to read: the view holds, and one capsule shows.
  private func holdIt(file: StaticString = #filePath, line: UInt = #line) {
    for _ in 0..<6 where !capsule.exists { scroll.swipeDown() }
    XCTAssertTrue(eventually(2) { capsule.exists }, "scrolling up holds", file: file, line: line)
  }

  /// Following: no capsule, and output that arrives later is on screen, over a few polls.
  private func assertFollowing(
    _ how: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      eventually(3) { !capsule.exists }, "\(how): the capsule clears (newest: \(newestWhere))", file: file, line: line)
    for poll in 1...3 {
      let label = newestLabel
      _ = eventually(4) { newestLabel != nil && newestLabel != label }
      // Under the UI tests every row is built (a plain stack), so a new entry is in the tree
      // the moment it exists, a beat before the follow scrolls to it: give it that beat.
      XCTAssertTrue(
        eventually(3) { newestIsOnScreen() },
        "\(how): new output followed (poll \(poll)): \(newestWhere), capsule \(capsule.exists)",
        file: file, line: line)
      XCTAssertFalse(capsule.exists, "\(how): no capsule comes back", file: file, line: line)
    }
  }

  /// The user's 15 Nov complaint: a tap that just misses the back button lands on the status
  /// bar, and iOS scrolled the transcript to the top. It stays where it was.
  func testATapOnTheStatusBarDoesNotScrollToTheTop() throws {
    openStreaming()
    // The status line's usage part arrives just after the screen opens and takes a line of
    // height; the transcript is sent back to its end a moment later (175623), so wait for it.
    // The new look's rows are taller too, so the first scroll to the end lands a moment later.
    XCTAssertTrue(eventually(4) { newestIsOnScreen() }, "following at the end first")
    // The status bar is no element in the tree: tap where it is, at the screen's top.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 12))
      .tap()
    for poll in 1...3 {
      _ = eventually(1) { false }
      XCTAssertTrue(
        eventually(3) { newestIsOnScreen() },
        "the end stayed on screen (poll \(poll)): \(newestWhere), capsule \(capsule.exists)")
      XCTAssertFalse(capsule.exists, "still following")
    }
  }

  /// An inactive agent, resumed: its history (longer than the screen, the demo's) arrives
  /// after the screen appears, and it opens at its end with no scroll, following
  /// (arch backlog 20261127122340: it opened with the latest line near the top).
  func testAResumedAgentOpensAtItsEnd() {
    launch()
    pickView("All agents")
    open("old-idea")
    waitFor(app.descendants(matching: .any)["transcript"])
    let latest = element(app.staticTexts, containing: "where old-idea stood")
    waitFor(latest)
    XCTAssertTrue(eventually(3) { onScreen(latest) }, "the latest line is on screen")
    XCTAssertFalse(
      onScreen(element(app.staticTexts, containing: "Earlier question 1 ")),
      "the start is scrolled off, above")
    XCTAssertFalse(capsule.exists, "following, not held")
  }

  /// A running agent opens at its end too.
  func testARunningAgentOpensAtItsEnd() {
    openStreaming()
    XCTAssertTrue(eventually(3) { newestIsOnScreen() }, "the newest output is on screen: \(newestWhere)")
    XCTAssertFalse(capsule.exists, "following, not held")
  }

  func testScrollingUpHoldsWhileOutputArrives() throws {
    openStreaming()
    holdIt()
    // Where one swipe lands depends on the rows' heights: an earlier entry or a streamed one, in the
    // middle of the screen, clear of the bar above and the approval card below (isHittable).
    let label = try XCTUnwrap(entryOnScreen(band: 0.25...0.75), "an earlier entry is on screen")
    let arrived = newWhileHeld
    XCTAssertTrue(eventually(5) { newWhileHeld >= arrived + 2 }, "a couple of polls' output below")
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch.isHittable,
      "the view stayed put")
    XCTAssertTrue(capsule.label.contains("new"), "the capsule counts what arrived")
  }

  /// The user's 15 Nov complaint ("jumping around"): a small scroll up, with a reply
  /// streaming, tool cards and replies landing below every half second, holds, and what he
  /// was reading doesn't move by a point however long it goes on.
  func testASmallScrollUpStaysPutWhileEverythingArrivesBelow() throws {
    openStreaming()
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertTrue(eventually(2) { capsule.exists }, "even a small scroll up holds")

    let label = try XCTUnwrap(entryOnScreen(band: 0.25...0.75), "an output line is on screen")
    func top() -> CGFloat? {
      try? element(app.staticTexts, containing: label).snapshot().frame.minY
    }
    let placed = try XCTUnwrap(top(), "its place")
    let arrived = newWhileHeld
    XCTAssertTrue(eventually(8) { newWhileHeld >= arrived + 4 }, "output keeps arriving below")
    let now = try XCTUnwrap(top(), "it is still there")
    XCTAssertEqual(now, placed, accuracy: 1, "the line he was reading didn't move")
    XCTAssertTrue(capsule.exists, "still held")
  }

  /// Scroll position memory (arch's 112332): read up, go back, open it again, and the
  /// transcript is where it was, held, with the capsule; not at the end.
  func testAHeldTranscriptReopensWhereItWasLeft() throws {
    openStreaming()
    // No approval open: one would take the screen to its end (the test below).
    answerTheOpenApproval()
    holdIt()
    // One in the middle of the screen: the place is kept to the top entry's row group, not
    // the points into it, so one at the top edge came back a few points higher, under the
    // status bar (regression run 071628: 'Output 1' at y 37, then 28).
    let label = try XCTUnwrap(
      entryOnScreen(band: 0.25...0.75), "an entry is in the middle of the screen")
    // Where it was and is, in the failure's words.
    let was =
      (try? app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
        .snapshot().frame).map { "\($0)" } ?? "unknown"
    app.navigationBars.buttons.element(boundBy: 0).tap()
    open("Release notes")
    waitFor(scroll)
    XCTAssertTrue(eventually(3) { capsule.exists }, "it reopens held")
    // That one alone: "Output 1" is in "Output 12" too.
    let again = app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    XCTAssertTrue(
      eventually(3) { onScreen(again) },
      "the entry being read is on screen again: '\(label)' was at \(was), is at "
        + ((try? again.snapshot().frame).map { "\($0)" } ?? "nowhere")
        + " in a window of \(app.windows.firstMatch.frame)")
  }

  /// Reopened while its approval is open: the screen goes to the end and follows, the place
  /// it was left at given up, so the call is in view above the card (arch's 144031).
  func testAHeldTranscriptReopensAtItsOpenApproval() {
    openStreaming()
    waitFor(app.buttons["Approve"])
    holdIt()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    open("Release notes")
    waitFor(scroll)
    waitFor(app.buttons["Approve"])
    assertFollowing("reopened with its approval open")
  }

  /// An approval that opens while the user reads up: the view goes to the end and follows, its
  /// call's row just above the card (arch's 144031).
  func testAnApprovalOpeningWhileScrolledUpShowsItsCall() throws {
    openStreaming()
    answerTheOpenApproval()
    messageField.tap()
    messageField.typeText(Self.askLaterLine)
    app.buttons["Send"].tap()
    // The keyboard stays up after the send, over the scroll view's middle (where `holdIt`
    // swipes): drag on the transcript above it instead.
    for _ in 0..<6 where !capsule.exists {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
    }
    XCTAssertTrue(eventually(2) { capsule.exists }, "scrolling up holds")
    XCTAssertFalse(app.buttons["Approve"].exists, "held before the approval opens")
    waitFor(app.buttons["Approve"])
    // The call's row, by its command: any element but the card's own copy (`ask-text`).
    let call = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND identifier != 'ask-text'", Self.askLaterCommand)
    ).firstMatch
    if !call.waitForExistence(timeout: 3) { print("HIERARCHY:\n\(app.debugDescription)") }
    XCTAssertTrue(eventually(3) { onScreen(call) }, "the call's row is on screen")
    let row = try XCTUnwrap(try? call.snapshot().frame, "the call's row")
    let card = try XCTUnwrap(try? app.buttons["Approve"].snapshot().frame, "the card")
    XCTAssertLessThanOrEqual(row.maxY, card.minY, "the call is above the card")
    XCTAssertFalse(capsule.exists, "following, not held")
  }

  func testDraggingBackToTheBottomFollows() {
    // Each drag takes 4 s or more on GitHub's 3-CPU runner (the app is found again after
    // every gesture), so 30 of them outlast the default 2 minutes (they took 171 s once, and
    // 3 minutes of them still left the capsule up in run 52404059020): ask for 7, and stop
    // dragging at 6 so a miss is the assertion below, not a hung test (020350). Run times on
    // the lane runners: 143 s (failed), 369 s (passed), 376 s (failed at the give-up): ask
    // for 11 and stop dragging at 10 (022414).
    executionTimeAllowance = 660
    let giveUp = Date().addingTimeInterval(600)
    openStreaming()
    holdIt()
    // Slow drags up, each past the bottom once there: the overscroll and its bounce back.
    // A streamed entry is a tall cell in the new look (about 50 pt, one every 0.5 s: 100 pt
    // a second of new height), so a drag at the `.slow` speed gains nothing on the end. Still
    // slow to the bounce, but faster than what arrives.
    for _ in 0..<80 where capsule.exists && Date() < giveUp {
      // From the middle (below 0.8 the drag started on the capsule or the message field and
      // scrolled nothing: 'Output 160' at y 12718 on db0dc162), up almost to the top edge:
      // each drag gains more than the new height streamed in while it ran.
      let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
      start.press(
        forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 800),
        thenHoldForDuration: 0.2)
    }
    assertFollowing("a drag to the bottom")
  }

  func testAFlingIntoTheBounceFollows() {
    // Up to 30 flings, each seconds long on GitHub's 3-CPU runner (see the drag test).
    executionTimeAllowance = 240
    let giveUp = Date().addingTimeInterval(180)
    openStreaming()
    holdIt()
    for _ in 0..<30 where capsule.exists && Date() < giveUp { scroll.swipeUp(velocity: .fast) }
    assertFollowing("a fling past the bottom")
  }

  func testOneTapOfTheCapsuleFollows() {
    openStreaming()
    holdIt()
    // Output arrives while held: the capsule counts it.
    XCTAssertTrue(eventually(5) { capsule.label.contains("new") }, "the capsule counts it")
    capsule.tap()
    assertFollowing("one tap of the capsule")
  }

  func testTheUsersOwnAnswerFollows() {
    openStreaming()
    holdIt()
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    waitFor(element(app.staticTexts, containing: "Pushed v1.15.0."))
    assertFollowing("an approval")
  }
}
