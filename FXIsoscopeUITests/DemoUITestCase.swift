import UIKit
import XCTest

/// The shared base of the UI tests: launching a demo scenario, and finding and waiting
/// for elements. Demo mode (`FX_DEMO`) puts pretend shared windows (`DemoHarness`) behind
/// the real harness client, and what the pretend harness does with a request changes what
/// the screens show, so a test proves a tap landed by what appears. XCUITest is
/// XCTest-only (Swift Testing has no UI testing), hence XCTest.
///
/// The app is launched once per test process and reused: each later test resets it to
/// its scenario with a demo reset link (`DemoScenario(resetURL:)`), which gives a new
/// state and a new root, the same as a launch since demo mode saves nothing. A test that
/// is about launching itself passes `fresh`.
@MainActor
class DemoUITestCase: XCTestCase {
  var app: XCUIApplication!

  /// One app for every test in the process, so a reset finds the one it launched.
  private static let sharedApp = XCUIApplication()
  /// The demo resets the running app has had since this process launched it; nil until
  /// it has launched it.
  private static var generation: Int?
  /// Whether this process has launched the app before: the launch-again workaround is only
  /// for its first (073625), so a later cold launch, which a test may be about, stays strict.
  private static var launchedBefore = false

  override func setUp() async throws {
    continueAfterFailure = false
    app = Self.sharedApp
    // Answers iOS's "Allow notifications" alert (090615). Once per test, here and not in
    // `launch`, which some tests call twice. XCTest calls it on a tap while an alert is up.
    addUIInterruptionMonitor(withDescription: "notifications") { alert in
      let allow = alert.buttons["Allow"]
      guard allow.exists else { return false }
      // The label first: the alert is gone once Allow is tapped, and reading it then fails.
      let label = alert.label
      allow.tap()
      print("ALERT 090615: answered \(label)")
      return true
    }
  }

  /// The system alerts over the app, which a query finds without activating anything.
  private var springboardAlerts: XCUIElementQuery {
    XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts
  }

  /// Lets the interruption monitor answer a system alert (090615). Waits up to `wait` s for
  /// one; with none, taps nothing. With one, taps a spot that does nothing in the app (the
  /// navigation bar's title, else the top middle), which is what makes XCTest call the
  /// monitor. Searching for the alert's button through SpringBoard instead failed to
  /// activate it, left the alert up, and failed every later test.
  func answerAlert(wait: TimeInterval = 6) {
    let alerts = springboardAlerts
    guard alerts.firstMatch.waitForExistence(timeout: wait) else { return }
    let bar = app.navigationBars.firstMatch
    let spot =
      bar.exists
      ? bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      : app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
    spot.tap()
  }

  /// Starts the app in a demo scenario (`DemoScenario`): "1" is the standard set of
  /// windows. Resets the app this process launched when it's still running, else
  /// launches it.
  func launch(_ scenario: String = "1", fresh: Bool = false) {
    if !fresh, let last = Self.generation, app.state == .runningForeground,
      let link = URL(string: "fxisoscope-demo://reset?scenario=\(scenario)")
    {
      // Through the system, so the running app gets the link: `app.open` relaunches it.
      XCUIDevice.shared.system.open(link)
      Self.generation = last + 1
      let mark = generationMark
      if !eventually(3, { mark.exists }) {
        // In case iOS asks before handing the link over.
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if open.exists { open.tap() }
      }
    } else {
      app.launchEnvironment["FX_DEMO"] = scenario
      // No animations, quicker streaming (`DemoScenario.isUITesting`).
      app.launchEnvironment["FX_UI_TEST"] = "1"
      // Settled first: a simulator that turns to portrait during the first test's launch
      // made that test's screenshots and taps land mid-rotation.
      XCUIDevice.shared.orientation = .portrait
      app.launch()
      Self.generation = 0
    }
    let firstLaunch = Self.generation == 0 && !Self.launchedBefore
    if Self.generation == 0 { Self.launchedBefore = true }
    // The new root's mark: nothing the last test left on screen is taken for this one's.
    let mark = generationMark
    guard var shown = markOrAlert(mark) else { return }
    if !shown && firstLaunch {
      // A workaround until 073625's cause is found. What the runs show (regression run
      // 071628): the process's first launch can find a copy of the app already running,
      // terminate it, and come up without the demo's environment (the real, empty app, or
      // one asking for the location); launched again, it had the demo.
      logMissingMark()
      print("DIAG 073625: launching again")
      app.terminate()
      app.launch()
      guard let again = markOrAlert(mark) else { return }
      shown = again
    }
    if !shown { logMissingMark() }
    XCTAssertTrue(shown, "never appeared: \(mark)")
  }

