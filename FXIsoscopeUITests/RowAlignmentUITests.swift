import UIKit
import XCTest

/// The + menus in the status column at the right (1.32.0, the user, 12 Nov), and an agent's row
/// leading with its state icon (isos-3, item 184507: the right-hand status icon went), in
/// every level of the filter bar. The icon is inside its row's one accessibility element, so
/// the test finds both by their pixels: the blue in the + (the accent colour) and in an idle
/// agent's sparkle (light blue).
@MainActor
final class RowAlignmentUITests: DemoUITestCase {
  func testThePlusMenusSitRightAndTheAgentsIconLeads() throws {
    for view in ["All files", "Active agents", "All agents"] {
      // A new root for each, its list at the top: `reveal` scrolls only down, and the last
      // view's scroll left the + above the screen (regression run 071628).
      launch()
      pickView(view)
      let plus = app.buttons.matching(
        NSPredicate(format: "label BEGINSWITH 'New Agent in' AND label CONTAINS 'fx-microharness'")
      ).firstMatch
      let terminal = row("Release notes")
      // Each measured as soon as it is revealed, once drawn (not in the first frame it
      // exists): the list no longer fits both on one screen, and revealing the row can scroll
      // the + away (regression run 071628). Only their x positions are compared.
      var plusBlue: ClosedRange<CGFloat>?
      var rowBlue: ClosedRange<CGFloat>?
      reveal(plus)
      _ = eventually(3) {
        plusBlue = Self.blueSpan(plus)
        return plusBlue != nil
      }
      // An agent in a folder is a level down in the tree views (item 145158): All Agents
      // lists it on the hub.
      reveal(terminal, agent: true)
      _ = eventually(3) {
        rowBlue = Self.blueSpan(terminal)
        return rowBlue != nil
      }
      let plusSpan = try XCTUnwrap(plusBlue, "no blue in the + (\(view))")
      let rowSpan = try XCTUnwrap(rowBlue, "no blue icon in the row (\(view))")
      let middle = terminal.frame.midX
      // The row's blue reaches the conversation bubble at the right (item 093928), so the
      // icon is the leftmost of it.
      XCTAssertGreaterThan(plusSpan.lowerBound, middle, "the + at the right (\(view))")
      XCTAssertLessThan(rowSpan.lowerBound, middle, "the agent's icon leads its row (\(view))")
      // isos/reviewer: nothing blue in the agent row's status column, under the +.
      XCTAssertLessThan(rowSpan.upperBound, plusSpan.lowerBound, "nothing blue under the + (\(view))")
    }
  }

  /// The horizontal centre, in screen points, of the element's blue pixels; nil for none.
  static func blueCentreX(_ element: XCUIElement) -> CGFloat? {
    blue(in: element)?.centre
  }

  /// The leftmost to the rightmost of the element's blue pixels, in screen points; nil for
  /// none.
  static func blueSpan(_ element: XCUIElement) -> ClosedRange<CGFloat>? {
    blue(in: element)?.span
  }

  private static func blue(in element: XCUIElement) -> (centre: CGFloat, span: ClosedRange<CGFloat>)? {
    let frame = element.frame
    guard let image = element.screenshot().image.cgImage, frame.width > 0 else { return nil }
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var sum = 0
    var count = 0
    var low = width
    var high = -1
    for y in 0..<height {
      for x in 0..<width {
        let at = (y * width + x) * 4
        let red = Int(pixels[at])
        let green = Int(pixels[at + 1])
        let blue = Int(pixels[at + 2])
        if blue > 150 && blue > red + 60 && blue > green + 20 {
          sum += x
          count += 1
          low = min(low, x)
          high = max(high, x)
        }
      }
    }
    guard count > 0 else { return nil }
    let scale = CGFloat(width) / frame.width
    let centre = frame.minX + CGFloat(sum) / CGFloat(count) / scale
    let span = (frame.minX + CGFloat(low) / scale)...(frame.minX + CGFloat(high) / scale)
    return (centre, span)
  }
}
