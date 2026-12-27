import XCTest

/// Tapping a phone notification (arch → isos 20261112032527): the app opens on its window
/// and opens the session that asks; Macromail's opens the Macromail screen. The demo posts a
/// real notification shaped as a harness's push (`DemoNotification`), tapped from the
/// Home Screen (the app in the background), from a cold launch, and with the app in front.
/// Until 1.27.0 every tap crashed the app as it opened.
@MainActor
final class NotificationTapUITests: DemoUITestCase {
  private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  /// Whether this process has given iOS's prompt to allow notifications its time.
  private static var allowed = false

  /// Has the demo post a notification for `session` (a row's title, or `mover`), allowing
  /// notifications when iOS asks (once). The delay need only outlast going to the Home
  /// Screen (or quitting the app): 4 s, but 10 s the first time, which may wait for iOS's
  /// prompt to allow them (a simulator that allowed them before doesn't ask, and the
  /// wait for the prompt then counts against the delay). A test that does more than press
  /// Home first (the switcher's taps) gives `settling`: the notification must not go off
  /// while the app is still in front, where iOS shows no banner, and under load those taps
  /// outlast 4 s.
  private func post(_ session: String, settling: Int = 0) {
    let delay = max(Self.allowed ? 4 : 10, settling)
    let query = session.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? session
    XCUIDevice.shared.system.open(
      URL(string: "fxisoscope-demo://notify?session=\(query)&delay=\(delay)")!)
    // iOS may ask before handing the link over.
    let open = springboard.buttons["Open"]
    if open.waitForExistence(timeout: 1) { open.tap() }
    if !Self.allowed {
      let allow = springboard.buttons["Allow"]
      if allow.waitForExistence(timeout: 6) { allow.tap() }
      Self.allowed = true
    }
  }

  /// The notification's banner, by its words.
  private func banner(_ text: String) -> XCUIElement {
    springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  private func tapBanner(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let banner = banner(text)
    XCTAssertTrue(banner.waitForExistence(timeout: 30), "no notification", file: file, line: line)
    banner.tap()
  }

  /// The app is in front.
  private func assertOpened(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "not opened", file: file, line: line)
  }

  /// It stayed in front: it didn't crash as it opened (until 1.27.0 every tap did). Checked
  /// after the test's own waits, which give a crash its time.
  private func assertStillOpen(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(app.state, .runningForeground, "it crashed", file: file, line: line)
  }

  private var transcript: XCUIElement { app.descendants(matching: .any)["transcript"] }

  func testAnApprovalsTapFromTheHomeScreenOpensItsSession() {
    launch()
    waitFor(row("Phone notifications"))
    post("Phone notifications")
    XCUIDevice.shared.press(.home)
    tapBanner("Phone notifications needs your attention")
    assertOpened()
    waitFor(transcript)
    waitForText("xcodebuild test")
    assertStillOpen()
  }

  func testAQuestionsTapFromTheHomeScreenOpensItsSession() {
    launch()
    waitFor(row("Phone notifications"))
    post("Rust port")
    XCUIDevice.shared.press(.home)
    tapBanner("Rust port needs your attention")
    assertOpened()
    waitFor(transcript)
    waitForText("Which crate should hold the wire types?")
    assertStillOpen()
  }

  /// Macromail's: the Mailer screen, whatever was open.
  func testMacromailsTapOpensTheMacromailScreen() {
    launch()
    open("Release notes")
    waitFor(transcript)
    post(HarnessMover.kind)
    XCUIDevice.shared.press(.home)
    tapBanner("Macromail is holding a message")
    assertOpened()
    waitForGone(transcript)
    waitFor(app.navigationBars["Mailer"])
    waitFor(app.descendants(matching: .any)["macromail-state"])
    assertStillOpen()
  }

  /// Left on another window, on another tab: the tap still opens the session that asks,
  /// on its window's list (arch → isos 20261114105503).
  func testATapFromAnotherWindowAndTabOpensItsSession() {
    launch()
    waitFor(row("Phone notifications"))
    post("Rust port", settling: 12)
    showSwitcher()
    pickWindow("fx-research")
    waitFor(row("Reading list"))
    pickView("All agents")
    XCUIDevice.shared.press(.home)
    tapBanner("Rust port needs your attention")
    assertOpened()
    waitFor(transcript)
    waitForText("Which crate should hold the wire types?")
    assertStillOpen()
  }

  /// With the app in front: the banner shows, and a tap opens the session.
  func testATapWithTheAppInFrontOpensItsSession() {
    launch()
    waitFor(row("Phone notifications"))
    post("Rust port")
    tapBanner("Rust port needs your attention")
    waitFor(transcript)
    waitForText("Which crate should hold the wire types?")
  }

  /// From a cold launch: the app isn't running, so it opens out of demo mode, with no
  /// window to open; it opens and stays open.
  func testATapFromAColdLaunchOpensTheApp() {
    launch()
    waitFor(row("Phone notifications"))
    post("Rust port")
    app.terminate()
    launchAfreshNext()
    tapBanner("Rust port needs your attention")
    assertOpened()
    // Nothing of its own to wait for (out of demo mode): give a crash its time.
    Thread.sleep(forTimeInterval: 2)
    assertStillOpen()
  }
}

/// The mover's kind, as a harness names it.
private enum HarnessMover {
  static let kind = "mover"
}
