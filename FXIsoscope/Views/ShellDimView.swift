import ShellMarks
import ShellMarksSwiftTerm
import SwiftTerm
import UIKit

/// Dims the rows of a filtered `run-shell` command the model wasn't sent (arch's
/// `docs/shell-filter-design.md`; the Mac's `ShellDimView` is the AppKit twin): a
/// translucent wash of the terminal's own background over each such row. It takes no touches
/// and is a sibling over the terminal, not inside it (SwiftTerm's view is a scroll view, and a
/// subview would scroll away), so selecting and copying are unaffected. Unfiltered commands,
/// and shells that send no marks, are never dimmed. The margin's marks are `ShellMarginView`'s.
/// It follows the terminal's scrolling (`TerminalWash`): until 1.150.0 it took the scroll
/// view's bounds, whose origin is the scroll offset, and drew as if from the top, so the
/// dimmed rows sat in the wrong place as a band the text scrolled under (arch backlog
/// 20261123212225).
final class ShellDimView: UIView {
  /// How much of the background covers a dimmed row.
  static let strength: CGFloat = 0.6

  private let kinds: ShellRowKinds
  /// The terminal's colour, row count and cell height, as of the last draw.
  var background: UIColor = .black
  var rows = 0
  var cellHeight: CGFloat = 0

  init(kinds: ShellRowKinds) {
    self.kinds = kinds
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isOpaque = false
    backgroundColor = .clear
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not from a nib") }

  /// The screen rows (0 at the top of the view) to dim, with the tagger's say-so.
  static func dimmedRows(_ kinds: ShellRowKinds, rows: Int) -> [Int] {
    dimmedRows(kinds, in: 0..<max(0, rows))
  }

  /// The rows of `range` (counted from the emulator's top row, `yDisp`; a row partly in
  /// view above it is -1) to dim, with the tagger's say-so.
  static func dimmedRows(_ kinds: ShellRowKinds, in range: Range<Int>) -> [Int] {
    guard !range.isEmpty, !kinds.onAlternateScreen else { return [] }
    return range.filter { kinds.isDimmed(visibleRow: $0) }
  }

  override func draw(_ rect: CGRect) {
    guard cellHeight > 0, rows > 0 else { return }
    background.withAlphaComponent(Self.strength).setFill()
    let shown = TerminalWash.visibleRows(
      originY: bounds.minY, height: bounds.height, cellHeight: cellHeight)
    for index in Self.dimmedRows(kinds, in: shown) {
      UIRectFill(CGRect(x: 0, y: CGFloat(index) * cellHeight, width: bounds.width, height: cellHeight))
    }
  }
}

/// Where a wash over SwiftTerm's iOS view draws (the dim and the flash). That view is a
/// scroll view: content row `r` (the emulator's buffer line, from its first kept one) is
/// drawn at `r × cellHeight`, its bounds' origin is its scroll offset, and the emulator's
/// top row (`yDisp`) is the one the offset is on, give or take part of a row while a finger
/// drags, or more while a fling coasts. A wash draws row `i` (counted from `yDisp`) at
/// `i × cellHeight`, so its bounds' origin is the offset less `yDisp`'s rows: then each
/// row lands on the terminal's own, wherever it is scrolled.
enum TerminalWash {
  /// The wash's bounds origin: the terminal's scroll offset, less its top row's.
  static func originY(contentOffset: CGFloat, topRow: Int, cellHeight: CGFloat) -> CGFloat {
    guard cellHeight > 0 else { return 0 }
    return contentOffset - CGFloat(topRow) * cellHeight
  }

  /// The rows (counted from the top row) a wash `height` high from `originY` shows, wholly
  /// or in part.
  static func visibleRows(originY: CGFloat, height: CGFloat, cellHeight: CGFloat) -> Range<Int> {
    guard cellHeight > 0, height > 0 else { return 0..<0 }
    let first = Int((originY / cellHeight).rounded(.down))
    let last = Int(((originY + height) / cellHeight).rounded(.up))
    return first..<max(first, last)
  }
}

extension TerminalView {
  /// The emulator the view owns. SwiftTerm doesn't expose it (only copies of its state and an
  /// asynchronous OSC observer), and the tagger must see a mark at the cursor row it arrives
  /// on, so it's found by reflection, as on the Mac. SwiftTerm is pinned to one version; nil,
  /// and no dimming, if a later one renames it.
  var reflectedTerminal: Terminal? {
    var mirror: Mirror? = Mirror(reflecting: self)
    while let current = mirror {
      for child in current.children where child.label == "terminal" {
        if let terminal = child.value as? Terminal { return terminal }
      }
      mirror = current.superclassMirror
    }
    return nil
  }
}