  /// Waits for the new root's mark, or for a system alert (090615). An alert gets answered
  /// at once and the mark waited for again, briefly. Returns whether the mark showed; nil
  /// when an alert still covers the app, which it has failed the test for, naming it, so
  /// no later test waits out its 25 s.
  private func markOrAlert(_ mark: XCUIElement) -> Bool? {
    let alert = springboardAlerts.firstMatch
    _ = eventually(nil, { mark.exists || alert.exists })
    if mark.exists { return true }
    guard alert.exists else { return false }
    answerAlert(wait: 0)
    if eventually(10, { mark.exists }) { return true }
    if alert.exists {
      XCTFail("a system alert covers the app: \(alert.label)")
      return nil
    }
    return false
  }

  /// TEMPORARY diagnostic (item 073625): the first launch's mark sometimes never appears,
  /// so when it doesn't, log what the app and SpringBoard show (in the run's output and as
  /// attachments). Remove once the cause is found.
  private func logMissingMark() {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let tree = app.debugDescription
    let alerts = springboard.alerts.debugDescription
    print("DIAG 073625: no demo-generation-\(Self.generation ?? 0); state \(app.state.rawValue)")
    print("DIAG 073625 app tree:\n\(tree)")
    print("DIAG 073625 springboard alerts:\n\(alerts)")
    for (name, text) in [("app tree", tree), ("springboard alerts", alerts)] {
      let attachment = XCTAttachment(string: text)
      attachment.name = "073625 \(name)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "073625 screen"
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Every failure carries what the app showed (arch backlog 20261201104325): its element
  /// tree, a summary (the demo reset, the app's state, the demo harnesses' agents) and a
  /// screenshot, so a flake says why
  /// it failed. Here rather than in `waitFor`, so XCUITest's own failures ("Wait for the
  /// app to idle") get them too. Once per test: the tree of a hung app may fail as well.
  /// They go on the issue itself, since with `continueAfterFailure` off nothing after
  /// `super.record` can be relied on to run. An issue recorded off the main thread gets none.
  nonisolated override func record(_ issue: XCTIssue) {
    nonisolated(unsafe) var issue = issue
    nonisolated(unsafe) let test = self
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        for attachment in test.whatTheAppShows() { issue.add(attachment) }
      }
    }
    super.record(issue)
  }

  /// Whether this test's first failure has its attachments.
  private var attachedFailure = false

  /// The screenshot and summary first, the tree last: on a hung app `debugDescription` can
  /// wait out the snapshot timeout. The summary's demo state is the demo mark's value
  /// (`DemoStateBoard`): `state`, `gate` and `pausing` as the harness holds them.
  private func whatTheAppShows() -> [XCTAttachment] {
    guard !attachedFailure, let app else { return [] }
    attachedFailure = true
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "failure screen"
    let mark = generationMark
    let demo = mark.exists ? mark.value as? String ?? "" : "no demo mark"
    let summary = XCTAttachment(
      string: """
        demo reset \(Self.generation.map(String.init) ?? "none"); app state \(app.state.rawValue)
        demo agents: \(demo)
        """)
    summary.name = "failure summary"
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = "failure app tree"
    let attachments = [shot, summary, tree]
    for attachment in attachments { attachment.lifetime = .keepAlways }
    return attachments
  }

  /// The app was launched some other way (by the system, out of demo mode): the next
  /// `launch` launches it afresh.
  func launchAfreshNext() {
    Self.generation = nil
  }

  private var generationMark: XCUIElement {
    app.descendants(matching: .any)["demo-generation-\(Self.generation ?? 0)"]
  }

  /// How long a reply or a broadcast may take to show. A wait returns the moment its element
  /// shows, so only a failing test pays for the length; 10 s was too short for the first list
  /// after a launch on GitHub's 3-CPU runner (020350).
  let timeout: TimeInterval = 25

