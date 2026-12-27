import Foundation

/// Where a Markdown file's colours go in the phone's editor: the editor's own, light reading
/// of the Markdown (headings, list and quote markers, code, links, emphasis), drawn on the
/// main queue as rendering attributes, as the find highlights are. Not Neon's: its Markdown
/// grammar aborted the app (an Objective-C exception in `NSTextLayoutManager`'s
/// `addTemporaryAttribute`, from the plugin's `applyStyle`), so Neon never colours prose
/// (`EditorTextController.colourPlugin(for:)`).
///
/// - **Never overlapping:** each span claims its characters, in the order below, and a later
///   rule skips what is claimed (a heading's emphasis is the heading's; code is never read
///   as emphasis), so the spans can be drawn in one walk from the top.
/// - **Inside the text:** every span is within `text`'s length; the drawing checks again
///   against the view's.
enum EditorMarkdownColours {
  enum Kind: String, CaseIterable, Equatable {
    case title, marker, code, link, emphasis

    /// The Neon theme's token whose colour it takes, so prose and code match.
    var token: String {
      switch self {
      case .title: "text.title"
      case .marker: "punctuation.special"
      case .code: "text.literal"
      case .link: "string"
      case .emphasis: "keyword"
      }
    }
  }

  struct Span: Equatable {
    let range: NSRange
    let kind: Kind
  }

  /// The most spans drawn: more only slow the layout (the colour limits already cap the text).
  static let maxSpans = 20_000

  /// The rules, in the order they claim: the block-level ones first. Made for each reading
  /// (a few microseconds), so no regex is shared across threads.
  private static func rules() -> [(NSRegularExpression, Kind, group: Int)] {
    func rule(_ pattern: String, _ kind: Kind, group: Int = 0) -> (NSRegularExpression, Kind, group: Int) {
      // The patterns are constants: a bad one is a programming error, caught by the tests.
      (try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]), kind, group)
    }
    return [
      // A fenced code block, fences included, to its closing fence or the end of the text.
      rule(#"^[ \t]{0,3}(`{3,}|~{3,})[^\n]*(?:\n[\s\S]*?(?:\n[ \t]{0,3}\1[ \t]*(?=\n|\z)|\z)|\z)"#, .code),
      rule(#"^[ \t]{0,3}#{1,6}(?:[ \t][^\n]*)?$"#, .title),
      rule(#"^[ \t]{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#, .marker),
      rule(#"^[ \t]{0,3}>[> \t]*"#, .marker),
      rule(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])(?:[ \t]+\[[ xX]\])?(?=[ \t]|$)"#, .marker),
      rule(#"`[^`\n]+`"#, .code),
      rule(#"\[[^\]\n]*\](\([^)\n]*\))"#, .link, group: 1),
      rule(#"<https?://[^>\s]+>"#, .link),
      rule(#"\*\*[^*\n]+\*\*|__[^_\n]+__"#, .emphasis),
      rule(#"(?<![*\w])\*(?![\s*])[^*\n]+(?<!\s)\*(?![*\w])|(?<![_\w])_(?![\s_])[^_\n]+(?<!\s)_(?![_\w])"#, .emphasis),
    ]
  }

  /// The spans of `text`, by where they start, none overlapping.
  static func spans(in text: NSString) -> [Span] {
    let whole = NSRange(location: 0, length: text.length)
    var claimed = IndexSet()
    var found: [Span] = []
    let string = text as String  // bridged once, not once a rule
    for (regex, kind, group) in rules() {
      regex.enumerateMatches(in: string, options: [], range: whole) { match, _, stop in
        guard let match else { return }
        let range = match.range(at: group)
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= whole.length,
          !claimed.intersects(integersIn: range.location..<NSMaxRange(range))
        else { return }
        claimed.insert(integersIn: range.location..<NSMaxRange(range))
        found.append(Span(range: range, kind: kind))
        if found.count >= maxSpans { stop.pointee = true }
      }
      if found.count >= maxSpans { break }
    }
    return found.sorted { $0.range.location < $1.range.location }
  }
}
