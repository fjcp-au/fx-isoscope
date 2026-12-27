import Foundation

/// Turns an answer that streams in into whole sentences to speak, as each is complete, with the
/// markdown taken out (the driving prompt asks for none, but a model may send some anyway):
/// emphasis and heading marks, list bullets, link addresses, table bars, and fenced code,
/// which is not read out at all.
struct SpeechSentenceSplitter {
  /// Text not yet looked at (it may end with the start of a code fence).
  private var raw = ""
  /// Prose outside code, waiting for its sentence to end.
  private var prose = ""
  private var inFence = false
  /// How many characters of the cumulative text `feed(total:)` has taken.
  private var seen = 0

  /// The whole answer so far: the sentences completed by what's new since the last call.
  mutating func feed(total: String) -> [String] {
    guard total.count > seen else { return [] }
    let new = String(total.dropFirst(seen))
    seen = total.count
    return push(new)
  }

  /// The next piece of the answer: the sentences it completes.
  mutating func push(_ piece: String) -> [String] {
    raw += piece
    return drain(final: false)
  }

  /// The answer ended: whatever is left, as a last sentence.
  mutating func finish() -> [String] {
    drain(final: true)
  }

  // MARK: Code fences

  private mutating func drain(final: Bool) -> [String] {
    let fence = "```"
    scan: while !raw.isEmpty {
      if inFence {
        if let range = raw.range(of: fence) {
          raw = String(raw[range.upperBound...])
          inFence = false
        } else {
          // Code is skipped; the last two characters may be the start of the closing fence.
          raw = final ? "" : String(raw.suffix(2))
          break scan
        }
      } else if let range = raw.range(of: fence) {
        prose += raw[..<range.lowerBound]
        prose += "\n"
        raw = String(raw[range.upperBound...])
        inFence = true
      } else {
        // Up to two backticks at the end may be the start of a fence: wait for more.
        var held = ""
        if !final {
          while held.count < 2, raw.hasSuffix("`") { held.append(raw.removeLast()) }
        }
        prose += raw
        raw = held
        break scan
      }
    }
    return sentences(final: final)
  }

  // MARK: Sentences

  private static let enders: Set<Character> = [".", "!", "?", "…"]
  private static let closers: Set<Character> = ["\"", "'", ")", "”", "’", "]"]
  private static let abbreviations: Set<String> = ["e.g.", "i.e.", "etc.", "mr.", "mrs.", "ms.", "dr.", "vs.", "st."]

  private mutating func sentences(final: Bool) -> [String] {
    var out: [String] = []
    let chars = Array(prose)
    var start = 0
    var index = 0
    while index < chars.count {
      var end: Int?
      if chars[index] == "\n" {
        end = index
      } else if Self.enders.contains(chars[index]) {
        // The run of enders and closing quotes, then a space: the sentence ends there.
        var last = index
        while last + 1 < chars.count, Self.enders.contains(chars[last + 1]) || Self.closers.contains(chars[last + 1]) {
          last += 1
        }
        if last + 1 < chars.count, chars[last + 1].isWhitespace,
          !Self.isNotAnEnd(chars[start...last])
        {
          end = last
        }
        index = last
      }
      if let end {
        Self.keep(String(chars[start...end]), in: &out)
        start = end + 1
        index = end
      }
      index += 1
    }
    prose = String(chars[start...])
    if final {
      Self.keep(prose, in: &out)
      prose = ""
    }
    return out
  }

  /// "e.g." and "Dr." end no sentence, nor does the "1." of a numbered list.
  private static func isNotAnEnd(_ sentence: ArraySlice<Character>) -> Bool {
    guard sentence.last == "." else { return false }
    let whole = String(sentence).trimmingCharacters(in: .whitespacesAndNewlines)
    let word = whole.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
    if abbreviations.contains(word) { return true }
    // The "1." of a numbered list is a whole sentence of its own, one to three digits long.
    return word == whole && word.count >= 2 && word.count < 5 && word.dropLast().allSatisfy(\.isNumber)
  }

  private static func keep(_ sentence: String, in out: inout [String]) {
    let spoken = plain(sentence)
    if spoken.contains(where: { $0.isLetter || $0.isNumber }) { out.append(spoken) }
  }

  // MARK: Plain text

  /// The sentence with its markdown taken out, on one line.
  static func plain(_ text: String) -> String {
    var s = text
    let rules: [(String, String)] = [
      (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),  // links and images keep their words
      (#"https?://\S+"#, "a link"),
      (#"(?m)^\s*#{1,6}\s*"#, ""),  // heading marks
      (#"(?m)^\s*>\s?"#, ""),  // quotes
      (#"(?m)^\s*[-*+•]\s+"#, ""),  // bullets
      (#"(?m)^\s*\d{1,3}[.)]\s+"#, ""),  // numbered items
      (#"(?m)^[\s|:\-]+$"#, ""),  // table rules
      (#"\*\*|__|~~|`|\*"#, ""),  // emphasis and code marks
      (#"(?<!\w)_|_(?!\w)"#, ""),  // underscores that aren't inside a word
      (#"\|"#, ", "),  // table bars
      (#"\s+"#, " "),
    ]
    for (pattern, template) in rules {
      s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