  func element(_ query: XCUIElementQuery, containing text: String) -> XCUIElement {
    query.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// A window's row for a session, by its title (the row's label starts with it). A row
  /// with a context menu is a button to XCTest's older attributes and a pop-up button to
  /// its newer ones, and a tap that resolved it the newer way found no button: either
  /// type will do.
  func row(_ title: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(
      format: "(elementType == %@ OR elementType == %@) AND label BEGINSWITH %@",
      NSNumber(value: XCUIElement.ElementType.button.rawValue),
      NSNumber(value: XCUIElement.ElementType.popUpButton.rawValue), title)).firstMatch
  }

  /// The first shell row (`shell-row:<session>:<shell>`) on the agent screen showing now
  /// (item 070313): an agent's shells are on its own screen, never under its row.
  var firstShellRow: XCUIElement {
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'shell-row:'")).firstMatch
  }

  /// The Conversation row at the top of an agent's screen (item 070313).
  var conversationRow: XCUIElement {
    app.descendants(matching: .any)["agent-conversation"].firstMatch
  }

  /// Whether the screen on top names itself `title` in a large title (item 091655): the
  /// title's text below the bar's back or cog button, not beside it, and at its leading
  /// edge, not centred, as in Files. A bar tall enough for a title it doesn't show (the
  /// bug) doesn't pass: the text itself must be there.
  func hasLargeTitle(_ title: String) -> Bool {
    let bar = app.navigationBars[title]
    guard bar.waitForExistence(timeout: 5) else { return false }
    let button = bar.buttons.firstMatch
    let found = eventually {
      guard button.exists, let text = self.largeTitleText(title, below: button) else {
        return false
      }
      return text.frame.minX < bar.frame.minX + 60
    }
    if !found {
      // What the screen held, so a miss can be read from the result, not guessed.
      let tree = XCTAttachment(string: app.debugDescription)
      tree.name = "no large title \(title)"
      tree.lifetime = .keepAlways
      add(tree)
    }
    return found
  }

  /// The large title's element: the topmost text saying `title` below the bar's first
  /// button, wherever iOS puts it in the tree.
  func largeTitleText(_ title: String, below button: XCUIElement) -> XCUIElement? {
    let texts = app.staticTexts.matching(NSPredicate(format: "label == %@", title))
    return texts.allElementsBoundByIndex
      .filter { $0.exists && $0.frame.minY >= button.frame.maxY - 2 }
      .min { $0.frame.minY < $1.frame.minY }
  }

  /// No trail of the levels above a pushed screen (item 091655 took it out: iOS has no
  /// breadcrumbs; the back button names the screen it goes back to).
  var hasNoTrail: Bool { !app.staticTexts["level-trail"].exists }

  /// Pushes the screen of the agent whose row's label starts with `title` (item 070313),
  /// scrolling to the row first, and waits for its Conversation row.
  func openAgentScreen(
    _ title: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let target = row(title)
    reveal(target, agent: true, file: file, line: line)
    target.tap()
    waitFor(conversationRow, file: file, line: line)
  }

  /// Taps Back until the window's own screen shows, with its filter bar: an agent opened
  /// from its row has its screen between the transcript and the list (item 070313).
  func backToWindow(file: StaticString = #filePath, line: UInt = #line) {
    for _ in 0..<4 where !eventually(1, { onScreen(windowBar) }) {
      app.navigationBars.buttons.element(boundBy: 0).tap()
    }
    XCTAssertTrue(
      eventually { self.onScreen(self.windowBar) }, "back on the window's screen",
      file: file, line: line)
  }

  /// Waits for a shell's screen, and checks its title names the agent `title`.
  func waitForShellScreen(of title: String, file: StaticString = #filePath, line: UInt = #line) {
    waitFor(app.descendants(matching: .any)["terminal-pane"], file: file, line: line)
    let header = app.descendants(matching: .any)["shell-screen-title"]
    waitFor(header, file: file, line: line)
    XCTAssertTrue(
      header.label.contains(title), "the shell is \(title)'s, not \(header.label)",
      file: file, line: line)
  }

