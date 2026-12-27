import ShellMarks
import UIKit

/// The margin down the left of an agent shell's terminal (backlog 042445; the Mac's
/// `ShellMarginView` in fx-macroscope's `Sources/MacsTerminal/` is the AppKit twin, and its
/// geometry is copied here rather than shared): beside each row, what the row is
/// (`ShellRowKinds.item`): the `sparkles` symbol an agent's command, `$` a person's, `›` a
/// prompt, the `exclamationmark.triangle` symbol error output, the `arrow.turn.down.right`
/// symbol a wrapped continuation, all in the tertiary label colour. Plain output has no mark.
/// A hairline in the separator colour parts the margin from the text.
///
/// It sits beside the terminal, not over it, so copying takes the text alone, and it takes
/// no touches. It follows the terminal's scrolling as the dim does (`TerminalWash`): its
/// bounds' origin is the wash's, and it draws row `i` (counted from the emulator's top row)
/// at `i × cellHeight`. On the alternate screen (a full-screen program) it draws nothing but
/// keeps its width, so the terminal doesn't jump.
final class ShellMarginView: UIView {
  /// The base gap: the edge to the glyph column, and the column to the hairline.
  static let gap: CGFloat = 6
  /// The hairline's width as the margin's width counts it (a retina pixel).
  static let hairlineLayoutWidth: CGFloat = 0.5

  private let kinds: ShellRowKinds?
  /// The font the marks are drawn in: 0.85 of the terminal's.
  let marksFont: UIFont
  /// The glyph column's width (that of `2>`); every mark is centred in it.
  let columnWidth: CGFloat
  /// From the hairline to the terminal's text: the base gap plus half the column's slack
  /// for a one-character mark (`$`), so the three visible gaps look equal at every size.
  let textGap: CGFloat
  /// The terminal's colour, row count and cell height, as of the last draw.
  var background: UIColor = .black
  var rows = 0
  var cellHeight: CGFloat = 0

  /// Where the hairline sits.
  var hairlineX: CGFloat { Self.gap * 2 + columnWidth }
  /// The margin's whole width: the terminal starts this far right.
  var width: CGFloat { hairlineX + Self.hairlineLayoutWidth + textGap }

  init(kinds: ShellRowKinds?, terminalFont: UIFont) {
    self.kinds = kinds
    let font = Self.markerFont(terminalSize: terminalFont.pointSize)
    marksFont = font
    columnWidth = ceil(("2>" as NSString).size(withAttributes: [.font: font]).width)
    let glyphWidth = ("$" as NSString).size(withAttributes: [.font: font]).width
    textGap = Self.gap + max(0, columnWidth - glyphWidth) / 2
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isOpaque = true
    isAccessibilityElement = false
    contentMode = .redraw
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not from a nib") }

  /// The marks' font for a terminal font of `terminalSize` points.
  static func markerFont(terminalSize: CGFloat) -> UIFont {
    UIFont.monospacedSystemFont(ofSize: max(8, terminalSize * 0.85), weight: .regular)
  }

  /// A symbol sized to the marker font, tinted `color`.
  static func symbolImage(_ name: String, font: UIFont, color: UIColor) -> UIImage? {
    let configuration = UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
    return UIImage(systemName: name, withConfiguration: configuration)?
      .withTintColor(color, renderingMode: .alwaysOriginal)
  }

  override func draw(_ rect: CGRect) {
    background.setFill()
    UIRectFill(bounds)
    guard let kinds, !kinds.onAlternateScreen else { return }
    UIColor.separator.setFill()
    UIRectFill(CGRect(x: hairlineX, y: bounds.minY, width: 1 / max(1, contentScaleFactor), height: bounds.height))
    guard cellHeight > 0, rows > 0 else { return }
    let color = UIColor.tertiaryLabel
    let shown = TerminalWash.visibleRows(originY: bounds.minY, height: bounds.height, cellHeight: cellHeight)
    for index in shown {
      guard let item = kinds.item(visibleRow: index) else { continue }
      let rowTop = CGFloat(index) * cellHeight
      switch item {
      case .symbol(let name):
        guard let image = Self.symbolImage(name, font: marksFont, color: color) else { continue }
        let size = image.size
        image.draw(
          in: CGRect(
            x: Self.gap + (columnWidth - size.width) / 2, y: rowTop + (cellHeight - size.height) / 2,
            width: size.width, height: size.height))
      case .glyph(let text):
        let attributes: [NSAttributedString.Key: Any] = [.font: marksFont, .foregroundColor: color]
        let glyph = text as NSString
        let size = glyph.size(withAttributes: attributes)
        glyph.draw(
          at: CGPoint(x: Self.gap + (columnWidth - size.width) / 2, y: rowTop + (cellHeight - size.height) / 2),
          withAttributes: attributes)
      }
    }
  }
}

/// Where the terminal and the margin sit in `TerminalContainer` (the design's two layouts):
/// pure arithmetic, so the tests check it without a view.
enum TerminalMarginLayout {
  /// Pinned: the one scale that fits the margin and the pinned grid side by side (never
  /// above 1).
  static func pinnedScale(bounds: CGSize, grid: CGSize, margin: CGFloat) -> CGFloat {
    guard grid.width + margin > 0, grid.height > 0 else { return 1 }
    return min(1, bounds.width / (grid.width + margin), bounds.height / grid.height)
  }

  /// What the screen would hold, for Take Control: the columns left beside the margin.
  static func fit(bounds: CGSize, cell: CGSize, margin: CGFloat) -> (rows: Int, cols: Int) {
    guard cell.width > 0, cell.height > 0 else { return (0, 0) }
    return (Int(bounds.height / cell.height), Int(max(0, bounds.width - margin) / cell.width))
  }

  /// The content view's frame (the terminal and its washes), right of a margin `margin`
  /// wide drawn at `scale`.
  static func contentFrame(bounds: CGSize, margin: CGFloat, scale: CGFloat) -> CGRect {
    let left = margin * scale
    return CGRect(x: left, y: 0, width: max(0, bounds.width - left), height: bounds.height)
  }
}
