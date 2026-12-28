import UIKit
import XCTest

/// The user's colours (13 Nov): with the system in light mode the app still draws dark, the
/// window's list and a sheet over it alike. Every link is one blue, the standard blue.
@MainActor
final class AppearanceUITests: DemoUITestCase {
  func testTheAppIsDarkWithTheSystemInLightMode() {
    let was = XCUIDevice.shared.appearance
    XCUIDevice.shared.appearance = .light
    // back as it was; `.unspecified` can't be set
    if was != .unspecified, was != .light {
      addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = was }
    }
    launch(fresh: true)
    waitFor(row("Phone notifications"))
    XCTAssertLessThan(Self.brightness(app.screenshot()), 0.25, "the list is dark")
    app.buttons["Settings"].tap()
    waitFor(app.buttons["Add a Shared Window"])
    XCTAssertLessThan(Self.brightness(app.screenshot()), 0.25, "a sheet is dark")
    app.buttons["Done"].tap()
    launchAfreshNext()
  }

  /// A list link and a table link are one blue, the standard blue (043612's second check),
  /// in the Plan file and in its agent's reply, with the system light and dark. The
  /// screenshots are kept for the user: the links beside the human's message.
  func testAListLinkAndATableLinkAreOneBlue() {
    // Four panes, each opened twice (light, dark) with a screenshot: past the 2 minute default
    // on GitHub's 3-CPU runner (run 52381757857). The slow part is the runner, not a hang.
    executionTimeAllowance = 360
    let was = XCUIDevice.shared.appearance
    if was != .unspecified {
      addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = was }
    }
    launch()
    let viewer = app.buttons.matching(NSPredicate(format: "identifier == 'viewer:docs/plan.md'")).firstMatch
    var blues: [String: [RGB]] = [:]  // each pane's list link, light then dark
    for appearance in [XCUIDevice.Appearance.light, .dark] {
      XCUIDevice.shared.appearance = appearance
      let mode = appearance == .light ? "light" : "dark"
      reveal(viewer)
      viewer.tap()
      if let blue = checkLinks(list: "release notes", table: "the checklist", shot: "file, system \(mode)") {
        blues["file", default: []].append(blue)
      }
      // The agent's conversation opens from the viewer's toolbar (isos-1).
      let conversation = app.buttons["viewer-conversation"]
      waitFor(conversation)
      conversation.tap()
      // The human's message is a button now (it opens the message), not a static text.
      waitFor(element(app.descendants(matching: .any), containing: "Tidy the plan."))
      if let blue = checkLinks(list: "design", table: "the test plan", shot: "conversation, system \(mode)") {
        blues["conversation", default: []].append(blue)
      }
      // The agent was pushed onto the viewer: back to it, then back to the list.
      app.navigationBars.buttons.element(boundBy: 0).tap()
      waitFor(conversation)
      app.navigationBars.buttons.element(boundBy: 0).tap()
    }
    // The app draws dark whatever the system's mode, so its links are the same blue in both.
    for (pane, pair) in blues where pair.count == 2 {
      XCTAssertTrue(
        Self.near(pair[0], pair[1], within: 16),
        "the \(pane) link is \(pair[0]) with the system light, \(pair[1]) dark")
    }
  }

  /// The blue the app's links should be: the system blue resolved dark, in either system mode,
  /// since the app is always dark (Info.plist's `UIUserInterfaceStyle`, checked by
  /// `testTheAppIsDarkWithTheSystemInLightMode`); the light system blue would be wrong.
  static let appBlue = rgb(UIColor.systemBlue.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)))

  /// The core blue of the text holding `list`'s link and of `table`'s cell: each within a
  /// few levels of the other, and of `appBlue`. Returns the list link's blue.
  @discardableResult
  private func checkLinks(
    list: String, table: String, shot name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) -> RGB? {
    let listText = textOrLink(containing: list)
    let tableText = textOrLink(containing: table)
    waitFor(listText, file: file, line: line)
    waitFor(tableText, file: file, line: line)
    let shot = app.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = "Links, \(name)"
    attachment.lifetime = .keepAlways
    add(attachment)
    guard let listBlue = Self.coreBlue(shot.image, in: listText.frame),
      let tableBlue = Self.coreBlue(shot.image, in: tableText.frame)
    else {
      XCTFail("no blue found in the links (\(name))", file: file, line: line)
      return nil
    }
    let expected = Self.appBlue
    XCTAssertTrue(
      Self.near(listBlue, tableBlue, within: 16),
      "list \(listBlue) and table \(tableBlue) links differ (\(name))", file: file, line: line)
    XCTAssertTrue(
      Self.near(listBlue, expected, within: 32),
      "the list link \(listBlue) is not the system blue \(expected) (\(name))", file: file, line: line)
    return listBlue
  }

  /// The text, or the link, whose label holds `words`: a `Text` with a link may be either.
  private func textOrLink(containing words: String) -> XCUIElement {
    app.descendants(matching: .any).matching(
      NSPredicate(
        format: "(elementType == %@ OR elementType == %@) AND label CONTAINS %@",
        NSNumber(value: XCUIElement.ElementType.staticText.rawValue),
        NSNumber(value: XCUIElement.ElementType.link.rawValue), words)
    ).firstMatch
  }

  /// The blue at the cores of the glyphs in `part` (in points): the mean of the most
  /// saturated quarter of its blue pixels, so the edges blended with the background
  /// don't count; nil when it has hardly any.
  static func coreBlue(_ image: UIImage, in part: CGRect) -> RGB? {
    var blues: [RGB] = []
    _ = countPixels(image, in: part) { pixel, _ in
      if Int(pixel.b) - Int(pixel.r) > 80 { blues.append(pixel) }
      return false
    }
    guard blues.count >= 12 else { return nil }
    let cores = blues.sorted { Int($0.b) - Int($0.r) > Int($1.b) - Int($1.r) }.prefix(max(4, blues.count / 4))
    func mean(_ channel: (RGB) -> UInt8) -> UInt8 {
      UInt8(cores.map { Int(channel($0)) }.reduce(0, +) / cores.count)
    }
    return RGB(r: mean(\.r), g: mean(\.g), b: mean(\.b))
  }

  static func near(_ a: RGB, _ b: RGB, within levels: Int) -> Bool {
    abs(Int(a.r) - Int(b.r)) <= levels && abs(Int(a.g) - Int(b.g)) <= levels
      && abs(Int(a.b) - Int(b.b)) <= levels
  }

  static func rgb(_ colour: UIColor) -> RGB {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    colour.getRed(&r, green: &g, blue: &b, alpha: &a)
    func level(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
    return RGB(r: level(r), g: level(g), b: level(b))
  }

  /// The screenshot's mean brightness, 0 (black) to 1 (white), from a grid of samples.
  static func brightness(_ shot: XCUIScreenshot) -> Double {
    guard let image = shot.image.cgImage else { return 1 }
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
    guard drawn else { return 1 }
    var sum = 0.0
    var count = 0
    for y in stride(from: 0, to: height, by: 8) {
      for x in stride(from: 0, to: width, by: 8) {
        let at = (y * width + x) * 4
        sum += (Double(pixels[at]) + Double(pixels[at + 1]) + Double(pixels[at + 2])) / (3 * 255)
        count += 1
      }
    }
    return count > 0 ? sum / Double(count) : 1
  }
}
