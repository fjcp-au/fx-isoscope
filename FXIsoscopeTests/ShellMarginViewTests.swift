import ShellMarks
import ShellMarksSwiftTerm
import SwiftTerm
import Testing
import UIKit

@testable import FXIsoscope

/// The shell margin's drawing and geometry on the phone (backlog 042445), ported from
/// fx-macroscope's `ShellMarginViewTests`; the marks and the row tagging are tested in
/// fx-scopekit. Plus where the terminal sits beside the margin, and the fit it leaves.
@MainActor
struct ShellMarginViewTests {
  private static func mark(_ payload: String) -> String { "\u{1B}]7717;\(payload)\u{07}" }

  @Test func theSymbolsAreImages() {
    let font = ShellMarginView.markerFont(terminalSize: 12)
    for name in ["sparkles", "exclamationmark.triangle", "arrow.turn.down.right"] {
      #expect(ShellMarginView.symbolImage(name, font: font, color: .tertiaryLabel) != nil, "\(name)")
    }
  }

  /// The three visible gaps of a one-character mark (`$`), by the fonts, at several sizes:
  /// the edge to the glyph, the glyph to the hairline, the hairline to the text.
  @Test func theThreeVisibleGapsLookEqualAtEveryFontSize() {
    for size in [9.0, 11, 13, 16, 24] {
      let margin = ShellMarginView(
        kinds: nil, terminalFont: UIFont.monospacedSystemFont(ofSize: size, weight: .regular))
      let glyph = ("$" as NSString).size(withAttributes: [.font: margin.marksFont]).width
      let inset = (margin.columnWidth - glyph) / 2
      let edgeToGlyph = ShellMarginView.gap + inset
      let glyphToHairline = margin.hairlineX - (ShellMarginView.gap + inset + glyph)
      let hairlineToText = margin.width - (margin.hairlineX + ShellMarginView.hairlineLayoutWidth)
      #expect(abs(edgeToGlyph - glyphToHairline) < 1, "size \(size)")
      #expect(abs(edgeToGlyph - hairlineToText) < 1, "size \(size)")
    }
  }

  /// Drawn offscreen: the hairline is inked one gap after the glyph column, with the
  /// background either side of it and before the glyph; a person's command shows `$`.
  @Test func theHairlineSitsOneGapAfterTheColumn() throws {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let emulator = try #require(view.reflectedTerminal)
    let kinds = ShellRowKinds.attach(to: emulator)
    view.resize(cols: 40, rows: 8)
    view.feed(text: Self.mark("kind=command;origin=human") + "ls\r\n")
    kinds.sync()
    #expect(kinds.item(visibleRow: 0) == .glyph("$"))
    let margin = ShellMarginView(kinds: kinds, terminalFont: view.font)
    margin.background = .black
    margin.rows = 8
    margin.cellHeight = 20
    margin.bounds = CGRect(x: 0, y: 0, width: margin.width, height: 160)
    margin.contentScaleFactor = 2
    let scale: CGFloat = 2
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.opaque = true
    let image = UIGraphicsImageRenderer(size: margin.bounds.size, format: format).image { _ in
      margin.draw(margin.bounds)
    }
    let pixels = try #require(Pixels(image))
    let background = pixels.at(x: 0, y: pixels.height - 1)
    func inked(_ x: Int) -> Bool { (0..<pixels.height).contains { pixels.at(x: x, y: $0) != background } }
    let hairlineX = Int(margin.hairlineX * scale)
    #expect(inked(hairlineX))
    #expect(!inked(hairlineX - 1))
    #expect(!inked(hairlineX + Int(2 * scale)))
    #expect(!inked(Int(scale * (ShellMarginView.gap - 1))))
    // The `$` is drawn in its column.
    #expect((Int(ShellMarginView.gap * scale)..<hairlineX - 1).contains { inked($0) })
  }

