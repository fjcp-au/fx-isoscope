import MacsSharedSwiftUI
import MicroProtocol
import SwiftUI
import UIKit

/// The long-press menu of a transcript row, or of one block of an answer: the Mac's copy
/// menu (FXMacroscope's static transcript, 23 Nov). On a block, the first item copies that
/// block (`TranscriptCopyText.block`: Copy Paragraph, Copy Code, …), then Copy Link for the
/// links it holds (one item, or a submenu naming each when there are several: a default,
/// not confirmed by the user, since a `Text` gives no long-press of its own to one link). Then
/// the row in full, named for its kind (Copy Answer, Copy Tool Call, …), and Copy from Here,
/// the row and everything after it. A tool call's line adds Show Call Details first, when
/// the screen can show it (utools-isos-2). No menu on a divider, or with no transcript.
///
/// The menu's title is scopekit's `TurnUsage.menuTitle`, shared with the Mac's right-click
/// menu (arch backlog 20261129012430): the row's date and time with its weekday
/// (`MicaTranscript.Entry.at`, live and replayed alike), and under it, for a turn's last row,
/// the turn's usage line (the row's `hover`) without its repeated end time; a row with
/// neither has no title.
///
/// The row's saved entry is looked up only when an item is chosen, so drawing the row reads
/// nothing of the transcript and doesn't redraw as entries arrive.
struct TranscriptCopyMenu: ViewModifier {
  let row: TranscriptRow
  let transcript: MicaTranscript?
  /// The block the menu hangs on; nil for the row's own menu.
  var block: MarkdownBlock? = nil
  /// When the row happened; nil for none.
  var at: Date? = nil
  /// Opens the detail screen on an entry's call; nil where there is no detail screen.
  var showCall: ((Int) -> Void)? = nil

  func body(content: Content) -> some View {
    if let transcript, let entry = row.entry {
      content.contextMenu {
        if let title = TurnUsage.menuTitle(at: at, hover: row.hover) {
          Section(title) { items(transcript, entry: entry) }
        } else {
          items(transcript, entry: entry)
        }
      }
    } else {
      content
    }
  }

  @ViewBuilder private func items(_ transcript: MicaTranscript, entry: Int) -> some View {
    if let showCall, block == nil, TranscriptCopyText.offersCallDetails(row) {
      Button("Show Call Details", systemImage: "wrench.and.screwdriver") {
        // The row trimmed since the menu opened shows nothing.
        if transcript.callDetail(forEntry: entry) != nil { showCall(entry) }
      }
    }
    if let block, let title = TranscriptCopyText.blockTitle(block) {
      Button(title, systemImage: "doc.on.doc") { copy(TranscriptCopyText.block(block)) }
    }
    if let block {
      let links = TranscriptCopyText.links(block)
      if links.count == 1, let link = links.first {
        Button("Copy Link", systemImage: "link") { copy(link) }
      } else if links.count > 1 {
        Menu("Copy Link", systemImage: "link") {
          ForEach(links, id: \.self) { link in
            Button(link) { copy(link) }
          }
        }
      }
    }
    Button(TranscriptCopyText.rowTitle(row), systemImage: "doc.text") {
      // A call's network line is its own words; any other row, its entry's text.
      if row.isExtraLine, let line = row.line {
        copy(line.text)
      } else {
        copy(TranscriptCopyText.content(entry, in: transcript).map {
          TranscriptCopyText.row($0, in: transcript)
        })
      }
    }
    Button("Copy from Here", systemImage: "arrow.down.doc") {
      copy(transcript.text(fromEntry: entry))
    }
  }

  /// Nothing found (the row trimmed since the menu opened) copies nothing.
  private func copy(_ text: String?) {
    guard let text else { return }
    UIPasteboard.general.string = text
  }
}

extension View {
  /// `TranscriptCopyMenu` on this row, or on one block of its answer.
  func transcriptCopyMenu(
    _ row: TranscriptRow, in transcript: MicaTranscript?, block: MarkdownBlock? = nil,
    at: Date? = nil, showCall: ((Int) -> Void)? = nil
  ) -> some View {
    modifier(
      TranscriptCopyMenu(row: row, transcript: transcript, block: block, at: at, showCall: showCall))
  }
}