  /// Opens the first shell on the screen of the agent whose row's label starts with `title`
  /// (item 070313) and waits for the shell's screen, checking it is that agent's: the screen
  /// names it `named` (by default `title`; an attached agent's child row reads "plan.md,
  /// attached to …", its screen "plan.md": the package folder's name).
  func openShell(
    under title: String, named: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) {
    openAgentScreen(title, file: file, line: line)
    let shell = firstShellRow
    reveal(shell, file: file, line: line)
    shell.tap()
    waitForShellScreen(of: named ?? title, file: file, line: line)
  }

  /// Waits for a session's row in the window on screen, scrolling down to it if need be,
  /// and opens it. An agent's row pushes its screen (item 070313), whose Conversation row
  /// then opens the transcript; an inactive agent's row resumes it, with no screen between.
  /// Back from its transcript leaves the agent's screen showing: from there its Conversation
  /// row opens it again.
  func open(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    if app.navigationBars[title].exists, onScreen(conversationRow) {
      conversationRow.tap()
      return
    }
    let target = row(title)
    reveal(target, agent: true, file: file, line: line)
    target.tap()
    let transcript = app.descendants(matching: .any)["transcript"]
    // The default timeout: it returns as soon as either shows, and a loaded Mac pushes late.
    _ = eventually { conversationRow.exists || transcript.exists }
    if conversationRow.exists, !transcript.exists { conversationRow.tap() }
  }

  /// Waits for `element` in the list (or the transcript) on screen, scrolling down a page
  /// at a time: the list builds only the rows near the screen, so one further down isn't
  /// there yet. It waits for the list, not for the element: one below the screen never
  /// comes on its own, so waiting for it only cost time. The services groups are at the
  /// list's end (item 230657): `revealService` scrolls further.
  func reveal(
    _ element: XCUIElement, swipes: Int = 3, agent: Bool = false, file: StaticString = #filePath, line: UInt = #line
  ) {
    let lists = app.collectionViews.firstMatch
    let scrolls = app.scrollViews.firstMatch
    XCTAssertTrue(
      eventually { lists.exists || scrolls.exists }, "no list to look in", file: file, line: line)
    let list = lists.exists ? lists : scrolls
    // All agents lists every agent of a microspace flat, so an agent in a folder is on the
    // macrospace screen (item 145158); a file or folder is a level down, found by `drill`. An
    // agent's row is looked for there first.
    if agent, !onScreen(element), windowBar.exists,
      !isOnView(Self.allAgents)
    {
      pickView(Self.allAgents)
    }
    // Two sweeps, for a loaded Mac (regression round 2): a swipe the busy app dropped, or a
    // row it laid out late, left the first one empty-handed. The second starts from the top
    // again, and waits the full timeout before giving up.
    var links: [String] = []
    for sweep in 0...1 {
      for swipe in 0...swipes {
        if eventually(0.5, { onScreen(element) }) { return }
        if sweep == 0 { collectLinks(into: &links) }
        if swipe < swipes { scrollDown(list) }
      }
      // A folder's rows are a level down, behind its row (item 145158).
      if sweep == 0 {
        for _ in 0...swipes { scrollUp(list) }
        if drill(to: element, swipes: swipes, known: links) { return }
      }
      if eventually(nil, { onScreen(element) }) { return }
      if sweep == 0 { for _ in 0...swipes { scrollUp(list) } }
    }
    XCTAssertTrue(element.exists, "never appeared: \(element)", file: file, line: line)
  }

  /// Looks for `element` in the levels below the screen: each folder link of the list is
  /// tapped in turn, down `depth` levels, and backed out of when it isn't there.
  /// Stays on the level where it was found.
  private func drill(
    to element: XCUIElement, swipes: Int, depth: Int = 2,
    deadline: Date = Date().addingTimeInterval(40), known: [String]? = nil
  ) -> Bool {
    guard depth > 0, Date() < deadline else { return false }
    let list = app.collectionViews.firstMatch
    var seen: [String] = known ?? []
    if known == nil {
      for swipe in 0...swipes {
        collectLinks(into: &seen)
        if swipe < swipes { scrollDown(list) }
      }
      for _ in 0...swipes { scrollUp(list) }
    }
    for id in seen where Date() < deadline {
      let link = app.buttons[id]
      var shown = false
      for swipe in 0...swipes {
        if eventually(0.5, { onScreen(link) }) { shown = true; break }
        if swipe < swipes { scrollDown(list) }
      }
      guard shown else { for _ in 0...swipes { scrollUp(list) }; continue }
      link.tap()
      let below = app.collectionViews.firstMatch
      for swipe in 0...swipes {
        if eventually(0.5, { onScreen(element) }) { return true }
        if swipe < swipes { scrollDown(below) }
      }
      for _ in 0...swipes { scrollUp(below) }
      if drill(to: element, swipes: swipes, depth: depth - 1, deadline: deadline) { return true }
      app.navigationBars.buttons.element(boundBy: 0).tap()
      _ = eventually(2, { onScreen(app.buttons[id]) || app.buttons[id].exists })
    }
    return false
  }

