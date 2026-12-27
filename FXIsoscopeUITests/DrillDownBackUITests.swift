import XCTest

/// Back closes the levels it pops (item 145158, "Open levels have a life cycle"): a level
/// screen's `nav-close` goes as Back leaves it. The demo harness lists the rows the phone has
/// open, as the demo mark's `open rows: KEY | KEY` (a microspace's key is its location, a
/// folder's its path from the macrospace root). And an item opened from outside the list (a
/// notification) builds its stack from its place, so Back climbs its levels to the window's
/// screen, closing each. A screenshot of each step.
///
/// Each test launches afresh: after a demo reset an earlier test's open row
/// (`scopes/fx-isoscope/docs`) came back once the window's screen showed again, so the
/// baseline missed it (the whole ui-2 run, 9 Dec).
@MainActor
final class DrillDownBackUITests: DemoUITestCase {
  private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  /// Whether this process has given iOS's prompt to allow notifications its time.
  private static var allowed = false

  /// The rows the demo harnesses have open, from the demo mark's value; empty before any opened.
  private var openRows: Set<String> {
    let mark = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'demo-generation-'")).firstMatch
    guard mark.exists, let value = mark.value as? String,
      let start = value.range(of: "open rows: ")
    else { return [] }
    return Set(value[start.upperBound...].split(separator: " | ").map(String.init))
  }

  /// The open rows once they hold still for half a second (at most 5 s): what the window's
  /// own screen keeps open, before a test drills down.
  private func settledOpenRows() -> Set<String> {
    var last = openRows
    for _ in 0..<10 {
      Thread.sleep(forTimeInterval: 0.5)
      let now = openRows
      if now == last { break }
      last = now
    }
    return last
  }

  /// Waits for the open rows to be as `expected` says, failing with what they are.
  private func expectOpenRows(
    _ step: String, file: StaticString = #filePath, line: UInt = #line,
    _ expected: (Set<String>) -> Bool
  ) {
    XCTAssertTrue(
      eventually(5) { expected(openRows) },
      "\(step): open rows \(openRows.sorted())", file: file, line: line)
  }

  private func back() {
    app.navigationBars.buttons.element(boundBy: 0).tap()
  }

  private func attach(_ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Down a level and back: the macrospace screen lists every row of a microspace (item
  /// 070313), so its folder's row pushes the folder's level; Back closes it, and the window's
  /// screen ends with the rows it had open before. Before the fix, Back from the folder left
  /// its level open.
  func testBackClosesEachLevelItPops() {
    launch(fresh: true)
    pickView("All files")
    let heading = app.descendants(matching: .any)["microspace:scopes/fx-isoscope"]
    waitFor(heading)
    let before = settledOpenRows()
    let folder = "scopes/fx-isoscope/docs"
    XCTAssertFalse(
      before.contains(folder), "the window's screen holds the folder already: \(before.sorted())")
    let docs = app.buttons["browse-folder:scopes/fx-isoscope:docs"]
    reveal(docs)
    docs.tap()
    waitFor(app.navigationBars["docs"])
    expectOpenRows("the folder's level") { $0.contains(folder) }
    attach("1-folder-level")
    back()
    waitFor(heading)
    attach("2-back-to-the-window")
    expectOpenRows("Back to the window's screen") { $0 == before }
  }

  /// A notification's agent opens on its folder's level (Release notes works in
  /// fx-microharness's `docs`): Back shows the folder, then the microspace, closing the folder,
  /// then the window's screen, which ends with the rows it had open before. The window's screen
  /// keeps the microspaces' own rows open for its tree, so the folder's is the one whose close
  /// is checked.
  func testADeepLinksBackClimbsTheLevels() {
    launch(fresh: true)
    let heading = app.descendants(matching: .any)["microspace:scopes/fx-isoscope"]
    waitFor(heading)
    let before = settledOpenRows()
    let folder = "tools/fx-microharness/docs"
    XCTAssertFalse(
      before.contains(folder), "the window's screen holds the folder already: \(before.sorted())")
    post("Release notes")
    let banner = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Release notes needs your attention"))
      .firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 30), "no notification")
    banner.tap()
    waitFor(app.descendants(matching: .any)["transcript"])
    waitForText("Drafted in docs/release-notes.md.")
    attach("1-the-agent")
    expectOpenRows("the deep link's levels") {
      $0.contains(folder) && $0.contains("tools/fx-microharness")
    }
    // Only a row's tap pushes an agent's screen (item 070313): the deep link's stack holds
    // none, so Back goes straight to the folder.
    back()
    waitFor(app.navigationBars["docs"])
    XCTAssertFalse(conversationRow.exists, "no agent's screen on a deep link's stack")
    attach("2-its-folder-level")
    expectOpenRows("Back to the folder") { $0.contains(folder) }
    back()
    waitFor(app.navigationBars["fx-microharness"])
    attach("3-its-microspace-level")
    expectOpenRows("Back from the folder") { !$0.contains(folder) }
    back()
    waitFor(heading)
    attach("4-the-window")
    expectOpenRows("Back to the window's screen") { $0 == before }
  }

  /// Has the demo post a notification for `session` with the app in front, allowing
  /// notifications when iOS asks (once), as `NotificationTapUITests` does.
  private func post(_ session: String) {
    let delay = Self.allowed ? 4 : 10
    let query = session.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? session
    XCUIDevice.shared.system.open(
      URL(string: "fxisoscope-demo://notify?session=\(query)&delay=\(delay)")!)
    let open = springboard.buttons["Open"]
    if open.waitForExistence(timeout: 1) { open.tap() }
    if !Self.allowed {
      let allow = springboard.buttons["Allow"]
      if allow.waitForExistence(timeout: 6) { allow.tap() }
      Self.allowed = true
    }
  }
}
