import XCTest

/// A window's list: its filter bar (Active agents, All agents, All files), folders as
/// sections and
/// microspaces as group rows that fold, resuming an inactive conversation, starting a new
/// session in a microspace, and the usage gauge under the view picker. What each view
/// lists (the rows, the folders' headings and joins, the mail marks, the editors) is the
/// unit tests' (`HarnessConversationsTests`, `HarnessRowLayoutTests`, `MailRecipientTests`,
/// `NoRootRowTests`, `FileSessionTests`); these are the wiring.
@MainActor
final class WindowListUITests: DemoUITestCase {
  /// The closed-file test walks the whole file tree with `reveal` and passed in 29 s alone,
  /// but hit the run's 2-minute allowance on a loaded Mac (regression round 2): 5 minutes.
  override func setUp() async throws {
    try await super.setUp()
    if name.contains("testAClosedFileTheTreeLists") { executionTimeAllowance = 300 }
  }

  /// The Filter menu (item 144916, after harmonise isos-4 and 070313): the phone's four
  /// filters in the toolbar menu, in scopekit's order, opening at All files; a tap on an item
  /// moves it to that filter, down or up. Selected has left the phone, and there is no pill.
  func testTheFilterMenuHasThePhonesFourFilters() {
    launch()
    waitFor(windowBar)
    XCTAssertFalse(app.segmentedControls["view-mode"].exists, "the filter pill is gone")
    filterMenu.tap()
    for title in Self.viewLevels { waitFor(app.buttons[title].firstMatch) }
    let order = Self.viewLevels.map { app.buttons[$0].firstMatch.frame.minY }
    XCTAssertEqual(order, order.sorted(), "in the order Needs attention, Active, All agents, All files")
    app.buttons["All files"].firstMatch.tap()  // picking the current filter closes the menu
    XCTAssertTrue(eventually { self.isOnView("All files") }, "the phone opens at All files")
    pickView("Needs attention")
    pickView("Active agents")
    pickView("All agents")
    pickView("All files")
  }

  /// The window colour (backlog 20261124013616): fx-agents's demo `hello` gives navy, so the
  /// band behind its filter bar says the colour, under the plain large title (091655: no
  /// swatch in the title, as Files); fx-research has none, and says none.
  func testAWindowWithAColorSaysItInItsTitle() {
    launch()
    XCTAssertTrue(hasLargeTitle("fx-agents"), "the plain title")
    let band = app.descendants(matching: .any)["window-color-band"]
    waitFor(band)
    XCTAssertEqual(band.value as? String, "navy window colour")
    showSwitcher()
    pickWindow("fx-research")
    XCTAssertTrue(hasLargeTitle("fx-research"), "the plain title")
    XCTAssertTrue(
      eventually { (band.value as? String ?? "").isEmpty }, "no colour, none said")
  }

  /// The window colour below the macrospace screen too (arch backlog 20261127085620): an
  /// agent's screen has the navy band as its bar, and the switcher's fx-agents card a navy
  /// strip, where fx-research's (no colour) has none. On the iPad the agent is the detail
  /// pane's, with the same bar.
  func testTheWindowColorShowsOnTheScreensBelowAndInTheSwitcher() {
    launch()
    openAgent("Release notes")
    let bar = app.navigationBars.matching(NSPredicate(format: "identifier != 'fx-agents'"))
      .firstMatch
    waitFor(bar)
    XCTAssertTrue(
      eventually { Self.navyPixels(bar.screenshot().image) > 200 }, "the agent's bar is navy")
    showSwitcher()
    let colored = element(app.buttons, containing: "navy window colour")
    waitFor(colored)
    XCTAssertGreaterThan(Self.navyPixels(colored.screenshot().image), 200, "a navy strip")
    let plain = element(app.buttons, containing: "fx-research")
    waitFor(plain)
    XCTAssertLessThan(Self.navyPixels(plain.screenshot().image), 20, "no colour, no strip")
  }

  /// Pixels of the demo's navy band, light (#867DB5) or dark (#332866), give or take a
  /// little; not the accent's blue (the back button, the current card's border).
  private static func navyPixels(_ image: UIImage) -> Int {
    countPixels(image) { pixel, _ in
      [(134, 125, 181), (51, 40, 102)].contains { r, g, b in
        abs(Int(pixel.r) - r) <= 14 && abs(Int(pixel.g) - g) <= 14 && abs(Int(pixel.b) - b) <= 14
      }
    }
  }

  /// All Agents lists every session and saved conversation: the running one and the inactive
  /// one. The attached agents' child rows push old-idea below the fold, so it scrolls to it,
  /// after checking the running one near the top.
  func testAllAgentsListsTheSessionsAndTheSavedConversations() {
    launch()
    pickView("All agents")
    waitFor(row("Phone notifications"))
    reveal(row("old-idea"))
  }

  /// All Files' list is long: the Pacer row and the usage gauge above it push old-idea below
  /// the fold, where a lazy list hasn't made its row yet, so the tests scroll to it.
  func testAllFilesShowsTheInactiveOnesAndActiveHidesThem() {
    launch()
    reveal(row("old-idea"))
    pickView("Active agents")
    waitForGone(row("old-idea"))
    XCTAssertTrue(row("Phone notifications").exists, "a running session stays")
    pickView("All files")
    reveal(row("old-idea"))
  }

