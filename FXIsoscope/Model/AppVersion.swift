import Foundation

/// The app's own version and build, from its Info.plist (`MARKETING_VERSION` and
/// `CURRENT_PROJECT_VERSION`), for Settings' About section: with installs over the air,
/// it's how the user tells which build he's running.
enum AppVersion {
  /// "1.8.1 (19)"; whichever part is missing is left out.
  static func text(_ info: [String: Any]?) -> String {
    let version = info?["CFBundleShortVersionString"] as? String
    let build = info?["CFBundleVersion"] as? String
    switch (version, build) {
    case let (version?, build?): return "\(version) (\(build))"
    case let (version?, nil): return version
    case let (nil, build?): return "build \(build)"
    case (nil, nil): return "unknown"
    }
  }

  /// This build's.
  static var current: String { text(Bundle.main.infoDictionary) }
}
