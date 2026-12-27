import XCTest

/// Reminder rows and Cancel (scopekit 20.3.0 and 20.4.0, arch's sidebar design): the demo
/// gives fx-microharness's Rust port agent a reminder, so a row sits on the agent's screen
/// (item 070313; under its row before) with its label and time, and opens its detail, where
/// Cancel drops it.
@MainActor
final class ReminderUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// 140744: the detail's state row says On; Turn Off Reminder (no confirm) makes it Off and
  /// the button Turn On Reminder; Turn On puts it back.
  func testTurnOffAndTurnOnShowInTheStateRow() {
    launch()
    openAgentScreen("Rust port")
    let row = byID("reminder-row:20261110-140000:sp-demo-1")
    reveal(row)
    row.tap()
    waitFor(app.navigationBars["Reminder"])
    let state = byID("reminder-state-row")
    waitFor(state)
    XCTAssertTrue(state.label.contains("On"), state.label)
    let toggle = byID("reminder-switch")
    waitFor(toggle)
    XCTAssertEqual(toggle.label, "Turn Off Reminder")
    toggle.tap()
    XCTAssertTrue(eventually { byID("reminder-switch").label == "Turn On Reminder" })
    XCTAssertTrue(eventually { byID("reminder-state-row").label.contains("Off") })
    byID("reminder-switch").tap()
    XCTAssertTrue(eventually { byID("reminder-switch").label == "Turn Off Reminder" })
    XCTAssertTrue(eventually { byID("reminder-state-row").label.contains("On") })
  }

  func testTheRowShowsUnderItsAgentAndCancelDropsIt() {
    launch()
    openAgentScreen("Rust port")
    let row = byID("reminder-row:20261110-140000:sp-demo-1")
    reveal(row)
    XCTAssertTrue(row.label.hasPrefix("Check the crate split · in "), row.label)
    XCTAssertFalse(byID("schedule-row:tools/fx-microharness").exists, "no Schedule row now")
    row.tap()
    waitFor(app.navigationBars["Reminder"])
    let cancel = byID("reminder-cancel")
    waitFor(cancel)
    cancel.tap()
    // The dialog's button, not the detail's own of the same title. iOS shows the dialog as a
    // popover from that button (a sheet inside it), with no "Keep It": a popover drops the
    // cancel button, and a tap outside it keeps the reminder.
    let confirm = app.sheets.buttons["Cancel Reminder"]
    waitFor(confirm)
    confirm.tap()
    waitForGone(app.navigationBars["Reminder"])
    waitForGone(row)
  }
}
