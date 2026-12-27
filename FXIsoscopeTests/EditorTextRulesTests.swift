import Foundation
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The phone editor's pure rules (`EditorTextRules.swift`): when colours are on, how a new
/// reading of the text becomes one replaced range, and where a selection goes when a change
/// lands.
struct EditorTextRulesTests {
  // MARK: Colour limits

  @Test func aSmallDocumentHasColours() {
    #expect(EditorColourLimits.coloursOn(for: "let a = 1\nlet b = 2\n" as NSString))
    #expect(EditorColourLimits.coloursOn(for: "" as NSString))
  }

  @Test func aLineAtTheLimitHasColoursAndOneOverDoesNot() {
    let limit = EditorColourLimits.maxLineLength
    let at = String(repeating: "a", count: limit) + "\nb"
    let over = String(repeating: "a", count: limit + 1)
    #expect(EditorColourLimits.coloursOn(for: at as NSString))
    #expect(!EditorColourLimits.coloursOn(for: over as NSString))
  }

  @Test func lineLengthRestartsAtEachLineEnding() {
    let half = String(repeating: "a", count: EditorColourLimits.maxLineLength / 2 + 1)
    for ending in ["\n", "\r", "\r\n"] {
      let text = half + ending + half + ending + half
      #expect(EditorColourLimits.coloursOn(for: text as NSString), "ending \(ending.debugDescription)")
    }
  }

  @Test func aLongDocumentOfShortLinesHasNoColours() {
    let line = "0123456789\n"
    let count = EditorColourLimits.maxLength / line.count + 1
    let text = String(repeating: line, count: count)
    #expect((text as NSString).length > EditorColourLimits.maxLength)
    #expect(!EditorColourLimits.coloursOn(for: text as NSString))
    let atLimit = String(repeating: "a\n", count: EditorColourLimits.maxLength / 2)
    #expect((atLimit as NSString).length == EditorColourLimits.maxLength)
    #expect(EditorColourLimits.coloursOn(for: atLimit as NSString))
  }

  @Test func theNoteIsTheScreensWords() {
    #expect(EditorColourLimits.note == "Colours off: large file")
  }

  // MARK: The range diff

  private func apply(_ old: String, _ new: String) throws -> (range: NSRange, text: String)? {
    let change = EditorTextDiff.change(from: old as NSString, to: new as NSString)
    if let change {
      // Whatever the range, applying it must give the new text.
      let result = (old as NSString).replacingCharacters(in: change.range, with: change.text)
      #expect(result == new, "\(old.debugDescription) -> \(new.debugDescription)")
    } else {
      #expect(old == new)
    }
    return change
  }

  @Test func equalTextsHaveNoChange() throws {
    #expect(try apply("same\n", "same\n") == nil)
    #expect(try apply("", "") == nil)
  }

  @Test func aMiddleEditReplacesOnlyTheMiddle() throws {
    let change = try #require(try apply("one two three", "one 2 three"))
    #expect(change.range == NSRange(location: 4, length: 3))
    #expect(change.text == "2")
  }

  @Test func anInsertionAndADeletion() throws {
    let insert = try #require(try apply("ab", "aXYb"))
    #expect(insert.range == NSRange(location: 1, length: 0))
    #expect(insert.text == "XY")
    let delete = try #require(try apply("aXYb", "ab"))
    #expect(delete.range == NSRange(location: 1, length: 2))
    #expect(delete.text == "")
  }

  @Test func theEndsAndTheWholeText() throws {
    let appended = try #require(try apply("abc", "abcdef"))
    #expect(appended.range == NSRange(location: 3, length: 0))
    let prepended = try #require(try apply("def", "abcdef"))
    #expect(prepended.range == NSRange(location: 0, length: 0))
    let filled = try #require(try apply("", "all"))
    #expect(filled.range == NSRange(location: 0, length: 0))
    #expect(filled.text == "all")
    let emptied = try #require(try apply("all", ""))
    #expect(emptied.range == NSRange(location: 0, length: 3))
    let swapped = try #require(try apply("abc", "xyz"))
    #expect(swapped.range == NSRange(location: 0, length: 3))
  }

