import UIKit
import XCTest

/// The usage strip under the macrospace screen's filter row (022955, arch design
/// `2026-12-11-022955-isos-provider-spend-strip-design.md`): the grey placeholder until a
/// session reports figures, then the limiting window; one line, pinned under the filter row
/// as the title collapses, at the default and the largest text size; a tap opens Providers.
/// A screenshot of each state.
@MainActor
final class UsageStripUITests: DemoUITestCase {
  private var strip: XCUIElement { app.descendants(matching: .any)["usage-strip"].firstMatch }

  /// What the strip says: its label and value (a link around it may fold them into its own).
  private var stripText: String { "\(strip.label) \(strip.value as? String ?? "")" }

  private func attach(_ name: String) {
    let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// The strip is on screen, one line (44 to 60 pt at the default size: a comfortable tap
  /// target, 144916), and under the navigation bar.
  private func assertPinned(_ message: String, maxHeight: CGFloat = 60) {
    XCTAssertTrue(
      eventually { self.onScreen(self.strip) || self.stripFrameIsSet(maxHeight: maxHeight) },
      "\(message): the strip is on screen")
    let frame = strip.frame
    let bar = app.navigationBars.firstMatch.frame
    XCTAssertLessThanOrEqual(frame.height, maxHeight, "\(message): one line, \(frame)")
    XCTAssertGreaterThanOrEqual(frame.height, 44 - 1, "\(message): a 44 pt tap target, \(frame)")
    XCTAssertGreaterThanOrEqual(frame.minY, bar.maxY - 1, "\(message): under the navigation bar (\(frame), bar \(bar))")
    let window = app.windows.firstMatch.frame
    XCTAssertGreaterThanOrEqual(frame.minX, window.minX - 1, "\(message): inside the window's left edge (\(frame), window \(window))")
    XCTAssertLessThanOrEqual(frame.maxX, window.maxX + 1, "\(message): inside the window's right edge (\(frame), window \(window))")
  }

  /// The placeholder has no bar or tint of its own, so any blue in it is the link's accent
  /// colour leaking into the words (the reviewer's finding on 022955: dim link blue on black).
  private func assertNoBlue(_ message: String) {
    guard let image = UIImage(data: strip.screenshot().pngRepresentation)?.cgImage,
      let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
    else { return XCTFail("\(message): no pixels to read") }
    let perPixel = image.bitsPerPixel / 8
    XCTAssertGreaterThanOrEqual(perPixel, 3, message)
    var blue = 0
    var lit = 0
    for y in 0..<image.height {
      for x in 0..<image.width {
        let p = bytes + y * image.bytesPerRow + x * perPixel
        // BGRA or RGBA: compare the two ends of the first three bytes.
        let (a, b, c) = (Int(p[0]), Int(p[1]), Int(p[2]))
        let (r, g, bl) = image.bitmapInfo.contains(.byteOrder32Little) ? (c, b, a) : (a, b, c)
        if max(r, g, bl) > 24 { lit += 1 }
        // Dim link blue on black is about (0, 60, 130): any bluish pixel counts, grey never is.
        if bl > 24, bl > r + 16, bl > g + 8 { blue += 1 }
      }
    }
    XCTAssertGreaterThan(lit, 0, "\(message): the words are drawn")
    XCTAssertEqual(blue, 0, "\(message): \(blue) blue pixels in the words")
  }

  private func stripFrameIsSet(maxHeight: CGFloat) -> Bool {
    guard let frame = try? strip.snapshot().frame, let window = try? app.windows.firstMatch.snapshot().frame
    else { return false }
    return !frame.isEmpty && window.contains(frame)
  }

  /// No figures at first (the placeholder, grey), then the figures once an agent reports them;
  /// pinned under the filter bar while the title collapses; a tap opens Providers.
  func testTheStripShowsThePlaceholderThenTheFiguresAndStaysPinned() {
    launch()
    waitFor(strip)
    XCTAssertTrue(stripText.contains("Usage limits"), stripText)
    XCTAssertTrue(eventually { self.stripText.contains("No usage figures yet") }, stripText)
    assertPinned("at rest, no figures")
    assertNoBlue("the placeholder is grey, not link blue")
    attach("strip-0-no-figures")

    openAgent("Phone notifications")
    backToWindow()
    waitFor(app.navigationBars["fx-agents"])
    XCTAssertTrue(
      eventually { self.stripText.contains("Weekly 83%") }, "the figures: \(stripText)")
    XCTAssertTrue(hasLargeTitle("fx-agents"), "large at rest")
    assertPinned("at rest, figures")
    attach("strip-1-figures")

    let list = app.collectionViews.firstMatch
    let button = app.navigationBars["fx-agents"].buttons.firstMatch
    let isLarge = { self.largeTitleText("fx-agents", below: button) != nil }
    for _ in 0..<4 where isLarge() { scrollDown(list) }
    XCTAssertTrue(eventually { !isLarge() }, "the title collapsed")
    assertPinned("collapsed")
    attach("strip-2-collapsed")

    for _ in 0..<6 where !isLarge() { scrollUp(list) }
    XCTAssertTrue(eventually { isLarge() }, "large again")
    strip.tap()
    waitFor(app.navigationBars["Providers"])
  }

  /// The largest text size: the strip stays one line (as tall as the text, no taller than
  /// three times the default), on screen and under the bar, at rest and collapsed.
  func testTheStripStaysOneLineAtTheLargestTextSize() {
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    let shared = app!
    addTeardownBlock {
      shared.launchArguments = []
      shared.terminate()
    }
    launch(fresh: true)
    waitFor(strip)
    assertPinned("largest, no figures", maxHeight: 120)
    assertNoBlue("largest, the placeholder is grey")
    attach("strip-largest-no-figures")
    openAgent("Phone notifications")
    backToWindow()
    XCTAssertTrue(
      eventually { self.stripText.contains("Weekly") }, "the figures: \(stripText)")
    assertPinned("largest, at rest", maxHeight: 120)
    attach("strip-largest-0-rest")
    let list = app.collectionViews.firstMatch
    for _ in 0..<3 { scrollDown(list) }
    assertPinned("largest, scrolled", maxHeight: 120)
    attach("strip-largest-1-scrolled")
  }
}