  /// Nothing but the background on the alternate screen, at the same width.
  @Test func theAlternateScreenDrawsNoMarksButKeepsTheWidth() throws {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let emulator = try #require(view.reflectedTerminal)
    let kinds = ShellRowKinds.attach(to: emulator)
    view.resize(cols: 40, rows: 8)
    let before = ShellMarginView(kinds: kinds, terminalFont: view.font).width
    view.feed(text: "\u{1B}[?1049h")
    kinds.sync()
    #expect(kinds.onAlternateScreen)
    let margin = ShellMarginView(kinds: kinds, terminalFont: view.font)
    #expect(margin.width == before)
    margin.background = .black
    margin.rows = 8
    margin.cellHeight = 20
    margin.bounds = CGRect(x: 0, y: 0, width: margin.width, height: 160)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    format.opaque = true
    let image = UIGraphicsImageRenderer(size: margin.bounds.size, format: format).image { _ in
      margin.draw(margin.bounds)
    }
    let pixels = try #require(Pixels(image))
    let background = pixels.at(x: 0, y: 0)
    #expect((0..<pixels.width).allSatisfy { x in (0..<pixels.height).allSatisfy { pixels.at(x: x, y: $0) == background } })
  }

  // MARK: The layout beside the margin

  /// The fit sent for Take Control counts only the columns left beside the margin.
  @Test func theFitCountsTheColumnsLeftBesideTheMargin() {
    let cell = CGSize(width: 8, height: 16)
    let without = TerminalMarginLayout.fit(bounds: CGSize(width: 400, height: 320), cell: cell, margin: 0)
    #expect(without.cols == 50)
    #expect(without.rows == 20)
    let with = TerminalMarginLayout.fit(bounds: CGSize(width: 400, height: 320), cell: cell, margin: 30)
    #expect(with.cols == 46)  // 370 / 8
    #expect(with.rows == 20)
    #expect(TerminalMarginLayout.fit(bounds: CGSize(width: 20, height: 320), cell: cell, margin: 30).cols == 0)
  }

  /// Pinned: one scale fits the margin and the grid together, never above 1; the content
  /// starts at the margin's scaled width.
  @Test func pinnedTheMarginAndTheGridShareOneScale() {
    let bounds = CGSize(width: 400, height: 600)
    #expect(TerminalMarginLayout.pinnedScale(bounds: bounds, grid: CGSize(width: 300, height: 200), margin: 30) == 1)
    let scale = TerminalMarginLayout.pinnedScale(bounds: bounds, grid: CGSize(width: 770, height: 200), margin: 30)
    #expect(scale == 0.5)  // 400 / 800
    let frame = TerminalMarginLayout.contentFrame(bounds: bounds, margin: 30, scale: scale)
    #expect(frame == CGRect(x: 15, y: 0, width: 385, height: 600))
    // The scaled margin and grid fill the width exactly.
    #expect(frame.minX + 770 * scale == 400)
  }

  /// Following: the terminal fills the width less the margin; with no margin, all of it.
  @Test func followingTheTerminalStartsRightOfTheMargin() throws {
    let watch = HarnessTerminalWatch(session: "s1", shell: "1") { _, _ in }
    let container = TerminalContainer(watch: watch, margin: true)
    container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
    container.layoutIfNeeded()
    let width = ShellMarginView(kinds: nil, terminalFont: container.terminal.font).width
    let content = try #require(container.terminal.superview)
    #expect(content !== container)
    #expect(abs(content.frame.minX - width) < 0.001)
    #expect(abs(container.terminal.bounds.width - (390 - width)) < 0.001)
    let plain = TerminalContainer(watch: HarnessTerminalWatch(session: "s1") { _, _ in })
    plain.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
    plain.layoutIfNeeded()
    #expect(plain.terminal.superview?.frame.minX == 0)
    #expect(plain.terminal.bounds.width == 390)
  }
}

/// An image's pixels as RGBA bytes, to compare.
private struct Pixels {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  init?(_ image: UIImage) {
    guard let cg = image.cgImage else { return nil }
    let (width, height) = (cg.width, cg.height)
    self.width = width
    self.height = height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    bytes = data
  }

  /// The pixel at (`x`, `y`) as RGBA.
  func at(x: Int, y: Int) -> [UInt8] {
    let index = (y * width + x) * 4
    return Array(bytes[index..<index + 4])
  }
}
