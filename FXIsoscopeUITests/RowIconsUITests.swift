import UIKit
import XCTest

/// The rows' icons (row icons design, 30 Nov 2026, item 232958): scopekit's sparkle for an
/// agent and cog for a shell, in the state's tone. A screenshot of a harness's rows with a
/// sample of states (approval, waiting, idle, working, a file's agent, shells), kept in the
/// result bundle for a look by eye, and a check of two rows' tones by their pixels.
@MainActor
final class RowIconsUITests: DemoUITestCase {
  func testTheRowsDrawTheirStatesIcons() throws {
    launch()
    pickView("Active agents")
    let working = row("Publish hardening")
    let idle = row("Release notes")
    // Each looked at as soon as it is revealed: the list no longer fits both on one screen,
    // and revealing the second scrolls the first away (regression run 071628).
    reveal(working)
    XCTAssertTrue(
      eventually(3) { Self.greenPixels(working.screenshot().image) > 20 },
      "a working agent's sparkle is green")
    reveal(idle)
    XCTAssertTrue(
      eventually(3) { RowAlignmentUITests.blueCentreX(idle) != nil },
      "an idle agent's sparkle is blue")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "row icons"
    shot.lifetime = .keepAlways
    add(shot)
  }

  /// Pixels of the working tone's green, light or dark, give or take a little.
  private static func greenPixels(_ image: UIImage) -> Int {
    countPixels(image) { pixel, _ in
      let (r, g, b) = (Int(pixel.r), Int(pixel.g), Int(pixel.b))
      return g > 150 && g > r + 60 && g > b + 50
    }
  }
}
