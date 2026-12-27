import Testing

@testable import FXIsoscope

/// The version Settings › About shows: the marketing version and the build, from the bundle.
struct AppVersionTests {
  @Test func versionAndBuild() {
    let info = ["CFBundleShortVersionString": "1.8.1", "CFBundleVersion": "19"]
    #expect(AppVersion.text(info) == "1.8.1 (19)")
  }

  @Test func versionOnly() {
    #expect(AppVersion.text(["CFBundleShortVersionString": "1.8.1"]) == "1.8.1")
  }

  @Test func buildOnly() {
    #expect(AppVersion.text(["CFBundleVersion": "19"]) == "build 19")
  }

  @Test func neither() {
    #expect(AppVersion.text(nil) == "unknown")
    #expect(AppVersion.text([:]) == "unknown")
  }

  @Test func theAppsOwnBundleHasBoth() {
    #expect(AppVersion.current.contains("("))
  }
}
