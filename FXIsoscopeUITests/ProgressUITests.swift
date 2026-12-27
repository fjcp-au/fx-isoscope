import UIKit
import XCTest

/// An agent's own progress (`set-progress`; the user, 23 Nov; arch backlog 20261123040919 and
/// 20261122210201): the list's row draws the bar alone, and the agent's screen draws the
/// bar and its words as the header's third and fourth rows, under the navigation bar's
/// title and microspace, only while it has one. The `progress` scenario's "Release notes"
/// is at 3 of 7 tests; "Rust port" has none.
@MainActor
final class ProgressUITests: DemoUITestCase {
  /// The row's second line: the bar, and nothing beside it. Its words are still spoken.
  /// The row is one accessibility element with its children ignored, so what it draws is
  /// checked by its pixels, in the lower part of the row, where the second line is: the
  /// bar's accent blue under the title's start (the title, the icon and the old words are
  /// greys, so they can't pass for it), and nothing at all beside it, where the old words
  /// ("3/7 tests") followed the bar. "Rust port" (no progress) shows its count of blue as a
  /// check on the colour test, in the message only: its one line sits in another layout.
  func testTheListsRowShowsTheBarAlone() {
    launch("progress")
    let notes = row("Release notes")
    reveal(notes)
    XCTAssertTrue(notes.label.contains("progress 3 of 7, tests"), "still heard: \(notes.label)")
    // Read the bar now: on a loaded Mac "Release notes" took several swipes to reach, and
    // the swipes to "Rust port" then scrolled it off the screen, so its pixels read blank.
    let (notesBlue, notesBeside) = Self.secondLine(notes)
    let plain = row("Rust port")
    reveal(plain)
    let (plainBlue, _) = Self.secondLine(plain)
    XCTAssertGreaterThan(
      notesBlue, 100, "the bar's accent is drawn: \(notesBlue) blue pixels (\(plainBlue) on a plain row)")
    XCTAssertLessThan(notesBeside, 5, "nothing drawn beside the bar: \(notes.label)")
  }

  /// `row`'s lower part: the accent's pixels in the line, where the bar is, and every inked
  /// pixel beside the bar, where the words were. The bar is found by its first blue column,
  /// not a fixed offset, so the row's indent (isos-8's scaled icon column) can move it.
  private static func secondLine(_ row: XCUIElement) -> (blue: Int, beside: Int) {
    let shot = row.screenshot().image
    let size = row.frame.size
    // The row's element is the content without the agent's expand arrow (item 145158), so
    // the line is the lowest 30%, under the title, and the icon's column is not looked in.
    let line = (y: size.height * 0.7, height: size.height * 0.3 - 2)
    let whole = CGRect(x: 0, y: line.y, width: size.width, height: line.height)
    let blue = accentPixels(shot, in: whole)
    // The bar starts under the title, past the icon: the first 10% is the icon's column, whose
    // blue (the agent's sparkle, low in a short row) would pass for the bar's start.
    guard
      let start = stride(from: size.width * 0.1, to: size.width * 0.6, by: 1).first(where: {
        accentPixels(shot, in: CGRect(x: $0, y: line.y, width: 1, height: line.height)) > 0
      })
    else { return (blue, 0) }
    // `AgentProgressBar`'s default width is 36; 4 points past it is where its words were.
    let beside = CGRect(x: start + barWidth + 4, y: line.y, width: 115, height: line.height)
    return (blue, inkedPixels(shot, in: beside))
  }

  /// `AgentProgressBar`'s width on the list's rows (scopekit's default).
  private static let barWidth: CGFloat = 36

  /// With a bar, the header is four rows, top to bottom: the name, the microspace, the
  /// bar, its words; the last two under the navigation bar, which keeps its height.
  func testTheHeaderShowsFourRowsWithABar() {
    launch("progress")
    openAgent("Release notes")
    let title = app.staticTexts["session-title"]
    let subtitle = app.staticTexts["session-subtitle"]
    // A ZStack of shapes made one element with its children ignored: an `other`.
    let bar = app.otherElements["session-progress-bar"]
    let words = app.staticTexts["session-progress-text"]
    for part in [title, subtitle, bar, words] { waitFor(part) }
    XCTAssertEqual(bar.value as? String, "43 percent")
    XCTAssertEqual(words.label, "3 of 7, tests")
    let rows = [title, subtitle, bar, words].map(\.frame.midY)
    XCTAssertEqual(rows, rows.sorted(), "name, microspace, bar, words: \(rows)")
    XCTAssertEqual(Set(rows).count, 4, "four rows: \(rows)")
    let navigation = app.navigationBars.firstMatch.frame
    XCTAssertGreaterThanOrEqual(bar.frame.minY, navigation.maxY - 1, "the bar is under the bar's title")
  }

  /// With none, the header is the name and the microspace in the navigation bar, as it was.
  func testWithoutABarTheHeaderKeepsItsHeight() {
    launch("progress")
    openAgent("Rust port")
    let subtitle = app.staticTexts["session-subtitle"]
    waitFor(subtitle)
    XCTAssertFalse(app.otherElements["session-progress"].exists)
    XCTAssertFalse(app.staticTexts["session-progress-text"].exists)
    let navigation = app.navigationBars.firstMatch.frame
    XCTAssertLessThanOrEqual(subtitle.frame.maxY, navigation.maxY + 1, "within the navigation bar")
  }
}