  @Test func repeatedTextKeepsTheRangesConsistent() throws {
    // The prefix and suffix would overlap on "aaa" -> "aaaa": the suffix is not counted twice.
    _ = try #require(try apply("aaa", "aaaa"))
    _ = try #require(try apply("aaaa", "aaa"))
    _ = try #require(try apply("abab", "ababab"))
  }

  @Test func theRangeNeverSplitsASurrogatePair() throws {
    // 😀 is U+D83D U+DE00, 😁 is U+D83D U+DE01: they share a lead surrogate.
    let change = try #require(try apply("a😀b", "a😁b"))
    let old = "a😀b" as NSString
    #expect(change.range == NSRange(location: 1, length: 2))
    #expect(!UTF16.isTrailSurrogate(old.character(at: change.range.location)))
    // And a shared trail surrogate: 😀 (D83D DE00) against a character of another lead.
    let other = try #require(try apply("x\u{1F600}", "x\u{1F300}"))
    #expect(other.range.length == 2)
    _ = try #require(try apply("\u{1F600}\u{1F600}", "\u{1F600}\u{1F601}\u{1F600}"))
  }

  // MARK: Selections

  @Test func aChangeBeforeTheSelectionMovesIt() {
    let moved = EditorSelection.moved(
      NSRange(location: 10, length: 4), by: EditorChange(from: 2, to: 4, text: "xxxxx"))
    #expect(moved == NSRange(location: 13, length: 4))
  }

  @Test func aChangeAfterTheSelectionLeavesIt() {
    let moved = EditorSelection.moved(
      NSRange(location: 2, length: 3), by: EditorChange(from: 5, to: 6, text: "yy"))
    #expect(moved == NSRange(location: 2, length: 3))
  }

  @Test func aChangeInsideTheSelectionResizesIt() {
    let moved = EditorSelection.moved(
      NSRange(location: 2, length: 6), by: EditorChange(from: 4, to: 5, text: "abc"))
    #expect(moved == NSRange(location: 2, length: 8))
  }

  @Test func aChangeOverTheSelectionsStartPutsItAfterTheInsertion() {
    let moved = EditorSelection.moved(
      NSRange(location: 5, length: 0), by: EditorChange(from: 3, to: 8, text: "ab"))
    #expect(moved == NSRange(location: 5, length: 0))
    let overlapping = EditorSelection.moved(
      NSRange(location: 5, length: 5), by: EditorChange(from: 3, to: 7, text: "ab"))
    #expect(overlapping.location == 5)
    #expect(overlapping.length >= 0)
  }

  @Test func clampingHoldsASelectionInsideTheText() {
    #expect(EditorSelection.clamped(NSRange(location: 3, length: 2), toLength: 10) == NSRange(location: 3, length: 2))
    #expect(EditorSelection.clamped(NSRange(location: 8, length: 5), toLength: 10) == NSRange(location: 8, length: 2))
    #expect(EditorSelection.clamped(NSRange(location: 20, length: 5), toLength: 10) == NSRange(location: 10, length: 0))
    #expect(EditorSelection.clamped(NSRange(location: 0, length: 3), toLength: 0) == NSRange(location: 0, length: 0))
  }
}

/// Whether the editor follows the end of a growing file.
struct EditorFollowTests {
  private func follows(offset: CGFloat, max: CGFloat = 500) -> Bool {
    EditorFollow.follows(offsetY: offset, maxOffsetY: max)
  }

  @Test func aViewAtTheBottomFollows() {
    #expect(follows(offset: 500))
  }

  @Test func aViewJustShortOfTheBottomFollows() {
    #expect(follows(offset: 495))
    #expect(!follows(offset: 480))
  }

  @Test func aViewReadingTheMiddleOrTheTopDoesNotFollow() {
    #expect(!follows(offset: 200))
    #expect(!follows(offset: 0))
  }

  @Test func aTextThatFitsTheViewFollows() {
    #expect(follows(offset: -90, max: 0))
  }
}