  /// Adds the ids of the folder links on screen now.
  private func collectLinks(into seen: inout [String]) {
    let links = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'browse-folder:'"))
    for link in links.allElementsBoundByIndex where link.exists {
      let id = link.identifier
      if !seen.contains(id) { seen.append(id) }
    }
  }

  /// `reveal` for a services group's row or heading, last in the list (item 230657).
  func revealService(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    reveal(element, swipes: 16, file: file, line: line)
  }

  /// Half a screen further down, held at the end so the list doesn't glide on: while it
  /// glides the app is busy, and each query after a swipe took about a second.
  func scrollDown(_ list: XCUIElement) {
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
  }

  /// Half a screen back up, the same way (`reveal`'s second sweep starts from the top).
  func scrollUp(_ list: XCUIElement) {
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
  }

  /// Whether `element` is there and can be tapped. Read from one snapshot, which throws
  /// when the element has gone: asking an element for its frame or hit point fails the
  /// test outright instead, whenever it went between one question and the next (a row of
  /// the list a reset replaced, a row moving while the list scrolls).
  func onScreen(_ element: XCUIElement) -> Bool {
    guard
      let frame = try? element.snapshot().frame, !frame.isEmpty,
      let window = try? app.windows.firstMatch.snapshot().frame, window.contains(frame)
    else { return false }
    return element.isHittable
  }

  /// Opens an agent session's screen and waits for its transcript.
  func openAgent(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    open(title, file: file, line: line)
    waitFor(app.descendants(matching: .any)["transcript"], file: file, line: line)
  }

  /// Shows the window switcher from any screen.
  func showSwitcher(file: StaticString = #filePath, line: UInt = #line) {
    let button = app.buttons["Shared Windows"].firstMatch
    waitFor(button, file: file, line: line)
    button.tap()
    waitFor(app.navigationBars.matching(NSPredicate(format: "identifier ENDSWITH 'Shared Windows'")).firstMatch,
      file: file, line: line)
  }

  /// Picks a window in the switcher, by its card's name, and waits for its screen.
  func pickWindow(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
    let card = element(app.buttons, containing: name)
    waitFor(card, file: file, line: line)
    card.tap()
    waitFor(app.navigationBars[name], file: file, line: line)
  }

  /// The Filter menu's filters, top to bottom (item 070313: Selected has left the phone; 144916:
  /// Needs attention leads).
  static let viewLevels = [needsAttention, activeAgents, allAgents, allFiles]
  static let needsAttention = "Needs attention"
  static let activeAgents = "Active agents"
  static let allAgents = "All agents"
  static let allFiles = "All files"

  /// The window's pinned bar (144916: the usage strip; the filter pill is gone). It is on the
  /// macrospace screen only, so it marks that screen, not a folder's or an agent's.
  var windowBar: XCUIElement { app.descendants(matching: .any)["usage-strip"].firstMatch }

  /// The toolbar's Filter menu (`level-filter`): the one filter, on the macrospace screen and
  /// folder levels, not an agent's.
  var filterMenu: XCUIElement { app.buttons["level-filter"].firstMatch }

  /// Opens the Filter menu and returns its item titled `title`.
  private func menuItem(_ title: String) -> XCUIElement {
    _ = eventually { onScreen(filterMenu) }
    waitFor(filterMenu)
    filterMenu.tap()
    return app.buttons[title].firstMatch
  }

  /// Whether the Filter menu is on the filter titled `title`: its label ("Filter, <title>") or
  /// its value says so, with no menu opened.
  func isOnView(_ title: String) -> Bool {
    guard filterMenu.exists else { return false }
    // The label ("Filter, <title>") is the reliable carrier; the value is checked too.
    return filterMenu.label == "Filter, \(title)" || filterMenu.value as? String == title
  }

