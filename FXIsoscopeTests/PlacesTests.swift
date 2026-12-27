import Foundation
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Scroll position memory (fx-agents-arch `2026-11-27-scroll-position-memory-design.md`):
/// the phone's stores, keyed by pairing, and the Markdown page's block ids.
@MainActor
struct PlacesTests {
  @Test func forgettingAPairingForgetsOnlyItsPlaces() {
    let places = Places()
    let gone = UUID()
    let kept = UUID()
    let file = "scopes/fx-isoscope:docs/notes.md"
    places.markdown.set(4, for: Places.key(gone, file))
    places.editors.set(120, for: Places.key(gone, file))
    places.viewers.set(ViewerPlace(x: 0, y: 300), for: Places.key(gone, file))
    places.transcripts.set(.following, for: Places.key(gone, "20261127-090000"))
    places.markdown.set(7, for: Places.key(kept, file))

    places.forget(pairing: gone)

    #expect(places.markdown.place(for: Places.key(gone, file)) == nil)
    #expect(places.editors.place(for: Places.key(gone, file)) == nil)
    #expect(places.viewers.place(for: Places.key(gone, file)) == nil)
    #expect(places.transcripts.place(for: Places.key(gone, "20261127-090000")) == nil)
    #expect(places.markdown.place(for: Places.key(kept, file)) == 7, "another Mac's stay")
  }

  @Test func aMarkdownBlockIsKnownByItsIndexOrItsHeadingsAnchor() {
    let anchors = [0: "title", 3: "usage"]
    #expect(MarkdownDocumentView.index(of: "block-5", anchors: anchors) == 5)
    #expect(MarkdownDocumentView.index(of: "usage", anchors: anchors) == 3)
    #expect(MarkdownDocumentView.index(of: "nowhere", anchors: anchors) == nil)
  }
}
