import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI
import Testing

@testable import FXIsoscope

/// The document view and the shared transcript blocks' pure helpers (scopekit 6.3.0's
/// `TranscriptBlockView`). The parser itself (and its tests) stays in scok.
@MainActor
struct MarkdownViewsTests {
  private func kinds(_ markdown: String) -> [MarkdownBlock.Kind] {
    MarkdownBlocks.parseDocument(markdown).map(\.kind)
  }

  @Test func onlyAFileBesideTheDocumentIsAskedFor() {
    #expect(MarkdownDocumentView.isLocal("images/a.png"))
    #expect(MarkdownDocumentView.isLocal("../a.png"))
    #expect(MarkdownDocumentView.isLocal("a/b:c.png"))
    #expect(!MarkdownDocumentView.isLocal("https://example.com/a.png"))
    #expect(!MarkdownDocumentView.isLocal("//example.com/a.png"))
    #expect(!MarkdownDocumentView.isLocal("data:image/png;base64,AAAA"))
    #expect(!MarkdownDocumentView.isLocal("file:///etc/passwd"))
  }

  @Test func taskListItemsDrawTheirBoxInPlaceOfTheBullet() {
    guard case .bulletList(let items) = kinds("- [x] done\n- [ ] to do\n- plain").first else {
      Issue.record("no list")
      return
    }
    #expect(items.map(\.checked) == [true, false, nil])
    #expect(items.map(TranscriptBlockView.bulletMarker) == ["☑", "☐", "•"])
  }

  @Test func aNumberedTaskItemKeepsItsNumberAndLeadsWithTheBox() {
    guard case .numberedList(let items) = kinds("1. [x] done\n2. plain").first else {
      Issue.record("no list")
      return
    }
    let rows = TranscriptBlockView.numbered(items)
    #expect(rows.map(\.marker) == ["1.", "2."])
    #expect(rows.map { $0.item.runs.map(\.text).joined() } == ["☑ done", "plain"])
  }

  @Test func repeatedHeadingsAreNumbered() {
    let blocks = MarkdownBlocks.parseDocument("# Notes\n\ntext\n\n## Notes\n\n## Other\n\n## Notes")
    #expect(
      MarkdownDocumentView.anchors(of: blocks) == [0: "notes", 2: "notes-1", 3: "other", 4: "notes-2"])
  }

  @Test func headingFontsFollowTheTextSize() {
    #expect(MarkdownDocumentView.font(level: 1, size: 20) != MarkdownDocumentView.font(level: 1, size: 15))
  }

  /// 175645: a heading keeps its inline styles; the document draws them from its runs.
  @Test func aHeadingDrawsStrikethroughAndKeepsItsPlainText() {
    guard case .heading(_, let text, let runs) = kinds("## Ship ~~it~~ **now**").first,
      case .heading(_, _, let italicRuns) = kinds("## Ship ~~it~~ *now*").first
    else {
      Issue.record("no heading")
      return
    }
    #expect(text == "Ship it now")
    let size = MarkdownDocumentView.headingSize(level: 2, size: 15)
    let weight = MarkdownDocumentView.headingWeight
    let segments = TranscriptRunView.segments(runs, style: TranscriptStyle(bodySize: 15), size: size, weight: weight)
    let struck = segments.filter { $0.text.runs.contains { $0.strikethroughStyle != nil } }
    #expect(struck.map { String($0.text.characters) } == ["it"])
    #expect(MarkdownDocumentView.anchors(of: MarkdownBlocks.parseDocument("## Ship ~~it~~ **now**")) == [0: "ship-it-now"])
    // An italic run keeps the heading's weight.
    let italic = TranscriptRunView.segments(italicRuns, style: TranscriptStyle(bodySize: 15), size: size, weight: weight)
    let italicFonts = italic.flatMap { $0.text.runs.compactMap(\.font) }
    #expect(italicFonts == [Font.system(size: size, weight: weight).italic()])
  }

  @Test func aHeadingsLinksAreOfferedByCopyLink() {
    let block = MarkdownBlocks.parseDocument("## See [x](https://a.b)")[0]
    #expect(TranscriptCopyText.links(block) == ["https://a.b"])
  }

  @Test func theGaugePlaceholderSaysWhenTheProviderReportsNone() {
    #expect(UsageGaugeView.placeholder(providerReports: false) == "This provider reports no usage figures")
    #expect(UsageGaugeView.placeholder(providerReports: nil) == "No usage figures yet")
    #expect(UsageGaugeView.placeholder(providerReports: true) == "No usage figures yet")
  }

  /// Every link is the standard blue (043612, the first check): in a paragraph, a list
  /// and a table, a transcript's answer and a document alike.
  @Test func everyLinkRunIsTheStandardBlue() {
    let markdown =
      "A [paragraph link](https://example.com/p).\n\n- A [list link](https://example.com/l)\n\n"
      + "| Step | Link |\n| --- | --- |\n| Ship | [table link](https://example.com/t) |\n"
    let style = TranscriptStyle(bodySize: 15)
    for blocks in [MarkdownBlocks.parse(markdown), MarkdownBlocks.parseDocument(markdown)] {
      let linked = Self.linkedRuns(blocks)
      #expect(linked.map { $0.runs.first?.text } == ["paragraph link", "list link", "table link"])
      for (runs, size) in linked {
        for segment in TranscriptRunView.segments(runs, style: style, size: size) {
          let colour: Color? = segment.text.foregroundColor
          #expect(segment.link != nil)
          #expect(colour == Color.standardBlue, "\(String(segment.text.characters))")
        }
      }
    }
  }

  /// Each block's linked runs, with the size it draws them at (a table's is the smaller
  /// one, as `TranscriptTableView` draws its cells).
  private static func linkedRuns(_ blocks: [MarkdownBlock]) -> [(runs: [MarkdownBlock.Run], size: Double?)] {
    let secondary = TranscriptStyle(bodySize: 15).secondarySize
    func links(_ runs: [MarkdownBlock.Run], _ size: Double?) -> [(runs: [MarkdownBlock.Run], size: Double?)] {
      let linked = runs.filter { $0.linkDestination != nil }
      return linked.isEmpty ? [] : [(linked, size)]
    }
    return blocks.flatMap { block -> [(runs: [MarkdownBlock.Run], size: Double?)] in
      switch block.kind {
      case .paragraph(let runs), .quote(let runs):
        return links(runs, nil)
      case .bulletList(let items), .numberedList(let items):
        return items.flatMap { links($0.runs, nil) + linkedRuns($0.nested) }
      case .table(let header, _, let rows):
        return (header + rows.flatMap { $0 }).flatMap { links($0, secondary) }
      default:
        return []
      }
    }
  }
}