  /// Picks a filter in the Filter menu (`viewLevels`): opens it, taps the title, then waits for
  /// the menu to say it.
  /// Picking Active agents also turns Show Idle Agents on (154511), so a test that looks for
  /// an idle demo agent there still finds it; `showingIdle: false` leaves the setting as it is.
  func pickView(
    _ title: String, showingIdle: Bool = true, file: StaticString = #filePath, line: UInt = #line
  ) {
    pickFilter(title, file: file, line: line)
    if title == "Active agents" && showingIdle { setShowIdleAgents(true, file: file, line: line) }
  }

  /// Sets the Filter menu's Show Idle Agents toggle (154511): a tap flips it, so it reads the
  /// toggle's value first.
  func setShowIdleAgents(_ on: Bool, file: StaticString = #filePath, line: UInt = #line) {
    let toggle = menuItem("show-idle-agents")
    waitFor(toggle, file: file, line: line)
    // A ticked menu toggle is a selected button; its value is empty (read in the 154511 run).
    let isOn = toggle.isSelected || (toggle.value as? String) == "1"
    if isOn != on {
      toggle.tap()
    } else {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()  // dismiss the menu
    }
  }

  private func pickFilter(_ title: String, file: StaticString, line: UInt) {
    guard Self.viewLevels.contains(title) else {
      XCTFail("no filter \(title)", file: file, line: line)
      return
    }
    // `onScreen` reads one snapshot first: asking an element with no frame yet (the list
    // still loading after a reset) whether it is hittable fails the test outright.
    let item = menuItem(title)
    waitFor(item, file: file, line: line)
    item.tap()
    XCTAssertTrue(eventually { self.isOnView(title) }, "the menu is on \(title)", file: file, line: line)
  }

  /// Turns Window Options' Show Hidden Files on or off (harmonise isos-5): a checkmark item,
  /// so each tap flips it.
  func toggleShowHiddenFiles(file: StaticString = #filePath, line: UInt = #line) {
    let options = app.buttons["Window Options"]
    waitFor(options, file: file, line: line)
    options.tap()
    let item = app.buttons["Show Hidden Files"].firstMatch
    waitFor(item, file: file, line: line)
    item.tap()
  }

  /// Whether `condition` holds within `timeout` (the default `timeout` when nil), looking
  /// at once and then every 0.1 s. XCTest's own waits (`waitForExistence`, `XCTWaiter`)
  /// look about once a second, the first time included, so each one cost a second or more
  /// even when what it waited for was already there.
  func eventually(_ within: TimeInterval? = nil, _ condition: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(within ?? timeout)
    while !condition() {
      guard Date.now < deadline else { return false }
      Thread.sleep(forTimeInterval: 0.1)
    }
    return true
  }

  func waitFor(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(eventually { element.exists }, "never appeared: \(element)", file: file, line: line)
  }

  func waitForGone(
    _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(eventually { !element.exists }, "never went: \(element)", file: file, line: line)
  }

  /// Types by tapping the on-screen keys: the editor's text view is a scroll view to
  /// accessibility, and `typeText` finds no element with keyboard focus on it (tried in phone
  /// editor step 7: editable traits, the editing trait and a text value did not change that).
  /// Handles letters (either case: the shift key may be on), space, "-" and "\n".
  func typeKeys(_ string: String) {
    for character in string {
      let c = String(character)
      switch c {
      case "\n":
        guard tapWhenHittable(app.buttons["Return"]) else { return }
      case " ":
        guard tapWhenHittable(app.keys["space"]) else { return }
      case "-":
        dismissSlideToTypeTip()
        if app.keys["-"].exists {
          app.keys["-"].tap()
        } else {
          // The letters page has no hyphen: the numbers page ("more" on the keyboards, two of
          // them on the iPad's) does; "more" goes back.
          app.keys["more"].firstMatch.tap()
          app.keys["-"].firstMatch.tap()
          app.keys["more"].firstMatch.tap()
        }
      default:
        let key = app.keys[c].exists ? app.keys[c] : app.keys[c.uppercased()]
        guard tapWhenHittable(key) else { return }
      }
    }
  }

