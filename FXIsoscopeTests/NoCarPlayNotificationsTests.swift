import Foundation
import Testing

/// Apple's rule for a CarPlay voice-based conversational app: no notifications in the car. The
/// app never asks for the `.carPlay` authorisation option and never sets `allowInCarPlay` on a
/// notification category, so a nanoagent's "finished" alert shows on the phone alone.
struct NoCarPlayNotificationsTests {
  /// The app's Swift sources, found from this file's place in the repo.
  static func sources() throws -> [(name: String, text: String)] {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("FXIsoscope", isDirectory: true)
    let walker = try #require(
      FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var found: [(name: String, text: String)] = []
    for case let url as URL in walker where url.pathExtension == "swift" {
      found.append((name: url.lastPathComponent, text: (try? String(contentsOf: url, encoding: .utf8)) ?? ""))
    }
    return found
  }

  @Test func theAppSourcesAreFound() throws {
    #expect(try Self.sources().contains { $0.name == "NanoNotifier.swift" })
  }

  @Test func noAuthorisationOrCategoryAsksForTheCar() throws {
    for source in try Self.sources() {
      #expect(!source.text.contains(".carPlay"), "\(source.name) asks for CarPlay notifications")
      #expect(!source.text.contains("allowInCarPlay"), "\(source.name) allows a category in CarPlay")
    }
  }
}
