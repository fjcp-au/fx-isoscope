import XCTest

/// Macromail on the phone (arch's `docs/phone-mail-and-reports-design.md`, step 1): the Mailer row
/// at the top of a window's list, and the screen it opens, against the demo's mover (which
/// holds two messages and delivers one on Deliver Now).
@MainActor
final class MacromailUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func openMacromail() {
    launch()
    revealService(row("Mailer"))
    row("Mailer").tap()
    waitFor(app.navigationBars["Mailer"])
  }

  func testTheWindowListHasAMacromailRowWithItsHeldCount() {
    launch()
    revealService(byID("macromail-row"))
    // The row is drawn before the demo's list gives the mover's held count, so wait for the
    // count rather than read the label once (batch 2dec-1).
    let held = app.descendants(matching: .any).matching(identifier: "macromail-row")
      .matching(NSPredicate(format: "label CONTAINS %@", "Holding 2")).firstMatch
    XCTAssertTrue(
      eventually { held.exists }, "the row shows what's held: \(byID("macromail-row").label)")
  }

  func testTheScreenShowsTheStateAndTheHeldMessages() {
    openMacromail()
    waitFor(byID("macromail-state"))
    waitForText("2 messages held")
    waitFor(byID("macromail-held-20261119071000-isos-arch.md"))
    waitFor(byID("macromail-held-20261119071100-isos-macs.md"))
    waitForText("Macromail on the phone: built")
  }

  func testDeliverNowShowsTheDeliveryInTheLog() {
    openMacromail()
    waitFor(byID("macromail-deliver-now"))
    byID("macromail-deliver-now").tap()
    // Addresses are CODE/NAME: the demo's delivery names no recipient conversation, so the
    // microspace's default receiver.
    waitForText("arch → isos/(recipient): Test and release")
  }

  /// Each mailbox a section of its own, the receiver spoken (its envelope drawn after the
  /// name, no star), and a screenshot to check the fonts and insets by eye (item 023946).
  func testEachMailboxIsASectionWithItsReceiverMarked() {
    openMacromail()
    waitFor(byID("macromail-box-isos"))
    let receiver = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", ", receiver")).firstMatch
    waitFor(receiver)
    XCTAssertFalse(receiver.label.contains("★"), "no star: \(receiver.label)")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "macromail screen"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testAHeldMessageOpensItsText() {
    openMacromail()
    let held = byID("macromail-held-20261119071000-isos-arch.md")
    waitFor(held)
    held.tap()
    // The viewer's header: the message's file name, on the microspace's mailbox folder.
    let title = byID("session-title")
    waitFor(title)
    XCTAssertEqual(title.label, "20261119071000-isos-arch.md")
    XCTAssertEqual(byID("workdir").label, ".microspace/mail/outbox/")
  }
}
