import Foundation
import MacsSharedCore
import MicroProtocol

/// Where each screen was left, so a screen built again opens there (fx-agents-arch
/// `2026-11-27-scroll-position-memory-design.md`): scopekit's `PlaceMemory`, one store per
/// kind of place, each keyed by the pairing (`PlaceKey.scope`) and the item in it.
///
/// - **Transcripts:** by conversation id; following, or held at an entry
///   (`TranscriptPlace`, found again by time in a rebuilt transcript).
/// - **Web viewers:** by microspace and file path; the page's scroll and zoom (`ViewerPlace`).
/// - **Markdown documents:** by microspace and file path; the index of the first block on
///   screen.
/// - **Editors:** by microspace and file path; the character offset of the cursor.
///
/// In memory for the app's life, as on the Mac: a relaunch starts afresh. Removing a
/// pairing forgets its places.
@MainActor
final class Places {
  let transcripts = PlaceMemory<TranscriptPlace>()
  let viewers = PlaceMemory<ViewerPlace>()
  let markdown = PlaceMemory<Int>()
  let editors = PlaceMemory<Int>()

  /// The key for `item` (a conversation id, a path) on the pairing `pairing`.
  static func key(_ pairing: UUID, _ item: String) -> PlaceKey {
    PlaceKey(scope: pairing.uuidString, item: item)
  }

  /// Forgets every place kept for a removed pairing.
  func forget(pairing: UUID) {
    let scope = pairing.uuidString
    transcripts.removeAll(inScope: scope)
    viewers.removeAll(inScope: scope)
    markdown.removeAll(inScope: scope)
    editors.removeAll(inScope: scope)
  }
}
