import EditorCore
import Foundation
import STTextView
import UIKit

/// The red bars over the invisible characters of a text (a zero-width space, a bidi control,
/// a non-breaking space: ones that draw nothing and may change what the text means), as the
/// Mac's editor marks them. Each bar is a thin view over the character, in the text view's
/// own space so it scrolls with the text; it is not interactive, and VoiceOver reads the
/// character's Unicode name from it.
///
/// A very large text, or a text with a great many of them, gets the first few hundred only:
/// the bars are a warning, not a map.
@MainActor
final class EditorInvisibleBars {
  /// The most bars drawn.
  static let limit = 300
  /// A text longer than this (in UTF-16 units) gets none: finding them reads all of it.
  static let sizeLimit = 2_000_000

  private let container = UIView()
  private var bars: [UIView] = []

  init() {
    container.isUserInteractionEnabled = false
    container.isAccessibilityElement = false
    container.accessibilityIdentifier = "editor-invisible-bars"
  }

  func attach(to textView: UIView) {
    textView.addSubview(container)
  }

  func detach() {
    container.removeFromSuperview()
    bars.forEach { $0.removeFromSuperview() }
    bars = []
  }

  /// The invisible characters of `text`, with where each is.
  static func invisibles(in text: NSString) -> [(NSRange, EditorInvisible)] {
    guard text.length > 0, text.length <= sizeLimit else { return [] }
    var found: [(NSRange, EditorInvisible)] = []
    for mark in EditorVisuals.marks(text, in: NSRange(location: 0, length: text.length), endings: []) {
      if case .invisible(let range, let invisible) = mark {
        found.append((range, invisible))
        if found.count >= limit { break }
      }
    }
    return found
  }

  /// Puts the bars where `text`'s invisible characters are, in `textView`'s layout.
  func refresh(textView: STTextView, text: NSString) {
    let found = Self.invisibles(in: text)
    container.frame = CGRect(origin: .zero, size: textView.contentSize)
    guard !found.isEmpty else {
      clear()
      return
    }
    let layout = textView.textLayoutManager
    let inset = textView.textContainerInset
    var frames: [(CGRect, String)] = []
    for (range, invisible) in found {
      guard let start = layout.location(layout.documentRange.location, offsetBy: range.location),
        let end = layout.location(start, offsetBy: range.length),
        let textRange = NSTextRange(location: start, end: end)
      else { continue }
      var frame: CGRect?
      layout.enumerateTextSegments(in: textRange, type: .standard, options: [.rangeNotRequired]) {
        _, segment, _, _ in
        frame = segment
        return false
      }
      guard let frame else { continue }
      frames.append(
        (
          CGRect(
            x: frame.minX + inset.left - 1, y: frame.minY + inset.top, width: 2,
            height: max(frame.height, 4)),
          invisible.help
        ))
    }
    while bars.count > frames.count { bars.removeLast().removeFromSuperview() }
    while bars.count < frames.count {
      let bar = UIView()
      bar.backgroundColor = UIColor.systemRed.withAlphaComponent(0.85)
      bar.isUserInteractionEnabled = false
      bar.isAccessibilityElement = true
      bar.accessibilityIdentifier = "editor-invisible-bar"
      container.addSubview(bar)
      bars.append(bar)
    }
    for (index, (frame, help)) in frames.enumerated() {
      bars[index].frame = frame
      bars[index].accessibilityLabel = help
    }
  }

  private func clear() {
    bars.forEach { $0.removeFromSuperview() }
    bars = []
  }
}
