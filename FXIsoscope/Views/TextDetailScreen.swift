import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI

/// A pushed detail screen for a transcript cell that has no tool call behind it (item 142116,
/// the new-look mockup): The user's message (with the editor's context, which the bubble leaves
/// out) and a compaction's summary. Large title, content in inset rounded cards, as the
/// tool-call screen (`ToolCallDetailScreen`) draws its own.
struct TextDetailScreen: View {
  let title: String
  /// The cards, top to bottom: a small heading and the text; `markdown` draws it as markdown.
  let cards: [Card]
  @Environment(\.transcriptStyle) private var style

  struct Card: Equatable {
    var heading: String
    var text: String
    var markdown = false
  }

  /// The user's message: his words, then the editor's context when the message carried one.
  static func messageCards(text: String, context: String?) -> [Card] {
    var cards = [Card(heading: "Message", text: text)]
    if let context, !context.isEmpty { cards.append(Card(heading: "Editor context", text: context)) }
    return cards
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: TranscriptLook.cardGap) {
        ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
          DetailCard(heading: card.heading) {
            if card.markdown {
              TranscriptMarkdownView(markdown: card.text)
            } else {
              Text(card.text).font(style.body)
            }
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .textSelection(.enabled)
    .detailPage(title: title)
    .accessibilityIdentifier("text-detail")
  }
}

/// One card of a detail screen (020349's card): a head band with the heading, then its content.
struct DetailCard<Content: View>: View {
  let heading: String
  @ViewBuilder var content: Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: TranscriptLook.cellRadius)
    VStack(alignment: .leading, spacing: 0) {
      Text(heading).font(.footnote.weight(.bold))
        .foregroundStyle(TranscriptLook.primaryInk)
        .padding(.horizontal, TranscriptLook.cellPadding)
        .frame(maxWidth: .infinity, minHeight: TranscriptLook.cardHeadHeight, alignment: .leading)
        .background(TranscriptLook.cardHeadFill)
        .accessibilityAddTraits(.isHeader)
      content
        .foregroundStyle(TranscriptLook.primaryInk)
        .padding(TranscriptLook.cellPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(TranscriptLook.cardFill)
    .clipShape(shape)
    .overlay { shape.strokeBorder(TranscriptLook.cardStroke, lineWidth: TranscriptLook.strokeWidth) }
  }
}

private struct OpenDetailEntryKey: EnvironmentKey {
  static let defaultValue: Int? = nil
}

extension EnvironmentValues {
  /// The entry of the call whose detail screen is open, nil for none: its cell is outlined.
  var openDetailEntry: Int? {
    get { self[OpenDetailEntryKey.self] }
    set { self[OpenDetailEntryKey.self] = newValue }
  }
}

extension View {
  /// A detail screen's page: the transcript column's dark background, and a large title.
  func detailPage(title: String) -> some View {
    background(TranscriptLook.columnFill.ignoresSafeArea())
      .environment(\.colorScheme, .dark)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.large)
  }
}
