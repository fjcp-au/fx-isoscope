import Foundation

/// What a spoken turn in the car means: a few commands the app handles itself, and everything
/// else, which goes to the model. Pure and total: every utterance parses to something, and only
/// `.ask` reaches the conversation. (Later: `.start(name)`, to start an agent by name.)
enum CarCommand: Equatable, Sendable {
  /// "Note that …", "make a note …", "take a note …", "remember that …", "remember to …": the
  /// rest is the note. It is kept on the phone and never sent to the model.
  case note(String)
  /// "Scratch that" straight after a note: the note is removed.
  case scratchNote
  /// "Stop": nothing is asked; the loop listens again.
  case stop
  /// Anything else: said to the model, as it was heard.
  case ask(String)

  /// The openers of a note, longest first so that none hides another. A phrase counts only as
  /// a whole word, at the start (after an optional "please"): "note that" inside a sentence is
  /// a question, and "remember when …" never matches.
  private static let noteOpeners = [
    "make a note", "take a note", "note that", "remember that", "remember to",
  ]
  /// Openers whose rest may start with "that" ("make a note that …"), dropped from the note.
  private static let noteOpenersWithThat: Set<String> = ["make a note", "take a note"]
  /// What takes back the note just made.
  private static let scratchPhrases: Set<String> = [
    "scratch that", "scratch that note", "delete that note", "remove that note", "forget that note",
  ]
  private static let stopPhrases: Set<String> = ["stop", "stop talking"]

  static func parse(_ said: String) -> CarCommand {
    let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
    let bare = words.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")).lowercased()
    if scratchPhrases.contains(bare) { return .scratchNote }
    if stopPhrases.contains(bare) { return .stop }
    if let text = noteText(in: words) { return .note(text) }
    return .ask(words)
  }

  /// The note's text when `words` open with a note phrase and say something after it.
  private static func noteText(in words: String) -> String? {
    var rest = Substring(words)
    if let after = dropping("please", from: rest) { rest = after }
    for opener in noteOpeners {
      guard var after = dropping(opener, from: rest) else { continue }
      after = trimmed(after)
      if noteOpenersWithThat.contains(opener), let dropped = dropping("that", from: after) {
        after = trimmed(dropped)
      }
      return after.isEmpty ? nil : String(after)
    }
    return nil
  }

  /// `text` without `phrase` at its start (any case, whole word), else nil.
  private static func dropping(_ phrase: String, from text: Substring) -> Substring? {
    let start = text.drop { $0.isWhitespace }
    guard let range = start.range(of: phrase, options: [.caseInsensitive, .anchored]) else { return nil }
    let after = start[range.upperBound...]
    if let next = after.first, next.isLetter || next.isNumber { return nil }
    return after
  }

  private static func trimmed(_ text: Substring) -> Substring {
    let marks = CharacterSet(charactersIn: " ,:;-–—")
    var result = text
    while let first = result.unicodeScalars.first, marks.contains(first) || first.properties.isWhitespace {
      result = result.dropFirst()
    }
    while let last = result.unicodeScalars.last, last.properties.isWhitespace {
      result = result.dropLast()
    }
    return result
  }
}
