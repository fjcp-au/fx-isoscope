import EditorCore
import Foundation
import STTextView
import UIKit

/// The visualisation drawn over the text on a wide screen (the phone design's "iPad": drawing
/// over the text is the part the phone leaves out): a faint arrow across each tab, and a tag
/// after each line that ends other than the file's commonest way (`EditorEndings.marked`), as
/// the Mac draws them (`EditorVisualsView`). The invisible characters' red bars are
/// `EditorInvisibleBars`, always on.
///
/// - **Only what is in view:** the marks are for the lines in the text view's viewport, made
///   again when it scrolls (`contentOffset` is observed) or the text changes; each is a small
///   view in the text view's own space, taken from a pool.
/// - **Not interactive**, and not an accessibility element (the footer says the line endings).
@MainActor
final class EditorVisualMarks {
  /// The most of each kind drawn at a time.
  static let limit = 400
  /// A text longer than this (in UTF-16 units) gets none.
  static let sizeLimit = 2_000_000

  private let container = UIView()
  private var arrows: [EditorTabArrow] = []
  private var tags: [EditorEndingTag] = []
  private var observation: NSKeyValueObservation?
  private weak var textView: STTextView?
  private var text: NSString = ""
  private var endings = EditorEndings()
  private var scheduled = false

  /// Whether the marks are drawn (the screen's width decides).
  private(set) var isOn = false

  init() {
    container.isUserInteractionEnabled = false
    container.isAccessibilityElement = false
    container.accessibilityIdentifier = "editor-visual-marks"
  }

  func attach(to view: STTextView) {
    textView = view
    view.addSubview(container)
    observation = view.observe(\.contentOffset, options: []) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.schedule() }
    }
  }

  func detach() {
    observation = nil
    textView = nil
    container.removeFromSuperview()
    clear()
  }

  /// Turns the drawing on or off, and draws or clears.
  func setOn(_ on: Bool) {
    guard on != isOn else { return }
    isOn = on
    if on { schedule() } else { clear() }
  }

  /// The text changed (or was first read): `endings` are its counts.
  func refresh(text: NSString, endings: EditorEndings) {
    self.text = text
    self.endings = endings
    schedule()
  }

  /// One layout pass per run of the main loop, however many scrolls and changes asked.
  private func schedule() {
    guard isOn, !scheduled else { return }
    scheduled = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.scheduled = false
      self.layout()
    }
  }

  /// The tag's words: the ending's name, as the Mac's tag says it.
  static func tag(_ ending: EditorLineEnding) -> String { ending.rawValue }

  /// What the tag means, for VoiceOver and a help line.
  static func help(_ ending: EditorLineEnding, commonest: EditorLineEnding) -> String {
    "This line ends in \(ending.rawValue); most of the file's lines end in \(commonest.rawValue)"
  }

  /// The marks of `text` within `span` (whole lines): tabs, then endings, each capped.
  static func marks(
    _ text: NSString, in span: NSRange, endings: EditorEndings
  ) -> (tabs: [NSRange], endings: [(NSRange, EditorLineEnding)]) {
    guard text.length > 0, text.length <= sizeLimit else { return ([], []) }
    var tabs: [NSRange] = []
    var tagged: [(NSRange, EditorLineEnding)] = []
    for mark in EditorVisuals.marks(text, in: span, endings: endings.marked) {
      switch mark {
      case .tab(let range):
        if tabs.count < limit { tabs.append(range) }
      case .ending(let range, let ending):
        if tagged.count < limit { tagged.append((range, ending)) }
      case .invisible:
        break
      }
    }
    return (tabs, tagged)
  }

  private func layout() {
    guard isOn, let textView else { return }
    let layoutManager = textView.textLayoutManager
    let content = textView.textContentManager
    container.frame = CGRect(origin: .zero, size: textView.contentSize)
    guard text.length > 0,
      let viewport = layoutManager.textViewportLayoutController.viewportRange
    else {
      clear()
      return
    }
    let first = min(content.offset(from: content.documentRange.location, to: viewport.location), text.length)
    let last = min(content.offset(from: content.documentRange.location, to: viewport.endLocation), text.length)
    let span = text.paragraphRange(for: NSRange(location: first, length: max(0, last - first)))
    let inset = textView.textContainerInset
    let found = Self.marks(text, in: span, endings: endings)

    /// The first segment's frame of `range`, in the text view's layout.
    func frame(_ range: NSRange) -> CGRect? {
      guard let start = layoutManager.location(layoutManager.documentRange.location, offsetBy: range.location),
        let end = layoutManager.location(start, offsetBy: range.length),
        let textRange = NSTextRange(location: start, end: end)
      else { return nil }
      var found: CGRect?
      layoutManager.enumerateTextSegments(
        in: textRange, type: .standard, options: [.rangeNotRequired]
      ) { _, segment, _, _ in
        found = segment
        return false
      }
      return found
    }

    var tabFrames: [CGRect] = []
    for range in found.tabs {
      guard let rect = frame(range) else { continue }
      tabFrames.append(rect.offsetBy(dx: inset.left, dy: inset.top))
    }
    var tagFrames: [(String, CGRect, String)] = []
    for (range, ending) in found.endings {
      guard let caret = frame(NSRange(location: range.location, length: 1)) else { continue }
      let label = Self.tag(ending)
      tagFrames.append(
        (
          label,
          EditorEndingTag.rect(label, at: caret).offsetBy(dx: inset.left, dy: inset.top),
          Self.help(ending, commonest: endings.commonest)
        ))
    }

    while arrows.count > tabFrames.count { arrows.removeLast().removeFromSuperview() }
    while arrows.count < tabFrames.count {
      let arrow = EditorTabArrow()
      container.addSubview(arrow)
      arrows.append(arrow)
    }
    for (index, frame) in tabFrames.enumerated() { arrows[index].frame = frame }

    while tags.count > tagFrames.count { tags.removeLast().removeFromSuperview() }
    while tags.count < tagFrames.count {
      let tag = EditorEndingTag()
      container.addSubview(tag)
      tags.append(tag)
    }
    for (index, item) in tagFrames.enumerated() {
      tags[index].frame = item.1
      tags[index].show(item.0, help: item.2)
    }
  }

  private func clear() {
    arrows.forEach { $0.removeFromSuperview() }
    tags.forEach { $0.removeFromSuperview() }
    arrows = []
    tags = []
  }

  /// The marks drawn now, for tests: the arrows' frames and the tags' words.
  var drawn: (arrows: [CGRect], tags: [String]) {
    (arrows.map(\.frame), tags.map(\.words))
  }
}

