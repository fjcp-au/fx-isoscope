import Foundation
import Testing
import UIKit

@testable import FXIsoscope

/// The user's colours (13 Nov): the app always draws dark, whatever the system's appearance.
@MainActor
struct AppearanceTests {
  @Test func theAppAsksForDarkWhateverTheSystemSays() {
    #expect(Bundle.main.object(forInfoDictionaryKey: "UIUserInterfaceStyle") as? String == "Dark")
  }

  @Test func itsWindowsAreDark() throws {
    let scene = try HostedScene.scene()
    let window = try #require(scene.windows.first)
    #expect(window.traitCollection.userInterfaceStyle == .dark)
  }
}
