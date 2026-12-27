import Foundation
import Testing

@testable import FXIsoscope

/// The editor's own Markdown colours (`EditorMarkdownColours`): which spans a Markdown text
/// has, none overlapping and all inside the text.
struct EditorMarkdownColoursTests {
  private func spans(_ text: String) -> [(String, EditorMarkdownColours.Kind)] {
    let string = text as NSString
    return EditorMarkdownColours.spans(in: string).map { (string.substring(with: $0.range), $0.kind) }
  }

  private func has(_ text: String, _ piece: String, _ kind: EditorMarkdownColours.Kind) -> Bool {
    spans(text).contains { $0.0 == piece && $0.1 == kind }
  }

  @Test func headingsAreTitles() {
    let text = "# Design\n\nprose\n### Three *em*\n#hashtag\n"
    #expect(has(text, "# Design", .title))
    #expect(has(text, "### Three *em*", .title), "the heading's emphasis is the heading's")
    #expect(!spans(text).contains { $0.0.contains("hashtag") }, "no space: not a heading")
    #expect(!spans(text).contains { $0.1 == .emphasis })
  }

  @Test func markersQuotesAndBreaks() {
    let text = "- one\n* two\n+ three\n12. twelve\n- [x] done\n> quoted\n---\n"
    let markers = spans(text).filter { $0.1 == .marker }.map(\.0)
    #expect(markers == ["-", "*", "+", "12.", "- [x]", "> ", "---"])
  }

  @Test func codeFencesClaimTheirLines() {
    let text = "```swift\nlet a = *b* // # not\n```\nafter `x` and *y*\n"
    let found = spans(text)
    #expect(found.first?.0 == "```swift\nlet a = *b* // # not\n```")
    #expect(found.first?.1 == .code)
    #expect(has(text, "`x`", .code))
    #expect(has(text, "*y*", .emphasis))
    #expect(!found.contains { $0.1 == .title })
  }

  @Test func anUnclosedFenceRunsToTheEnd() {
    let text = "intro\n~~~\ncode *a*\n"
    #expect(has(text, "~~~\ncode *a*\n", .code))
  }

  @Test func linksAndEmphasis() {
    let text = "see [the doc](docs/a.md) and <https://x.au>, **bold**, __also__, _em_, 2 * 3 * 4\n"
    #expect(has(text, "(docs/a.md)", .link))
    #expect(has(text, "<https://x.au>", .link))
    #expect(has(text, "**bold**", .emphasis))
    #expect(has(text, "__also__", .emphasis))
    #expect(has(text, "_em_", .emphasis))
    #expect(!spans(text).contains { $0.0.contains("3") }, "spaced stars are not emphasis")
  }

  @Test func spansAreInOrderInsideTheTextAndNeverOverlap() {
    let text =
      "# T é\n- **a** `b` [c](d)\n> *e*\n```\nf\n```\n" + String(repeating: "x *y* ", count: 50)
    let found = EditorMarkdownColours.spans(in: text as NSString)
    #expect(!found.isEmpty)
    var end = 0
    for span in found {
      #expect(span.range.location >= end, "overlap at \(span.range)")
      #expect(span.range.length > 0)
      end = NSMaxRange(span.range)
    }
    #expect(end <= (text as NSString).length)
  }

  /// Near the colour limit (1 MiB) the spans come quickly: they're found again a moment
  /// after typing stops. The bound is loose, for a loaded Mac; a regex gone quadratic
  /// would be far past it.
  @Test func aLargeMarkdownTextIsQuick() {
    let section = "## Heading\n\n- item with **bold** and `code` and [a link](docs/x.md)\n> a quote, *em*\n\nPlain prose of a paragraph that runs on for a while, as prose does.\n\n```\nlet a = 1\n```\n\n"
    let text = String(repeating: section, count: (1 << 20) / section.utf8.count) as NSString
    let start = ContinuousClock.now
    let found = EditorMarkdownColours.spans(in: text)
    let took = ContinuousClock.now - start
    #expect(!found.isEmpty)
    #expect(found.count <= EditorMarkdownColours.maxSpans)
    #expect(took < .seconds(2), "spans of 1 MiB took \(took)")
  }

  @Test func plainTextHasNoSpans() {
    #expect(EditorMarkdownColours.spans(in: "" as NSString).isEmpty)
    #expect(EditorMarkdownColours.spans(in: "just prose, nothing marked.\n" as NSString).isEmpty)
  }
}
