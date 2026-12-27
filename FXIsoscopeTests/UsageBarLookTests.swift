import MacsShared
import MicroProtocol
import SwiftUI
import UIKit
import XCTest

@testable import FXIsoscope

/// The usage bars' fills (040516, fx-agents-arch's `2026-12-02-standard-blue-design.md`): a
/// normal bar is the standard blue, a warning orange and an error red, in light and dark, and
/// the white time-gone mark still shows on the blue. The bars are drawn alone, and the images
/// are kept for the user, with a normal bar as it was before (grey, `UsageGaugeView.colour`).
@MainActor
final class UsageBarLookTests: XCTestCase {
  private static let width: CGFloat = 200
  private static let scale: CGFloat = 4
  private static let share = 0.6
  private static let timeGone = 0.3

  func testANormalBarIsTheStandardBlueAndTheWarningsKeepTheirColours() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = UITraitCollection(userInterfaceStyle: style)
      let name = style == .light ? "light" : "dark"
      let before = try XCTUnwrap(Self.render(UsageGaugeView.colour(.normal), style: style))
      let beforeAttachment = XCTAttachment(image: before)
      beforeAttachment.name = "Usage bar, normal, before, \(name)"
      beforeAttachment.lifetime = .keepAlways
      add(beforeAttachment)
      let cases: [(String, Color, UIColor)] = [
        ("normal", UsageGaugeView.fill(.normal), StandardBlue.uiColor),
        ("warning", UsageGaugeView.fill(.warning), .systemOrange),
        ("error", UsageGaugeView.fill(.error), .systemRed),
        ("extra, normal", ExtraUsageView.fill(.normal), StandardBlue.uiColor),
      ]
      for (level, fill, colour) in cases {
        let image = try XCTUnwrap(Self.render(fill, style: style), "\(level), \(name)")
        let attachment = XCTAttachment(image: image)
        attachment.name = "Usage bar, \(level), \(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let used = try XCTUnwrap(Self.pixel(image, atShare: 0.45), "\(level), \(name)")
        let expected = Self.rgb(colour.resolvedColor(with: traits))
        XCTAssertTrue(
          Self.near(used, expected, within: 16),
          "the \(level) bar is \(used), not \(expected) (\(name))")
        if level == "normal" {
          // The mark is 1.5 pt wide: the reddest pixel within 2 pt either side of its place.
          let span = Int(2 * Self.scale)
          let mark = try XCTUnwrap(
            (-span...span).compactMap { Self.pixel(image, atShare: Self.timeGone, offset: $0) }
              .max { $0.r < $1.r })
          XCTAssertGreaterThan(
            Int(mark.r), Int(used.r) + 80, "the time-gone mark \(mark) shows on the blue \(used) (\(name))")
        }
      }
    }
  }

  /// A bar `width` wide over the app's background for `style`, at `scale`.
  private static func render(_ fill: Color, style: UIUserInterfaceStyle) -> UIImage? {
    let scheme: ColorScheme = style == .light ? .light : .dark
    let bar = UsageBar(share: share, fill: fill, timeGone: timeGone)
      .frame(width: width)
      .background(Color(uiColor: .systemBackground))
      .environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: bar)
    renderer.scale = scale
    return renderer.uiImage
  }

  /// The pixel at `share` of the bar's width, `offset` pixels along, on its middle row, in sRGB.
  private static func pixel(_ image: UIImage, atShare share: Double, offset: Int = 0) -> RGB? {
    guard let cg = image.cgImage else { return nil }
    let width = cg.width
    let height = cg.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    let x = min(max(Int(Double(width) * share) + offset, 0), width - 1)
    let i = ((height / 2) * width + x) * 4
    return RGB(r: bytes[i], g: bytes[i + 1], b: bytes[i + 2])
  }

  struct RGB: CustomStringConvertible {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    var description: String { "(\(r), \(g), \(b))" }
  }

  private static func rgb(_ colour: UIColor) -> RGB {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    colour.getRed(&r, green: &g, blue: &b, alpha: &a)
    func level(_ v: CGFloat) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
    return RGB(r: level(r), g: level(g), b: level(b))
  }

  private static func near(_ a: RGB, _ b: RGB, within levels: Int) -> Bool {
    abs(Int(a.r) - Int(b.r)) <= levels && abs(Int(a.g) - Int(b.g)) <= levels
      && abs(Int(a.b) - Int(b.b)) <= levels
  }
}
