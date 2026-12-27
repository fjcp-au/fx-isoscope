import SwiftUI
import UIKit

/// Briefly lights the lines of a command a transcript row led to: a translucent wash of the
/// accent colour that holds a moment, then fades (the Mac's `ShellFlashView` is the AppKit
/// twin, with the same times and strength). Like `ShellDimView` it takes no touches and is
/// a sibling over the terminal, so the terminal's bytes and its copied text are untouched.
@MainActor
final class ShellFlashView: UIView {
  /// Seconds the wash holds at full strength, then seconds it takes to fade.
  static let hold = 1.0
  static let fade = 1.0
  /// The wash's strongest alpha.
  static let strength: CGFloat = 0.30

  /// The flashed lines, as buffer lines of the terminal (the same top as `topRow`); nil when
  /// no flash shows.
  private(set) var rows: Range<Int>?
  /// How much of `strength` shows now, 0 to 1.
  private(set) var intensity = 0.0
  /// The buffer line at the top of the view now (the emulator's `yDisp`).
  var topRow: () -> Int = { 0 }
  /// The terminal's screen rows and cell height, as of the last layout.
  var screenRows = 0
  var cellHeight: CGFloat = 0

  private var fadeTask: Task<Void, Never>?

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isOpaque = false
    backgroundColor = .clear
    isAccessibilityElement = false
    accessibilityIdentifier = "shell-highlight"
    accessibilityLabel = "Highlighted command"
  }

  /// While lit it is an element, saying how many lines it lights (VoiceOver, and the UI
  /// tests' check of a row's reveal); otherwise it isn't one.
  private func updateAccessibility() {
    isAccessibilityElement = rows != nil
    accessibilityValue = rows.map { "\($0.count) lines" }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not from a nib") }

  /// How strong the wash is `seconds` after it began.
  static func intensity(at seconds: Double) -> Double {
    if seconds <= hold { return 1 }
    return max(0, 1 - (seconds - hold) / fade)
  }

  /// The screen rows (0 at the top of the view) the wash covers: `rows` clipped to the
  /// `screenRows` from buffer line `top`.
  static func screenRows(of rows: Range<Int>, top: Int, screenRows: Int) -> Range<Int> {
    shownRows(of: rows, top: top, visible: 0..<max(0, screenRows))
  }

  /// The rows (counted from buffer line `top`, as `TerminalWash` counts them) the wash
  /// covers: `rows` clipped to the `visible` ones.
  static func shownRows(of rows: Range<Int>, top: Int, visible: Range<Int>) -> Range<Int> {
    let first = max(rows.lowerBound, top + visible.lowerBound)
    let last = min(rows.upperBound, top + visible.upperBound)
    guard first < last else { return 0..<0 }
    return (first - top)..<(last - top)
  }

  /// Lights `rows` now, and fades them out.
  func flash(rows: Range<Int>) {
    fadeTask?.cancel()
    self.rows = rows
    intensity = 1
    updateAccessibility()
    setNeedsDisplay()
    let start = ContinuousClock.now
    fadeTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(40))
        guard let self, !Task.isCancelled else { return }
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        self.intensity = Self.intensity(at: seconds)
        if self.intensity <= 0 {
          self.rows = nil
          self.updateAccessibility()
        }
        self.setNeedsDisplay()
        if self.intensity <= 0 { return }
      }
    }
  }

  override func draw(_ rect: CGRect) {
    guard let rows, intensity > 0, cellHeight > 0, screenRows > 0 else { return }
    let visible = TerminalWash.visibleRows(
      originY: bounds.minY, height: bounds.height, cellHeight: cellHeight)
    let shown = Self.shownRows(of: rows, top: topRow(), visible: visible)
    guard !shown.isEmpty else { return }
    UIColor(Color.accentColor).withAlphaComponent(Self.strength * intensity).setFill()
    for row in shown {
      UIRectFillUsingBlendMode(
        CGRect(x: 0, y: CGFloat(row) * cellHeight, width: bounds.width, height: cellHeight), .normal)
    }
  }
}
