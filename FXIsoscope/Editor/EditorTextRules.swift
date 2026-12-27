import Foundation
import MicroProtocol

/// When the editor draws colours, and how a new reading of the text is put in place: the
/// pure parts of the phone's editor, kept apart from the text view so unit tests reach them.
/// The numbers come from the phone-editor spike (`docs/technical-design.md`, "The editor's
/// text view"): STTextView with Neon colours stays usable to about 300 KiB, and not at all
/// at 5 MiB, so colours are a limit of their own, below the editor's size cap.
enum EditorColourLimits {
  /// A document longer than this (UTF-16 units, near enough its bytes in code) has no colours.
  static let maxLength = 1024 * 1024
  /// A document with a line longer than this (UTF-16 units) has no colours: wide lines make
  /// layout and Neon's queries slow far below the length limit.
  static let maxLineLength = 1_000

  /// The note the screen shows while colours are off for the text's size or lines.
  static let note = "Colours off: large file"

  /// Whether `text` gets colours: no longer than `maxLength`, and no line longer than
  /// `maxLineLength`. Nothing is read past the first line that is too long.
  static func coloursOn(for text: NSString) -> Bool {
    let length = text.length
    guard length <= maxLength else { return false }
    var run = 0
    var index = 0
    while index < length {
      let unit = text.character(at: index)
      if unit == 10 || unit == 13 {
        run = 0
      } else {
        run += 1
        if run > maxLineLength { return false }
      }
      index += 1
    }
    return true
  }
}

/// One new reading of the text against the one shown, as a single replaced range: the
/// common prefix and suffix are kept, so a refresh from disk replaces only what changed
/// (the whole text replaced drops the colours for seconds on a big file, and puts the
/// scroll back to the top).
enum EditorTextDiff {
  /// The smallest single replacement turning `old` into `new`: nil when they are equal.
  /// The range is in `old`'s UTF-16 units, and never splits a surrogate pair.
  static func change(from old: NSString, to new: NSString) -> (range: NSRange, text: String)? {
    let oldLength = old.length
    let newLength = new.length
    let shortest = min(oldLength, newLength)
    var prefix = 0
    while prefix < shortest, old.character(at: prefix) == new.character(at: prefix) {
      prefix += 1
    }
    if prefix == oldLength && prefix == newLength { return nil }
    // Not between the halves of a pair: a prefix ending after a high surrogate backs off.
    if prefix > 0, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
    var suffix = 0
    let room = shortest - prefix
    while suffix < room,
      old.character(at: oldLength - 1 - suffix) == new.character(at: newLength - 1 - suffix)
    {
      suffix += 1
    }
    // A suffix starting at a low surrogate gives it back.
    if suffix > 0, UTF16.isTrailSurrogate(old.character(at: oldLength - suffix)) { suffix -= 1 }
    let range = NSRange(location: prefix, length: oldLength - prefix - suffix)
    let text = new.substring(with: NSRange(location: prefix, length: newLength - prefix - suffix))
    return (range, text)
  }
}

/// Whether the view follows the end of the text, as a log's tail does: the view shows its bottom
/// (a text that fits counts). When it does, a change that grows the text at the end scrolls to
/// the new end; otherwise the scroll stays where the reader left it. Where the caret is makes no
/// difference.
enum EditorFollow {
  /// How far above the bottom still counts as at the bottom, in points (under a line).
  static let slack: CGFloat = 8

  static func follows(offsetY: CGFloat, maxOffsetY: CGFloat) -> Bool {
    // `maxOffsetY` is 0 when all of the text fits: nothing to scroll, so it is at its bottom.
    maxOffsetY <= 0 || offsetY >= maxOffsetY - slack
  }
}

/// Where a selection goes when another's change lands in the text (the Mac's
/// `EditorTextComponent.moved`).
enum EditorSelection {
  static func moved(_ selection: NSRange, by change: EditorChange) -> NSRange {
    let inserted = (change.text as NSString).length
    let delta = inserted - (change.to - change.from)
    var start = selection.location
    var end = NSMaxRange(selection)
    if change.to <= start {
      start += delta
      end += delta
    } else if change.from < start {
      start = change.from + inserted
      end = max(start, end + delta)
    } else if change.from < end {
      end = max(start, end + delta)
    }
    return NSRange(location: start, length: end - start)
  }

  /// `selection` held inside a text of `length`.
  static func clamped(_ selection: NSRange, toLength length: Int) -> NSRange {
    let location = min(max(selection.location, 0), length)
    return NSRange(location: location, length: min(max(selection.length, 0), length - location))
  }
}
