import XCTest

/// The audit trail on the phone (arch's `docs/plans/2026-11-22-audit-log-design.md`, step F;
/// UX wave 3's `docs/audit-trail-design.md`): the one "Audit Trail" row and its badge, the
/// list with its folded rows, a notification row, the presets and an entry's detail, against
/// the demo's audit session.
///
/// The demo's log: an agent started (1), a call (2), the ask for the push's approval (3, 4)
/// with its approval (5) folded into one notification row, the push (6, with the bell), the
/// release-ipa call (7) with its script run (8) under it, a write (9), a mail (10) and a
/// resume queue (11). Its seen mark is 6, so two notable entries are new: the badge says 2.
/// The trail opens on Actions, which hides the routine sandboxed calls (2, 7 and 9); a test
/// about every row opens All first.
///
/// Each test launches afresh: after a demo reset every second test's trail stayed on
/// "Loading…" (the ui-2 run of 12 Dec, class run: pass, fail, pass, fail), as an earlier
/// test's state outlives the reset (see `DrillDownBackUITests`).
@MainActor
final class AuditUITests: DemoUITestCase {
  private func byID(_ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// An entry of the demo's log, waited for up to 90 s: the page comes from the audit
  /// session after the list opens, and on GitHub's slow runner it did not show within the
  /// usual wait in three of ten tests (a different three each run; entries 3, 10, 11).
  private func waitForEntry(
    _ seq: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    let entry = byID("audit-entry-\(seq)")
    let start = Date.now
    let found = eventually(90) { entry.exists }
    // How late the page came, kept with the result: it tells a slow runner from a lost page.
    let late = XCTAttachment(
      string: String(format: "audit-entry-%d: %@ after %.1f s", seq, found ? "shown" : "never shown", Date.now.timeIntervalSince(start)))
    late.name = "entry wait"
    late.lifetime = .keepAlways
    add(late)
    XCTAssertTrue(found, "never appeared: \(entry)", file: file, line: line)
  }

  private func openAudit(all: Bool = false, scenario: String = "1") {
    executionTimeAllowance = 300  // a launch of 20 s and an entry's wait of up to 90 s
    launch(scenario, fresh: true)
    revealService(byID("audit-row"))
    byID("audit-row").tap()
    waitFor(app.navigationBars["Auditor"])
    waitFor(byID("audit-list"))
    guard all else { return }
    waitForEntry(11)
    byID("audit-preset-all").tap()
    waitForEntry(9)
  }

  func testTheTrailOpensOnActionsWithoutTheRoutineCalls() {
    openAudit()
    waitForEntry(10)
    XCTAssertTrue(byID("audit-preset-actions").isSelected, "Actions is the default")
    XCTAssertFalse(byID("audit-entry-9").exists, "a sandboxed write is routine")
    XCTAssertTrue(byID("audit-preset-security").exists, "Security is offered")
    byID("audit-preset-all").tap()
    waitForEntry(9)
  }

  func testTheRowSaysWhatIsUnseenAndOpeningItClearsIt() {
    launch(fresh: true)
    let row = byID("audit-row")
    revealService(row)
    // The count comes with the audit session's attach, a moment after the row (on GitHub's
    // slow runner, the attach took over 5 s in one run of ten).
    executionTimeAllowance = 300
    let unseen = NSPredicate(format: "label CONTAINS 'Auditor, Intact, 2 unseen'")
    expectation(for: unseen, evaluatedWith: row)
    waitForExpectations(timeout: 90)
    XCTAssertFalse(byID("reports-row").exists, "Reports is gone")
    XCTAssertFalse(app.staticTexts["Reports"].exists, "Reports is gone")
    row.tap()
    waitForEntry(11)
    // This visit keeps its bold: the rows after the mark read as new.
    XCTAssertTrue(byID("audit-entry-11").value as? String == "new", "\(String(describing: byID("audit-entry-11").value))")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    revealService(byID("audit-row"))
    let cleared = NSPredicate(format: "NOT (label CONTAINS 'unseen')")
    expectation(for: cleared, evaluatedWith: byID("audit-row"))
    waitForExpectations(timeout: 5)
  }

  func testTheListIsNewestFirstWithItsPartnersFolded() {
    openAudit(all: true)
    // The newest rows fill the screen; the list makes the older ones as they scroll in.
    let top = [11, 10, 9, 7, 6].map { byID("audit-entry-\($0)") }
    for element in top { waitFor(element) }
    let order = top.map { $0.frame.minY }
    XCTAssertEqual(order, order.sorted(), "newest first")
    let oldest = byID("audit-entry-1")
    for _ in 0..<5 where !(oldest.exists && oldest.isHittable) { byID("audit-list").swipeUp() }
    let bottom = [3, 2, 1].map { byID("audit-entry-\($0)") }
    for element in bottom { waitFor(element) }
    let older = bottom.map { $0.frame.minY }
    XCTAssertEqual(older, older.sorted(), "oldest last")
    XCTAssertFalse(byID("audit-entry-4").exists, "the shown sits in its notification")
    XCTAssertFalse(byID("audit-entry-5").exists, "the approval sits in its notification")
    XCTAssertFalse(byID("audit-entry-8").exists, "the script run sits under its call")
    XCTAssertFalse(byID("audit-banner").exists, "the demo's log is whole")
  }

  /// The unsandboxed push (6) wears the yellow triangle, read as "Unsandboxed"; the sandboxed
  /// `git status` (2) doesn't (091434).
  func testOnlyAnUnsandboxedCallIsMarked() {
    openAudit(all: true)
    waitForEntry(6)
    XCTAssertTrue(byID("audit-entry-6").label.contains("Unsandboxed"), byID("audit-entry-6").label)
    // The sandboxed call sits near the bottom of a lazy list: scroll it into being first.
    let sandboxed = byID("audit-entry-2")
    for _ in 0..<5 where !(sandboxed.exists && sandboxed.isHittable) { byID("audit-list").swipeUp() }
    waitFor(sandboxed)
    XCTAssertFalse(sandboxed.label.contains("Unsandboxed"), sandboxed.label)
  }

  func testANotificationRowSaysHowItEndedAndLeadsToItsCall() {
    openAudit()
    let notification = byID("audit-entry-3")
    waitForEntry(3)
    XCTAssertTrue(notification.label.contains("Approval: run-shell-unsandboxed"), notification.label)
    XCTAssertTrue(notification.label.contains("Approved on the iPhone"), notification.label)
    XCTAssertTrue(byID("audit-entry-6").label.contains("Notified"), byID("audit-entry-6").label)
    notification.tap()
    waitFor(byID("audit-detail-outcome"))
    byID("audit-open-tool-call").tap()
    // The call's own detail: its first field (the rest run below the fold).
    waitFor(byID("audit-field-6-kind"))
  }

  func testAPresetShowsItsKinds() {
    openAudit()
    waitForEntry(11)
    let preset = byID("audit-preset-notifications")
    waitFor(preset)
    preset.tap()
    waitForEntry(3)
    waitForGone(byID("audit-entry-10"))
    byID("audit-preset-all").tap()
    waitForEntry(10)
  }

  func testARedactedValueReadsAsItsLength() {
    openAudit(all: true)
    waitForEntry(9)
    byID("audit-entry-9").tap()
    waitFor(byID("audit-detail"))
    let content = byID("audit-field-9-args.content")
    waitFor(content)
    XCTAssertTrue(content.label.contains("redacted, 2048 bytes"), content.label)
    XCTAssertTrue(byID("audit-field-9-args.path").label.contains("docs/notes.md"))
  }

  /// Show in Transcript (arch's 210621): a call's entry, its agent running, opens the transcript
  /// at that call and flashes it. Its agent, "Phone notifications", has an approval open, and
  /// the reveal still flashes (arch's 144031). Its transcript fits on one page; the next test
  /// shows the call staying in view on a longer one.
  func testShowTheCallOpensTheTranscriptAtTheCall() {
    openAudit(all: true)
    showTheCall()
  }

  /// Show in Transcript wins over an open approval's follow (arch's 144031): on the wide history,
  /// a page and more of rows lie between the call and the approval's card, and the call is
  /// still in view after the flash, not scrolled away to the card.
  func testShowTheCallKeepsTheCallInViewOverAnOpenApproval() {
    openAudit(all: true, scenario: "wide")
    showTheCall()
    // The flash is seen; the follow to the approval would come with the rows' next pass.
    Thread.sleep(forTimeInterval: 1)
    // The audit detail under the transcript names the command too, so any match in view does.
    let rows = app.descendants(matching: .any).matching(NSPredicate(
      format: "label CONTAINS %@ AND identifier != 'ask-text'", "git status --short"))
      .allElementsBoundByIndex
    let shown = rows.contains { $0.exists && $0.isHittable }
    if !shown { print(app.debugDescription) }
    let trace = byID("agent.revealTrace")
    XCTAssertTrue(
      shown,
      "the call's row left the screen: \(rows.map(\.frame)); the reveal: "
        + (trace.exists ? trace.label : "no trace"))
  }

  /// Opens audit entry 2's detail, runs Show in Transcript, and checks the flash.
  private func showTheCall() {
    let call = byID("audit-entry-2")
    for _ in 0..<5 where !(call.exists && call.isHittable) { byID("audit-list").swipeUp() }
    waitFor(call)
    call.tap()
    waitFor(byID("audit-detail"))
    let show = byID("audit-show-call")
    for _ in 0..<4 where !(show.exists && show.isHittable) { app.swipeUp() }
    waitFor(show)
    XCTAssertTrue(show.label.contains("Show in Transcript"), show.label)
    XCTAssertFalse(byID("audit-transcript").exists, "a call's entry offers the call, not the transcript")
    show.tap()
    waitFor(byID("transcript"))
    // The found call's row opens as the detail screen (item 114834: both links alike, as
    // the working line's tap); the note says the call wasn't found. The screen covers the flash.
    let note = byID("agent.revealNote")
    XCTAssertTrue(
      eventually { byID("tool-call.heading").exists || note.exists },
      "neither the call's screen nor the note; the reveal: "
        + (byID("agent.revealTrace").exists ? byID("agent.revealTrace").label : "no trace"))
    XCTAssertFalse(note.exists, "the call wasn't found")
    waitFor(element(app.staticTexts, containing: "command: git status --short"))
    app.navigationBars["run-shell"].buttons.firstMatch.tap()
    waitForGone(byID("tool-call.heading"))
  }

  func testTheFilterNarrowsTheList() {
    openAudit()
    waitForEntry(10)
    byID("audit-filter").tap()
    waitFor(byID("audit-filter-done"))
    let mail = byID("audit-choice-mail")
    for _ in 0..<5 where !(mail.exists && mail.isHittable) { app.swipeUp() }
    waitFor(mail)
    mail.tap()
    byID("audit-filter-done").tap()
    waitForEntry(10)
    waitForGone(byID("audit-entry-9"))
  }
}
