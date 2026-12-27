import XCTest

/// A shell's screen (each shell is its own row under its agent in the tree, sized by another
/// watcher until the phone takes control) and a viewer's screen (the file it shows).
@MainActor
final class TerminalViewerUITests: DemoUITestCase {
  /// A shell's row under its agent opens that shell's own screen; the agent's screen has no
  /// switch to a terminal.
  func testAShellRowOpensItsShellsScreen() {
    launch()
    openShell(under: "Phone notifications")
    waitFor(app.descendants(matching: .any)["shell-screen-title"])
    XCTAssertFalse(app.descendants(matching: .any)["transcript"].exists, "the shell alone")
  }

  /// A terminal shows its shell's screen as soon as it opens, read-only, without taking
  /// control (it was blank until Take Control's resize redrew it).
  func testATerminalShowsItsScreenWithoutTakingControl() {
    launch()
    openShell(under: "Phone notifications")
    let screen = app.otherElements["terminal-screen"]
    waitFor(screen)
    XCTAssertTrue(
      eventually { (screen.value as? String)?.contains("me@home-mac") == true },
      "the shell's prompt is on the screen: \(screen.value ?? "nil")")
    XCTAssertTrue(app.buttons["Take Control"].firstMatch.exists, "still sized by another watcher")
    // Drawn, not only in the emulator's buffer: the screen has pixels of text on it.
    XCTAssertTrue(
      eventually { Self.inkedPixels(screen.screenshot().image) > 50 },
      "the terminal draws its screen")
  }

  /// The lines the `shell-run` demo's command lights (`ShellCommandMarks.lines(of:)`: its
  /// mark to its `shell-done` end): the command's own line, its output (the run's 6 lines,
  /// `DemoWindows`' `runOutput`, then `DemoHarness.run`'s 30 test cases), and the next
  /// prompt's row, where the cursor sits mid-line at `shell-done`. No line wraps at the
  /// shell's 80 columns. Its extent is what the Mac's wrong-lines fault (macs 032339) got
  /// wrong, so it is checked, not only its start.
  private static let shellRunLitLines = 1 + 6 + 30 + 1

  /// Tapping a `run-shell` row opens its shell's screen with that command's first line at
  /// the top, its own lines lit for a moment.
  func testATappedShellRowScrollsToItsCommandAndLightsIt() {
    launch("shell-run")
    openAgent("Phone notifications")
    waitFor(app.buttons["Approve"])
    app.buttons["Approve"].tap()
    waitForText("All the unit tests passed.")
    // By its words: the call's line, `run-shell: xcodebuild test …`, a tap goes to its shell.
    let row = element(app.buttons, containing: "xcodebuild test")
    if !row.waitForExistence(timeout: 10) { print("HIERARCHY:\n\(app.debugDescription)") }
    waitFor(row)
    XCTAssertTrue(row.label.hasPrefix("run-shell"), "a shell's line: \(row.label)")
    row.tap()
    waitFor(app.descendants(matching: .any)["shell-screen-title"])
    // Lit for only 2 s: read it as soon as it shows.
    let highlight = app.otherElements["shell-highlight"]
    if !highlight.waitForExistence(timeout: 5) { print("HIERARCHY:\n\(app.debugDescription)") }
    waitFor(highlight)
    XCTAssertEqual(highlight.value as? String, "\(Self.shellRunLitLines) lines", "the command's own lines")
    let screen = app.otherElements["terminal-screen"]
    waitFor(screen)
    let top = { ((screen.value as? String) ?? "").split(separator: "\n", omittingEmptySubsequences: false).first ?? "" }
    XCTAssertTrue(
      eventually { top().contains("xcodebuild test") },
      "the command's line is at the top: \(top())")
  }

  func testATerminalSizedElsewhereCanBeTakenOver() {
    launch()
    openShell(under: "Phone notifications")
    // The one bar's Take Control (no "Sized by another watcher" bar any more).
    let take = app.buttons["Take Control"].firstMatch
    waitFor(take)
    take.tap()
    waitForGone(take)
  }

  /// The agent's screen is its conversation alone: no Conversation/Working switch.
  func testAnAgentsScreenHasNoSwitch() {
    launch()
    openAgent("Phone notifications")
    XCTAssertFalse(app.segmentedControls["pane-picker"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["terminal-pane"].exists)
  }

  func testAViewerShowsItsFile() {
    launch()
    let viewer = app.buttons.matching(NSPredicate(format: "identifier == 'viewer:docs/notes.md'")).firstMatch
    reveal(viewer)
    viewer.tap()
    waitForText("in Markdown")
  }

  /// A file with an agent attached (item 084222, isos-1): the viewer shows the file, and its
  /// toolbar's Conversation button opens the agent's own screen; the file has one row, its
  /// agent a child row under it named by its package folder ("plan.md", 153922), which says "attached to";
  /// and the agent's shell is a row under the agent's, opening the shell's screen.
  func testAnAttachedFilesViewerOpensItsAgentAndItsAgentsShellIsARow() {
    launch()
    let viewer = app.buttons.matching(NSPredicate(format: "identifier == 'viewer:docs/plan.md'")).firstMatch
    reveal(viewer)
    viewer.tap()
    waitForText("Ship the file sessions")
    XCTAssertFalse(app.segmentedControls["file-session-pane"].exists, "no switch: a button")
    let conversation = app.buttons["viewer-conversation"]
    waitFor(conversation)
    conversation.tap()
    waitForText("The plan is tidied.")
    // The agent was pushed onto the viewer: back to it, then back to the list.
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(conversation)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    waitFor(viewer)
    // The file's row and its agent's child row both start plan.md; only the agent's says
    // "attached to", and there is one of each.
    XCTAssertEqual(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'plan.md, attached to'")).count, 1,
      "one agent row")
    openShell(under: "plan.md, attached to docs/plan.md", named: "plan.md")
  }

  /// A microspace's lone agent's shells are rows on its screen (isos-c review; item 070313):
  /// fx-research's papers, in Active agents, whose shell is busy; the microspace keeps its own
  /// row (031427).
  func testALoneAgentsShellsAreRowsBeneathIt() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    pickView("Active agents")
    waitFor(row("Reading list"))
    waitFor(app.descendants(matching: .any)["microspace:papers"])
    openShell(under: "Reading list")
  }

  /// A busy shell's row has no command text (arch item 20261128054502): the command is in
  /// its VoiceOver label and its context menu, the phone's tooltip (fx-research's Reading
  /// list, whose shell runs `cargo build` in the background).
  func testABusyShellRowKeepsItsCommandInItsMenu() {
    launch()
    showSwitcher()
    pickWindow("fx-research")
    waitFor(row("Reading list"))
    openAgentScreen("Reading list")  // its shells are on its screen (item 070313)
    let shell = firstShellRow
    reveal(shell)
    XCTAssertTrue(shell.label.contains("cargo build"), shell.label)
    XCTAssertFalse(app.staticTexts["cargo build"].exists, "not on the row")
    shell.press(forDuration: 1.2)
    waitFor(app.buttons["Copy Command"].firstMatch)
    XCTAssertTrue(element(app.staticTexts, containing: "cargo build").exists, "the menu's heading")
  }
}