/// A faint arrow across one tab's width.
final class EditorTabArrow: UIView {
  static let colour = UIColor.tertiaryLabel

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    backgroundColor = .clear
    isOpaque = false
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override func draw(_ rect: CGRect) {
    guard bounds.width >= 8 else { return }
    let y = (bounds.midY).rounded() + 0.5
    let start = bounds.minX + 2
    let end = bounds.maxX - 3
    let path = UIBezierPath()
    path.move(to: CGPoint(x: start, y: y))
    path.addLine(to: CGPoint(x: end, y: y))
    path.move(to: CGPoint(x: end - 3, y: y - 3))
    path.addLine(to: CGPoint(x: end, y: y))
    path.addLine(to: CGPoint(x: end - 3, y: y + 3))
    path.lineWidth = 1
    Self.colour.setStroke()
    path.stroke()
  }
}

/// The tag after a line that ends differently from the file's commonest line ending.
final class EditorEndingTag: UILabel {
  static let colour = UIColor.systemOrange
  static let font = UIFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold)

  /// Where a tag goes: just after the line's last character.
  static func rect(_ label: String, at caret: CGRect) -> CGRect {
    let size = (label as NSString).size(withAttributes: [.font: font])
    let height = min(size.height + 2, max(caret.height - 2, 8))
    return CGRect(
      x: caret.minX + 4, y: caret.midY - height / 2, width: size.width + 6, height: height)
  }

  private(set) var words = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    font = Self.font
    textColor = Self.colour
    textAlignment = .center
    backgroundColor = Self.colour.withAlphaComponent(0.15)
    layer.borderColor = Self.colour.withAlphaComponent(0.8).cgColor
    layer.borderWidth = 1
    layer.cornerRadius = 3
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityIdentifier = "editor-ending-tag"
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func show(_ label: String, help: String) {
    words = label
    text = label
    accessibilityLabel = help
  }
}