  /// A simulator that has never been typed on shows iOS's one-time "Slide to Type" tip over the
  /// keyboard after the first key ("Speed up your typing by sliding your finger across the letters",
  /// with a Continue button): every later key is out of reach until it is dismissed. That was the
  /// 020350 typing failure, seen in the element tree of run 52463976051 on a fresh simulator.
  private var slideToTypeTip: XCUIElement {
    app.staticTexts.containing(
      NSPredicate(format: "label CONTAINS 'sliding your finger across the letters'")
    ).firstMatch
  }

  private func dismissSlideToTypeTip() {
    guard slideToTypeTip.exists else { return }
    let proceed = app.buttons["Continue"]
    if proceed.exists { proceed.tap() }
  }

  /// Set once the first key of the run has been looked at: the tip comes up on that key and
  /// swallows it (run 52468087723 typed "b\ncd" for "ab\ncd"), so it is typed again.
  nonisolated(unsafe) private static var firstKeyChecked = false

  /// Taps a key once it can be hit. On GitHub's slow runner the keyboard went out of reach
  /// right after the first key ("Computed hit point {-1, -1}") and the rest of the word went
  /// nowhere; the app raises it again a moment later, so the key is waited for, and a keyboard
  /// that never comes back fails the test at once, with the screen and the element tree
  /// attached (a hang until the test's time allowance said nothing about why).
  private func tapWhenHittable(_ key: XCUIElement) -> Bool {
    let reachable = eventually {
      dismissSlideToTypeTip()
      return key.exists && key.isHittable
    }
    guard reachable else {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "key not hittable: screen"
      shot.lifetime = .keepAlways
      add(shot)
      let tree = XCTAttachment(string: app.debugDescription)
      tree.name = "key not hittable: tree"
      tree.lifetime = .keepAlways
      add(tree)
      XCTFail("the key never became hittable: \(key)")
      return false
    }
    key.tap()
    if !Self.firstKeyChecked {
      Self.firstKeyChecked = true
      let tipCame = eventually(1.5) { slideToTypeTip.exists }
      if tipCame {
        dismissSlideToTypeTip()
        let back = eventually { key.exists && key.isHittable }
        if back { key.tap() }
      }
    }
    return true
  }

  /// Waits for a static text containing `text`.
  func waitForText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    waitFor(element(app.staticTexts, containing: text), file: file, line: line)
  }

  /// How many pixels of `image` (of `part` of it, in points, when given) differ from the
  /// part's top-left one (its background): whether something is drawn there.
  static func inkedPixels(_ image: UIImage, in part: CGRect? = nil) -> Int {
    countPixels(image, in: part) { pixel, background in
      abs(Int(pixel.r) - Int(background.r)) > 40 || abs(Int(pixel.g) - Int(background.g)) > 40
        || abs(Int(pixel.b) - Int(background.b)) > 40
    }
  }

  /// How many pixels of `image` (of `part` of it, in points) are the accent's blue (the
  /// system blue, light or dark): what the app draws in the accent, not the greys of text
  /// and icons.
  static func accentPixels(_ image: UIImage, in part: CGRect? = nil) -> Int {
    countPixels(image, in: part) { pixel, _ in
      pixel.b > 180 && pixel.r < 90 && (70...170).contains(pixel.g)
    }
  }

  /// How many pixels of `image` (of `part` of it, in points) pass `test`, given the pixel's
  /// colour and the part's top-left one's (its background).
  static func countPixels(
    _ image: UIImage, in part: CGRect? = nil, where test: (RGB, RGB) -> Bool
  ) -> Int {
    guard var cg = image.cgImage else { return 0 }
    if let part {
      let scale = image.scale
      let pixels = CGRect(
        x: part.minX * scale, y: part.minY * scale,
        width: part.width * scale, height: part.height * scale
      ).integral
      guard let cropped = cg.cropping(to: pixels) else { return 0 }
      cg = cropped
    }
    let width = cg.width
    let height = cg.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return 0 }
    context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard !pixels.isEmpty else { return 0 }
    let background = RGB(r: pixels[0], g: pixels[1], b: pixels[2])
    var count = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
      let pixel = RGB(r: pixels[index], g: pixels[index + 1], b: pixels[index + 2])
      if test(pixel, background) { count += 1 }
    }
    return count
  }

  /// A pixel's colour, 0 to 255 a channel.
  struct RGB {
    let r: UInt8
    let g: UInt8
    let b: UInt8
  }
}
