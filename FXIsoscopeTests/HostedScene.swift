import Testing
import UIKit

/// The hosted app's window scene, for tests that need a real window.
enum HostedScene {
  /// The text `xcode-test` looks for to rerun a run once (see `xcode-test.py`): keep the two the same.
  static let missingMessage = "hosted app has no window scene"

  /// The first window scene; a missing one fails the one test, never the whole hosted app.
  @MainActor static func scene() throws -> UIWindowScene {
    try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
      Comment(rawValue: missingMessage))
  }
}