  /// Active's footer, "N inactive agents hidden", is a tap to All Agents, where they are, and
  /// the list scrolls to the first one shown (isos-6b): the footer sits above the services
  /// groups (item 230657), so they would otherwise be off the top of the screen.
  func testTheHiddenLineShowsTheInactiveLevel() {
    launch()
    pickView("Active agents")
    waitForGone(row("old-idea"))
    let hidden = app.buttons["inactive-hidden"]
    reveal(hidden)
    XCTAssertTrue(hidden.label.contains("hidden"), hidden.label)
    hidden.tap()
    XCTAssertTrue(
      eventually { self.isOnView("All agents") },
      "the bar is on All agents")
    // No scrolling of the test's own: the tap brings the shown agent into view.
    let shown = row("old-idea")
    XCTAssertTrue(eventually { self.onScreen(shown) }, "the newly shown agent is on screen")
  }

  /// The selection survives a tab change: the iPad keeps the row highlighted; the phone
  /// scrolls the list to keep the opened session's row (or its microspace's) in view.
  func testTheSelectionSurvivesATabChange() {
    launch()
    openAgent("Release notes")
    if UIDevice.current.userInterfaceIdiom != .pad {
      backToWindow()  // past the agent's screen (item 070313)
      waitFor(app.navigationBars["fx-agents"])
    }
    pickView("All agents")
    reveal(row("Release notes"))
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(row("Release notes").isSelected, "highlighted in All Agents")
    } else {
      XCTAssertTrue(eventually { onScreen(row("Release notes")) }, "kept in view")
    }
    pickView("All files")
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(row("Release notes").isSelected, "highlighted in All Files")
    }
    // On the phone the agent sits in its folder's level (docs) in the file views, a level down:
    // the hub has no row of it to keep in view there (item 145158), so "kept in view" is
    // checked in All agents, which lists it on the hub, after the tab changes.
    pickView("Active agents")
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(row("Release notes").isSelected, "and back in Active")
    } else {
      pickView("All agents")
      XCTAssertTrue(eventually { onScreen(row("Release notes")) }, "still there in All Agents")
    }
  }

  /// Rename… on an inactive conversation (the demo hub offers `rename-conversation`): the
  /// field starts with its name, a name with no letter or digit can't be sent, and the row
  /// comes back under its new name.
  func testRenamingAnInactiveConversationRenamesItsRow() {
    launch()
    reveal(row("old-idea"))
    row("old-idea").press(forDuration: 1.2)
    let item = app.buttons["Rename…"].firstMatch
    waitFor(item)
    item.tap()
    let field = renameField()
    XCTAssertEqual(field.value as? String, "old-idea", "the field starts with its name")
    let send = app.alerts.buttons["Rename"]
    replaceText(in: field, with: "-- !")
    XCTAssertFalse(send.isEnabled, "a name with no letter or digit")
    replaceText(in: field, with: "New idea")
    XCTAssertTrue(send.isEnabled)
    send.tap()
    reveal(row("new-idea"))
    waitForGone(row("old-idea"))
  }

  /// Rename… on a running agent: pending until its next prompt, said under the list; its
  /// row retitles as MICA announces it, and stays the opened session's.
  func testRenamingARunningAgentKeepsItsRow() {
    launch()
    openAgent("Release notes")
    if UIDevice.current.userInterfaceIdiom != .pad {
      backToWindow()  // past the agent's screen (item 070313)
      waitFor(app.navigationBars["fx-agents"])
    }
    reveal(row("Release notes"))
    row("Release notes").press(forDuration: 1.2)
    let item = app.buttons["Rename…"].firstMatch
    waitFor(item)
    item.tap()
    let field = renameField()
    replaceText(in: field, with: "Changelog")
    app.alerts.buttons["Rename"].tap()
    waitFor(app.descendants(matching: .any)["rename-notice"].firstMatch)
    waitFor(row("changelog"))
    XCTAssertFalse(row("Release notes").exists)
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(row("changelog").isSelected, "still highlighted")
    }
    openAgent("changelog")  // the same session, under its new name
  }

  /// A name the microspace already has: the hub refuses, and the alert comes back with its
  /// text and the name as typed.
  func testARefusedRenameAsksAgain() {
    launch()
    reveal(row("old-idea"))
    row("old-idea").press(forDuration: 1.2)
    let item = app.buttons["Rename…"].firstMatch
    waitFor(item)
    item.tap()
    let field = renameField()
    replaceText(in: field, with: "Phone notifications")
    app.alerts.buttons["Rename"].tap()
    let refusal = app.alerts.staticTexts.containing(
      NSPredicate(format: "label CONTAINS %@", "Another conversation here is called")
    ).firstMatch
    waitFor(refusal)
    XCTAssertEqual(renameField().value as? String, "Phone notifications")
    app.alerts.buttons["Cancel"].tap()
    XCTAssertTrue(row("old-idea").exists, "not renamed")
  }

  /// Archive in an inactive agent's menu (item 042951; the demo hub offers
  /// `archive-conversation`): no asking first, and the row goes.
  func testArchivingAnInactiveAgentRemovesItsRow() {
    launch()
    reveal(row("old-idea"))
    row("old-idea").press(forDuration: 1.2)
    let item = app.buttons["Archive"].firstMatch
    waitFor(item)
    XCTAssertTrue(item.isEnabled)
    item.tap()
    waitForGone(row("old-idea"))
    XCTAssertFalse(app.alerts.firstMatch.exists, "no question, and no refusal")
  }

  /// An agent a MICA outside the harness holds is running, so its menu leaves Archive out
  /// (231939: a row's menu lists only what can act now).
  func testArchiveIsLeftOutForAnAgentRunningElsewhere() {
    launch()
    reveal(row("sandbox-review"))
    row("sandbox-review").press(forDuration: 1.2)
    waitFor(app.buttons["Move to Bin"].firstMatch)
    XCTAssertFalse(app.buttons["Archive"].exists)
  }

  /// The Rename alert's field: SwiftUI doesn't carry an identifier into an alert's text
  /// field, so it is found as the alert's one field.
  private func renameField() -> XCUIElement {
    let alert = app.alerts.firstMatch
    waitFor(alert)
    let field = alert.textFields.firstMatch
    waitFor(field)
    return field
  }

  private func replaceText(in field: XCUIElement, with text: String) {
    field.tap()
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text)
  }

  /// A terminal has no row of its own (it is reached through its folder session).
  func testATerminalHasNoRowOfItsOwn() {
    launch()
    waitFor(row("Phone notifications"))
    XCTAssertFalse(row("fx-isoscope, terminal").exists)
  }

  /// The top of the macrospace screen as one structure (034711, as Files has it): the title is
  /// large at rest, collapses into the toolbar as the list scrolls up, and is large again when
  /// the list is pulled back down. The filter bar stays under the toolbar throughout. A
  /// screenshot of the bar at rest and collapsed.
  func testTheLargeTitleCollapsesOnScrollUpAndReturnsOnPullDown() {
    launch()
    waitFor(windowBar)
    XCTAssertTrue(hasLargeTitle("fx-agents"), "large at rest")
    attach("0-rest")
    let list = app.collectionViews.firstMatch
    let button = app.navigationBars["fx-agents"].buttons.firstMatch
    let isLarge = { self.largeTitleText("fx-agents", below: button) != nil }
    for _ in 0..<4 where isLarge() { scrollDown(list) }
    XCTAssertTrue(eventually { !isLarge() }, "collapsed into the toolbar once the list has scrolled up")
    attach("1-collapsed")
    let barFrame = (try? windowBar.snapshot().frame).map { "\($0)" } ?? "none"
    let windowFrame = (try? app.windows.firstMatch.snapshot().frame).map { "\($0)" } ?? "none"
    // Collapsed with the window colour filled in, XCUITest reports the bar not hittable
    // although it is drawn in place (the shot), so: its frame is in the window and below the
    // toolbar, and a tap on a segment (All agents) takes.
    let toolbarBottom = app.navigationBars["fx-agents"].frame.maxY
    XCTAssertTrue(
      eventually {
        let frame = self.windowBar.frame
        let window = self.app.windows.firstMatch.frame
        return !frame.isEmpty && window.contains(frame) && frame.minY >= toolbarBottom - 1
      },
      "the usage strip stays under the toolbar (bar \(barFrame), toolbar bottom \(toolbarBottom), window \(windowFrame))")
    pickView(Self.allAgents)
    for _ in 0..<6 where !isLarge() { scrollUp(list) }
    XCTAssertTrue(eventually { isLarge() }, "large again when the list is pulled back down")
    XCTAssertTrue(eventually { self.onScreen(self.windowBar) }, "the usage strip is still there")
    attach("2-back")
  }

  /// 145432: scrolling slowly through the collapse point, a few points at a time, the large
  /// title collapses once going up and returns once coming down: no back-and-forth.
  func testTheLargeTitleChangesOnceEachWayInSmallScrollSteps() {
    launch()
    waitFor(windowBar)
    let list = app.collectionViews.firstMatch
    let button = app.navigationBars["fx-agents"].buttons.firstMatch
    let isLarge = { self.largeTitleText("fx-agents", below: button) != nil }
    XCTAssertTrue(eventually { isLarge() }, "large at rest")
    func step(_ points: CGFloat) {
      let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      let to = from.withOffset(CGVector(dx: 0, dy: -points))
      from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    func changes(_ points: CGFloat, steps: Int) -> Int {
      var changes = 0
      var was = isLarge()
      for _ in 0..<steps {
        step(points)
        let now = isLarge()
        if now != was { changes += 1 }
        was = now
      }
      return changes
    }
    let up = changes(12, steps: 8)
    XCTAssertEqual(up, 1, "the title collapsed once going up")
    let down = changes(-12, steps: 8)
    XCTAssertEqual(down, 1, "the title returned once coming down")
  }

  /// With no window colour (fx-research has none) and the system in light mode (the app stays
  /// dark; Info.plist's `UIUserInterfaceStyle`): the same top, large at rest and collapsed on
  /// scroll, with the filter bar under the toolbar. Screenshots of both (034711).
  func testTheTopWithNoWindowColourAndTheSystemLight() {
    let was = XCUIDevice.shared.appearance
    XCUIDevice.shared.appearance = .light
    if was != .unspecified, was != .light {
      addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = was }
    }
    launch()
    showSwitcher()
    pickWindow("fx-research")
    waitFor(windowBar)
    XCTAssertTrue(hasLargeTitle("fx-research"), "large at rest")
    attach("light-no-colour-0-rest")
    let list = app.collectionViews.firstMatch
    let button = app.navigationBars["fx-research"].buttons.firstMatch
    let isLarge = { self.largeTitleText("fx-research", below: button) != nil }
    for _ in 0..<4 where isLarge() { scrollDown(list) }
    // fx-research's list is short in the demo: it may not scroll far enough to collapse the
    // title, so the shot is of whatever the scroll reached, and only the bar is asserted.
    attach("light-no-colour-1-after-scroll")
    XCTAssertTrue(eventually { self.onScreen(self.windowBar) }, "the usage strip stays under the toolbar")
  }

  /// A pull down past the top (the rubber band) keeps the large title above the filter bar:
  /// the title never runs under it (034711: the review's gap in the test). The finger drags
  /// well past the top and holds; the title and the bar are read, and a screenshot taken,
  /// while it is held.
  func testAPullDownPastTheTopKeepsTheTitleAboveTheFilterBar() {
    launch()
    waitFor(windowBar)
    XCTAssertTrue(hasLargeTitle("fx-agents"), "large at rest")
    let list = app.collectionViews.firstMatch
    let button = app.navigationBars["fx-agents"].buttons.firstMatch
    let held = HeldReading()
    // Read mid-hold: the runner spins the main run loop while the drag is held.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
      MainActor.assumeIsolated {
        held.at = Date()
        held.title = self.largeTitleText("fx-agents", below: button)?.frame
        held.bar = self.windowBar.frame
        self.attach("pull-down-held")
      }
    }
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
    let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
    let began = Date()
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 5)
    let ended = Date()
    let readAt = held.at
    XCTAssertNotNil(readAt, "the reading was taken")
    if let readAt {
      XCTAssertLessThan(readAt, ended.addingTimeInterval(-1), "read while the drag was still held (began \(began), read \(readAt), ended \(ended))")
    }
    guard let title = held.title, let bar = held.bar else {
      return XCTFail("title \(String(describing: held.title)), bar \(String(describing: held.bar))")
    }
    XCTAssertLessThanOrEqual(title.maxY, bar.minY + 1, "the title (\(title)) is above the bar (\(bar))")
  }

  /// Drilling down a level at a time (items 145158 and 070313): a folder row pushes the
  /// folder's screen, an agent's row in it the agent's, each named by its large title below
  /// the back button with no trail (091655), and Back climbs them one by one. The macrospace
  /// screen's coloured name is its large title too, between the cog and the filter bar: no
  /// empty row between them (091655). A screenshot of each.
  func testDrillingDownTwoLevelsAndBack() {
    launch()
    pickView("All files")
    attach("0-top")
    XCTAssertTrue(hasLargeTitle("fx-agents"), "the macrospace's name below the cog")
    XCTAssertLessThan(
      windowBar.frame.minY - app.navigationBars["fx-agents"].frame.maxY, 30,
      "the usage strip just under the title")
    // Release notes sits in fx-microharness's docs (its cwd).
    let heading = byID("microspace:tools/fx-microharness")
    reveal(heading)
    attach("1-macrospace")
    let docs = app.buttons["browse-folder:tools/fx-microharness:docs"]
    reveal(docs)
    docs.tap()
    waitFor(app.navigationBars["docs"])
    XCTAssertTrue(hasLargeTitle("docs"), "the folder's name below the back button")
    XCTAssertTrue(hasNoTrail, "no breadcrumbs")
    attach("2-folder")
    let agent = row("Release notes")
    reveal(agent)
    agent.tap()
    waitFor(app.navigationBars["Release notes"])
    waitFor(conversationRow)
    XCTAssertTrue(hasLargeTitle("Release notes"), "the agent's name below the back button")
    attach("3-agent")
    app.navigationBars["Release notes"].buttons.firstMatch.tap()
    waitFor(app.navigationBars["docs"])
    app.navigationBars["docs"].buttons.firstMatch.tap()
    waitFor(heading)
  }

  private func attach(_ name: String) {
    // A PNG, so the shot can be read from the result bundle without the viewer.
    let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Omniservices and Macroservices (the isos harmonise design, isos-6; item 031111): plain
  /// section headings, a title with no icon, no roll-up and no fold; Macroservices then
  /// Omniservices, last in the list (item 230657), so scrolled to. A tap on one hides nothing.
  func testTheServicesHeadingsArePlainSectionHeadings() {
    launch()
    let top = byID("services-group:top")
    revealService(byID("providers-row"))
    waitFor(top)
    XCTAssertEqual(top.label.lowercased(), "omniservices", "the title alone: no state words")
    XCTAssertFalse(app.buttons["services-group:top"].exists, "a heading, not a fold button")
    // The demo's Macromail and Resuming have news, so they sit above the first microspace
    // (item 145158) and leave Macroservices with no row, and so no heading, down here.
    XCTAssertFalse(byID("services-group:macrospace").exists, "no rows left under it")
    XCTAssertLessThan(top.frame.minY, byID("pacer-row").frame.minY, "the rows under it")
    top.tap()
    XCTAssertTrue(byID("pacer-row").waitForExistence(timeout: 1), "no fold")
    XCTAssertTrue(byID("providers-row").exists)
  }

  /// With no news (fx-research: no mail held, nothing to resume), Macromail stays under its
  /// plain Macroservices heading, last in the list above Omniservices (item 145158's D4); a tap
  /// on the heading folds nothing.
  func testWithNoNewsMacromailStaysUnderMacroservices() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    let macrospace = byID("services-group:macrospace")
    let top = byID("services-group:top")
    revealService(byID("providers-row"))
    waitFor(macrospace)
    waitFor(top)
    XCTAssertEqual(macrospace.label.lowercased(), "macroservices", "the title alone")
    XCTAssertFalse(app.buttons["services-group:macrospace"].exists, "a heading, not a fold button")
    let mail = byID("macromail-row")
    waitFor(mail)
    XCTAssertLessThan(macrospace.frame.minY, mail.frame.minY, "Macromail under Macroservices")
    XCTAssertLessThan(mail.frame.minY, top.frame.minY, "Macroservices, then Omniservices")
    let papers = byID("microspace:papers")
    waitFor(papers)
    XCTAssertLessThan(papers.frame.minY, mail.frame.minY, "not raised above the microspaces")
    attach("no-news-services")
    macrospace.tap()
    XCTAssertTrue(mail.waitForExistence(timeout: 1), "no fold")
  }

  /// Show Services (the sidebar rows design): Window Options' checkmark item hides both
  /// Services groups and leaves the microspaces; again shows them.
  func testShowServicesHidesBothGroups() {
    launch()
    // The groups are last (item 230657): scroll to the end of the list.
    let top = byID("services-group:top")
    revealService(top)
    toggleShowServices()
    waitForGone(top)
    XCTAssertFalse(byID("services-group:macrospace").exists, "both groups go")
    XCTAssertFalse(byID("pacer-row").exists)
    XCTAssertFalse(byID("macromail-row").exists)
    // Off hides the services alone: the microspaces and agents' rows stay. The list builds
    // only the rows near the screen, so go back to the top, then scroll to them.
    let microspace = byID("microspace:scopes/fx-isoscope")
    let list = app.collectionViews.firstMatch
    for _ in 0..<12 where !microspace.exists { list.swipeDown() }
    waitFor(microspace)
    reveal(row("Publish hardening"))
    toggleShowServices()
    revealService(top)
  }

  private func toggleShowServices() {
    let options = app.buttons["Window Options"]
    waitFor(options)
    options.tap()
    let item = app.buttons["Show Services"].firstMatch
    waitFor(item)
    item.tap()
  }

  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// A microspace with one agent has its own row, the agent's beneath it: no joined row
  /// (031427, harmonise isos-1). Active, where the two once joined: the microspace row's
  /// menu has the joined row's microspace actions, and no Hide Agents (Active never folds).
  func testAMicrospaceWithOneAgentHasItsOwnRow() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    pickView("Active agents")
    let agent = row("Reading list")
    let microspace = byID("microspace:papers")
    waitFor(agent)
    waitFor(microspace)
    XCTAssertLessThan(microspace.frame.minY, agent.frame.minY, "the microspace's row comes first")
    agent.press(forDuration: 1.2)
    waitFor(app.buttons["Restart"].firstMatch)
    XCTAssertFalse(app.buttons["papers"].exists, "no microspace submenu on the agent's row")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()  // dismiss the menu
    waitForGone(app.buttons["Restart"].firstMatch)
    // A heading takes no long press under a list; its + menu holds the microspace's actions.
    app.buttons["New Agent in papers"].tap()
    waitFor(app.buttons["New Agent"].firstMatch)
    XCTAssertFalse(app.buttons["Sleep Idle Agents"].exists, "no bulk sleep action (154511)")
    XCTAssertFalse(app.buttons["Hide Agents"].exists, "Active never folds")
  }

  /// A file's row has no Move to Bin swipe (harmonise isos-7, as on the Mac).
  func testAFileRowHasNoBinSwipe() {
    launch()
    let viewer = app.buttons.matching(NSPredicate(format: "identifier == 'viewer:docs/plan.md'")).firstMatch
    reveal(viewer)
    // With no trailing actions, iOS takes the swipe as a tap and opens the file; with a
    // trailing action, the swipe would show it and the file would stay closed.
    viewer.swipeLeft()
    waitFor(app.navigationBars["plan.md"])
    XCTAssertFalse(
      app.buttons["Move to Bin"].firstMatch.waitForExistence(timeout: 2),
      "no bin swipe on the file's row")
  }

  /// A file's agent has its own row, with the Move to Bin swipe (harmonise isos-7).
  func testAFilesAgentsRowHasABinSwipe() {
    launch()
    // Below the fold: a lazy list's hidden rows don't exist until scrolled to.
    let agent = row("plan.md, attached to docs/plan.md")
    reveal(agent)
    agent.swipeLeft()
    waitFor(app.buttons["Move to Bin"].firstMatch)
  }

  private func treeItem(_ kind: String, _ path: String) -> XCUIElement {
    app.buttons.matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "browse-\(kind):", ":\(path)")
    ).firstMatch
  }

  /// All Files lists a microspace's folders and files (its `nav-level`); a folder opens in
  /// place; dot files come with Show Hidden Files (harmonise isos-5), and go without it.
  func testAllFilesListsAMicrospacesFilesAndFoldersOpen() {
    launch()
    pickView("All files")
    let sources = treeItem("folder", "Sources")
    // The list starts with the window's Reports and Macromail rows, so the files can sit
    // below the fold: the folder first, then the files.
    reveal(sources)
    XCTAssertFalse(treeItem("file", "Sources/main.swift").exists)
    // A folder pushes its own level (item 145158); Back returns to the one above.
    sources.tap()
    waitFor(app.navigationBars["Sources"])
    reveal(treeItem("file", "Sources/main.swift"))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitForGone(app.navigationBars["Sources"])
    reveal(treeItem("file", "README.md"))
    toggleShowHiddenFiles()
    reveal(treeItem("file", ".gitignore"))
    toggleShowHiddenFiles()
    waitForGone(treeItem("file", ".gitignore"))
  }

  /// A link's row says so, and a tap shows where it leads under its name instead of opening
  /// it (isos-8, item 084229); a second tap hides the line again.
  func testATreeLinkShowsWhereItLeads() {
    launch()
    pickView("All files")
    let latest = treeItem("file", "Latest")
    reveal(latest)  // below the fold, under the Reports and Macromail rows
    XCTAssertEqual(latest.label, "Latest, link")
    XCTAssertEqual(latest.value as? String ?? "", "")
    latest.tap()
    XCTAssertTrue(
      eventually { (latest.value as? String ?? "").hasPrefix("Link to ") },
      "the link's line: \(String(describing: latest.value))")
    XCTAssertTrue((latest.value as? String ?? "").hasSuffix("/Sources"))
    XCTAssertFalse(app.staticTexts["Opening…"].exists, "a link never opens")
    XCTAssertFalse(app.navigationBars["Latest"].exists)
    latest.tap()
    XCTAssertTrue(eventually { (latest.value as? String ?? "").isEmpty }, "a second tap hides the line")
  }

  func testATreeFileOpensItsViewer() {
    launch()
    pickView("All files")
    let readme = treeItem("file", "README.md")
    reveal(readme)  // below the fold, under the Reports and Macromail rows
    readme.tap()
    waitFor(app.navigationBars["README.md"])
  }

  /// Every file opens in a viewer, source too, drawn as plain text; Edit in its Options
  /// opens the editor (harmonise isos-8, as on the Mac).
  func testASourceFileOpensInAViewerAsPlainTextWithEdit() {
    launch()
    pickView("All files")
    let sources = treeItem("folder", "Sources")
    reveal(sources)
    sources.tap()
    let main = treeItem("file", "Sources/main.swift")
    waitFor(main)
    main.tap()
    waitFor(app.navigationBars["main.swift"])
    let text = app.descendants(matching: .any)["viewer-plain-text"]
    waitFor(text)
    XCTAssertFalse(app.descendants(matching: .any)["editor-text"].exists, "a viewer, not the editor")
    // 3,000 lines, laid out lazily: it scrolls, and lines further down come into view.
    let first = app.staticTexts["let answer = 42  // main.swift"]
    waitFor(first)
    for _ in 0..<4 { text.swipeUp() }
    XCTAssertFalse(first.exists && first.isHittable, "scrolled past the first line")
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '// line '")).firstMatch.exists,
      "lines further down are drawn")
    app.buttons["Options"].tap()
    let edit = app.buttons["Edit"]
    waitFor(edit)
    XCTAssertTrue(edit.isEnabled)
    edit.tap()
    waitFor(app.descendants(matching: .any)["editor-text"])
  }

  /// A file opened, left and tapped again opens again (its viewer is open in the harness
  /// still, so the second start is joined to it).
  func testATreeFileOpensItsViewerAgainAfterLeavingIt() {
    launch()
    pickView("All files")
    // The list starts with the window's Reports and Macromail rows, so the file can sit
    // below the fold.
    let readme = treeItem("file", "README.md")
    reveal(readme)
    readme.tap()
    waitFor(app.navigationBars["README.md"])
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(windowBar)
    reveal(treeItem("file", "README.md"))
    treeItem("file", "README.md").tap()
    waitFor(app.navigationBars["README.md"])
  }

  /// The whole row takes the tap, not just its name: a tap at the row's right end, past
  /// the name, opens the file (the dead explorer tap, 15 Nov).
  func testATapPastATreeFilesNameOpensIt() {
    launch()
    pickView("All files")
    let readme = treeItem("file", "README.md")
    reveal(readme)  // fully on screen: a tap at its right end needs the row there
    readme.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
    waitFor(app.navigationBars["README.md"])
  }

  /// A closed file with an agent, which the tree lists (item 142248, the `file-agent` demo):
  /// one row for the file, the tree's, with its agent's row under it; no stand-in row above
  /// the tree.
  func testAClosedFileTheTreeListsHasOneRowWithItsAgentUnderIt() {
    launch("file-agent")
    pickView("All files")
    let readme = app.buttons["browse-file:scopes/fx-isoscope:README.md"]
    reveal(readme)
    let agent = row("README.md, attached to README.md")
    reveal(agent)
    XCTAssertTrue(agent.label.contains("attached to README.md"), "the agent's row: \(agent.label)")
    XCTAssertGreaterThan(agent.frame.minY, readme.frame.minY, "the agent is under its file's row")
    XCTAssertFalse(
      app.descendants(matching: .any)["file:README.md"].exists, "no second row for the file")
  }

  /// An editor opened on the Mac (fx-macroharness 1.90.0's `editor`): a row in its file's
  /// microspace (the demo's hub offers editors); a tap opens the phone's editor on the
  /// file, its text in the text view and the caret's place in the footer. Where it's listed
  /// in each view, and the greyed row of a hub that offers none, are `FileSessionTests`'.
  func testAnEditorRowOpensTheEditorOnItsFile() {
    launch()
    let editor = app.buttons.matching(
      NSPredicate(format: "identifier == 'file-session:docs/design.md'")
    ).firstMatch
    reveal(editor)
    XCTAssertEqual(editor.label, "design.md, editor")
    editor.tap()
    waitFor(app.navigationBars["design.md"])
    waitFor(app.descendants(matching: .any)["editor-text"])
    let position = app.staticTexts["editor-position"]
    waitFor(position)
    XCTAssertTrue(position.label.hasPrefix("Ln 1"), "the caret's place: \(position.label)")
  }

  /// Opens the demo's editor on `docs/design.md`, the Mac its writer (a reader's strip over
  /// the text), and returns its text view.
  private func openTheEditor() -> XCUIElement {
    launch()
    let row = app.buttons.matching(
      NSPredicate(format: "identifier == 'file-session:docs/design.md'")
    ).firstMatch
    reveal(row)
    row.tap()
    waitFor(app.navigationBars["design.md"])
    let text = app.descendants(matching: .any)["editor-text"]
    waitFor(text)
    return text
  }

  /// Taps Take Over and waits for the keyboard to come up on the text (it comes up at the
  /// last selection, with no further tap).
  private func takeOver(_ text: XCUIElement) {
    waitFor(app.buttons["editor-take-over"])
    app.buttons["editor-take-over"].tap()
    waitForGone(app.buttons["editor-take-over"])
    let focused = eventually { app.keyboards.firstMatch.exists }
    XCTAssertTrue(focused, "Take Over puts the keyboard on the text")
  }

  /// Typing as the writer (phone editor step 6): Take Over is one tap, with no question, and
  /// the strip goes; the text takes the keys, and the header says Edited and then Saved as
  /// the Mac's autosave answers.
  func testTakingOverLetsYouTypeAsTheWriter() {
    let text = openTheEditor()
    waitFor(app.buttons["editor-take-over"])
    waitForText("Read only")
    takeOver(text)
    typeKeys("hello")
    XCTAssertTrue(
      eventually { (text.value as? String)?.lowercased().contains("hello") == true },
      "the text has what was typed: \(String(describing: text.value))")
    waitForText("Saved")
  }

  /// The Mac taking the editor back (the demo's Mac does when the text holds
  /// `mac-takes-over`): the text turns read only, Take Over returns, and a quiet line says
  /// the Mac took over.
  func testTheMacTakingOverHandsTheEditorBack() {
    let text = openTheEditor()
    takeOver(text)
    typeKeys("mac-takes-over")
    waitFor(app.descendants(matching: .any)["editor-quiet-note"])
    waitForText("The Mac took over")
    waitFor(app.buttons["editor-take-over"])
    waitForText("Read only")
  }

  /// Return keeps the line's indent: a line typed with two spaces starts the next with them.
  func testReturnKeepsTheLinesIndent() {
    let text = openTheEditor()
    takeOver(text)
    typeKeys("  ab\ncd")
    XCTAssertTrue(
      eventually { (text.value as? String)?.lowercased().contains("  ab\n  cd") == true },
      "the second line starts with the first's indent: \(String(describing: text.value))")
  }

  /// Return on an unindented line adds a plain line break (the edit our own Return makes is
  /// the same "\n" the text view asked about, and must not be taken for the keystroke again).
  func testReturnOnAnUnindentedLineBreaksOnce() {
    let text = openTheEditor()
    takeOver(text)
    typeKeys("ab\ncd")
    XCTAssertTrue(
      eventually { (text.value as? String)?.lowercased().contains("ab\ncd") == true },
      "one line break, no indent: \(String(describing: text.value))")
  }

  /// The disk changing under the phone's edits (the demo's file does when the text holds
  /// `disk-changes`): the merge on the phone, stacked, one difference at a time with two
  /// cards; Keep Mine on the first, Take Disk's on the second, Done.
  func testAMergeIsResolvedDifferenceByDifference() {
    let text = openTheEditor()
    takeOver(text)
    typeKeys("disk-changes")
    waitFor(app.descendants(matching: .any)["editor-merge"])
    waitFor(app.descendants(matching: .any)["editor-merge-question"])
    let position = app.staticTexts["editor-merge-position"]
    waitFor(position)
    XCTAssertEqual(position.label, "Difference 1 of 2")
    waitFor(app.descendants(matching: .any)["editor-merge-mine-card"])
    waitFor(app.descendants(matching: .any)["editor-merge-disk-card"])
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS '- third'")
      ).firstMatch.exists, "the disk's line is on its card")
    XCTAssertTrue(app.staticTexts["Nothing here"].exists, "mine has nothing at the first difference")

    app.buttons["editor-merge-keep-mine"].tap()
    app.buttons["editor-merge-next"].tap()
    XCTAssertTrue(eventually { position.label == "Difference 2 of 2" })
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS 'let answer = 43'")
      ).firstMatch.exists, "the disk's answer is on its card")
    app.buttons["editor-merge-take-disks"].tap()
    app.buttons["editor-merge-done"].tap()

    waitForGone(app.descendants(matching: .any)["editor-merge"])
    XCTAssertTrue(
      eventually {
        let value = text.value as? String ?? ""
        return value.contains("let answer = 43") && !value.contains("- third")
      }, "mine kept at the first, the disk's taken at the second: \(String(describing: text.value))")
  }

  /// Take All from Disk, in the menu, sets every difference to the disk's; Done then writes
  /// the disk's text.
  func testTakeAllFromDiskInTheMenuThenDone() {
    let text = openTheEditor()
    takeOver(text)
    typeKeys("disk-changes")
    waitFor(app.descendants(matching: .any)["editor-merge"])
    app.buttons["editor-options"].tap()
    waitFor(app.buttons["editor-merge-menu-take-all"])
    app.buttons["editor-merge-menu-take-all"].tap()
    XCTAssertTrue(
      eventually { app.buttons["editor-merge-take-disks"].isSelected },
      "Take Disk's is the choice at the difference in hand")
    app.buttons["editor-merge-done"].tap()
    waitForGone(app.descendants(matching: .any)["editor-merge"])
    XCTAssertTrue(
      eventually {
        let value = text.value as? String ?? ""
        return value.contains("- third") && value.contains("let answer = 43")
      }, "the disk's text: \(String(describing: text.value))")
  }

  func testResumingAnInactiveConversationOpensIt() {
    launch()
    open("old-idea")
    waitFor(app.descendants(matching: .any)["transcript"])
  }

  func testStartingAnAgentSessionOpensIt() {
    launch()
    let menu = app.buttons["New Agent in fx-isoscope"]
    waitFor(menu)
    menu.tap()
    waitFor(app.buttons["New Agent"])
    app.buttons["New Agent"].tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    waitFor(app.descendants(matching: .any)["message-field"])
  }

  /// Scratch belongs to the scratch macrospace's own window (20 Nov): another window
  /// lists none of its microspaces, though its harness serves them.
  func testAnotherWindowListsNoScratchMicrospace() {
    launch()
    waitFor(app.navigationBars["fx-agents"])
    pickView("All files")
    waitFor(byID("microspace:scopes/fx-isoscope"))
    // Scratch would be listed last: look at the bottom of the list.
    let list = app.collectionViews.firstMatch
    // Until the list stops moving (what it shows is the same after a scroll), so a longer list
    // is read to its end too.
    var shown = ""
    for _ in 0..<12 {
      scrollDown(list)
      let now = list.staticTexts.allElementsBoundByIndex.map(\.identifier).joined(separator: "|")
      if now == shown { break }
      shown = now
    }
    XCTAssertFalse(app.staticTexts["folder:(scratch)"].exists)
    XCTAssertFalse(scratchRow.exists)
  }

  /// The demo's scratch microspace's row, by its title: its label ends with its state's words
  /// (navigation states isos-3), so it is matched by the label's start.
  private var scratchRow: XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tax receipts, '")).firstMatch
  }

  /// Scratch microspaces (fx-macroharness 1.92.0): the scratch window lists the demo's one
  /// under a Scratch heading by its title, and New Scratch in that heading makes another and
  /// opens its agent with the field focused, with no `start` between.
  func testNewScratchOpensAFreshSessionWithTheFieldFocused() {
    launch()
    showSwitcher()
    // The shared scratch window's card, not the other Mac's Scratch entry (`scratch-window-card`).
    let card = app.buttons.matching(
      NSPredicate(format: "label CONTAINS 'Scratch' AND identifier != 'scratch-window-card'")
    ).firstMatch
    waitFor(card)
    card.tap()
    waitFor(app.navigationBars["Scratch"])
    // The scratch window has no folder row now (item 145158): its section button makes the agent.
    let button = app.buttons["new-scratch-section"]
    waitFor(button)
    button.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    let field = app.descendants(matching: .any)["message-field"]
    waitFor(field)
    let focused = expectation(
      for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
    wait(for: [focused], timeout: 10)
  }

  /// New Scratch Agent in another window's options (20 Nov): the agent is made on the
  /// scratch window's own connection, and the phone switches to that window and opens it there
  /// with the field focused, so it is never out of sight.
  func testNewScratchFromAnotherWindowOpensTheAgentInTheScratchWindow() {
    launch()
    waitFor(app.navigationBars["fx-agents"])
    // The window's list has come (the scratch rows with it), and the other windows' roots
    // are known from their pairings, whether or not they have been heard yet.
    pickView("All files")
    waitFor(byID("microspace:scopes/fx-isoscope"))
    let options = app.buttons["Window Options"]
    waitFor(options)
    options.tap()
    let item = app.buttons["New Scratch Agent"]
    waitFor(item)
    item.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    let field = app.descendants(matching: .any)["message-field"]
    waitFor(field)
    let focused = expectation(
      for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
    wait(for: [focused], timeout: 10)
    // Back on the list, it is the scratch window's.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(app.navigationBars["Scratch"])
  }

  /// A Scratch window is always in the switcher, one per Mac (20 Nov): the Mac mini
  /// shares no scratch window, and still has one, which makes a new scratch agent through
  /// its connected window and shows it there.
  func testAMacWithNoScratchWindowSharedStillHasAScratchWindow() {
    launch()
    showSwitcher()
    let card = app.buttons["scratch-window-card"]
    reveal(card)
    card.tap()
    waitFor(app.navigationBars["Scratch"])
    waitFor(app.staticTexts["No scratch agents yet."])
    let options = app.buttons["Window Options"]
    waitFor(options)
    options.tap()
    let item = app.buttons["New Scratch Agent"]
    waitFor(item)
    item.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(app.navigationBars["Scratch"])
  }
}

/// What the pull-down test read while the drag was held.
@MainActor
final class HeldReading {
  var at: Date?
  var title: CGRect?
  var bar: CGRect?
}
