import MacsSharedSwiftUI
import MacsSharedCore
import SwiftUI

/// A Markdown file, drawn as a page: the shared transcript's blocks (`TranscriptBlockView`) with a document's
/// headings, its pictures (asked for through `image`), and links handed to `open`.
/// (In fx-scopekit until 2.0.0; the phone's own copy now, following the text size.)
///
/// - **Pictures:** a relative source goes to `image`, which answers with the file's
///   bytes or nil. A web picture is never fetched: its alt text shows, as a link.
/// - **Links:** an `#anchor` scrolls to its heading; everything else goes to `open`
///   as the document wrote it (a web address, or a path relative to the document).
///   Every link is the standard blue (`StandardBlue`): the runs say so, and the tint is
///   set to it too, since a `Text` may draw a link in the tint (043612).
/// - **Reloads:** a new `markdown` redraws in place, the scroll position kept; a new
///   `revision` also asks for the pictures again.
/// - **Its place:** given `place`, the top block on show is kept on leaving, and the page
///   opens there again (scroll position memory).
struct MarkdownDocumentView: View {
  let markdown: String
  var textSize: Double = 15
  var revision: Int = 0
  var image: @MainActor (String) async -> Data? = { _ in nil }
  var open: @MainActor (String) -> Void = { _ in }
  /// Where the top block on show is kept between visits.
  var place: (memory: PlaceMemory<Int>, key: PlaceKey)? = nil

  /// The index of the top block on show.
  @State private var topBlock: Int?

  var body: some View {
    let blocks = MarkdownBlocks.parseDocument(markdown)
    let anchors = Self.anchors(of: blocks)
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
            view(of: block)
              .id(anchors[index] ?? "block-\(index)")
          }
        }
        .scrollTargetLayout()
        .frame(maxWidth: 820, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .center)
        .textSelection(.enabled)
        .environment(\.transcriptStyle, TranscriptStyle(bodySize: textSize))
        .tint(Color.standardBlue)
      }
      .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { ids in
        let indices = ids.compactMap { Self.index(of: $0, anchors: anchors) }
        if let top = indices.min() { topBlock = top }
      }
      .task {
        guard let place, let kept = place.memory.place(for: place.key), kept > 0,
          kept < blocks.count
        else { return }
        // After the first layout, or the scroll lands short of a block not yet measured.
        try? await Task.sleep(for: .milliseconds(150))
        proxy.scrollTo(anchors[kept] ?? "block-\(kept)", anchor: .top)
        topBlock = kept
      }
      .onDisappear {
        guard let place, let topBlock else { return }
        place.memory.set(topBlock, for: place.key)
      }
      .environment(
        \.openURL,
        OpenURLAction { url in
          let link = url.absoluteString
          if link.hasPrefix("#") {
            let anchor = String(link.dropFirst()).removingPercentEncoding ?? ""
            if anchors.values.contains(anchor) {
              withAnimation { proxy.scrollTo(anchor, anchor: .top) }
            }
          } else {
            open(link)
          }
          return .handled
        })
    }
  }

  @ViewBuilder private func view(of block: MarkdownBlock) -> some View {
    switch block.kind {
    case .heading(let level, _, let runs):
      // The heading's runs, so strikethrough, emphasis, code and links show as in a paragraph (175645).
      TranscriptRunView(runs: runs, size: Self.headingSize(level: level, size: textSize), weight: Self.headingWeight)
        .font(Self.font(level: level, size: textSize))
        .padding(.top, level <= 2 ? 8 : 2)
    case .image(let source, let alt):
      if Self.isLocal(source) {
        MarkdownPicture(source: source, alt: alt, revision: revision, load: image)
      } else {
        TranscriptBlockView(block: block)
      }
    default:
      TranscriptBlockView(block: block)
    }
  }

  /// Each heading block's anchor, by its index: its slug, with `-1`, `-2`… after a
  /// repeat, as GitHub numbers them.
  nonisolated static func anchors(of blocks: [MarkdownBlock]) -> [Int: String] {
    var anchors: [Int: String] = [:]
    var seen: [String: Int] = [:]
    for (index, block) in blocks.enumerated() {
      guard case .heading(_, let text, _) = block.kind else { continue }
      let slug = MarkdownBlocks.slug(text)
      let count = seen[slug, default: 0]
      seen[slug] = count + 1
      anchors[index] = count == 0 ? slug : "\(slug)-\(count)"
    }
    return anchors
  }

  /// The block index a scroll id names: `block-N`, or a heading's anchor.
  nonisolated static func index(of id: String, anchors: [Int: String]) -> Int? {
    if id.hasPrefix("block-"), let index = Int(id.dropFirst("block-".count)) { return index }
    return anchors.first { $0.value == id }?.key
  }

  /// Whether a picture's source is a file beside the document (asked for through the
  /// viewer), not an address with a scheme: those are never fetched.
  nonisolated static func isLocal(_ source: String) -> Bool {
    guard !source.hasPrefix("//"), !source.hasPrefix("#") else { return false }
    guard let colon = source.firstIndex(of: ":") else { return true }
    // A colon after the first `/` is part of a path, not a scheme's.
    return source[..<colon].contains("/")
  }

  /// A document's heading scale: a page's, larger than a transcript answer's.
  static func font(level: Int, size: Double) -> Font {
    .system(size: headingSize(level: level, size: size), weight: headingWeight)
  }

  /// A heading's weight: the one home, for its font and for its runs.
  static let headingWeight: Font.Weight = .bold

  /// A heading's point size: the text size, larger for the higher levels.
  static func headingSize(level: Int, size: Double) -> Double {
    switch level {
    case 1: size + 15
    case 2: size + 9
    case 3: size + 5
    case 4: size + 3
    default: size
    }
  }
}

/// One picture of a Markdown document: asked for when it appears and again on every
/// new revision; its alt text stands in until it comes, and when it can't be had.
private struct MarkdownPicture: View {
  let source: String
  let alt: String
  let revision: Int
  let load: @MainActor (String) async -> Data?

  @State private var picture: Picture?
  @State private var failed = false

  private struct Picture {
    let image: SwiftUI.Image
    let size: CGSize
  }

  private struct Key: Equatable {
    let source: String
    let revision: Int
  }

  var body: some View {
    Group {
      if let picture {
        picture.image
          .resizable()
          .scaledToFit()
          .frame(maxWidth: picture.size.width, alignment: .leading)
          .accessibilityLabel(alt)
      } else {
        Label(
          alt.isEmpty ? source : alt, systemImage: failed ? "photo.badge.exclamationmark" : "photo"
        )
        .foregroundStyle(.secondary)
      }
    }
    .task(id: Key(source: source, revision: revision)) {
      // The link is a URL's text: the path the viewer is asked for is its decoded form.
      let path = source.removingPercentEncoding ?? source
      let data = await load(path.split(separator: "#").first.map(String.init) ?? path)
      guard !Task.isCancelled else { return }
      if let made = data.flatMap(Self.picture) {
        picture = made
        failed = false
      } else {
        // The picture it had stays up over a reload that fails.
        failed = picture == nil
      }
    }
  }

  private static func picture(_ data: Data) -> Picture? {
    guard let image = UIImage(data: data), image.size.width > 0 else { return nil }
    return Picture(image: SwiftUI.Image(uiImage: image), size: image.size)
  }
}
