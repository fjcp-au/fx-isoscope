import ActivityKit
import Foundation

/// The Live Activity "Speak to …": the conversation the user last spoke to, a tap away from
/// opening it, and its mic a tap away from dictating to it through FXDictate (arch items
/// 20261107042418, 20261127100936). Shared by the app, which starts and updates it
/// (`SpeakActivityController`), and the widget extension, which draws it
/// (`Support/FXIsoscopeWidgets`): this file is in both targets.
struct SpeakActivityAttributes: ActivityAttributes, Sendable {
  /// What the activity shows; the app updates it locally (no push-to-start, no push updates).
  struct ContentState: Codable, Hashable, Sendable {
    /// The conversation a tap opens: its window's pairing and its stamp; nil when none is known.
    var pairing: UUID?
    var stamp: String?
    /// Its title ("Speak to *title*"); "FXIsoscope" when none is known.
    var title: String
    /// Its window's name (the macrospace's), when known.
    var window: String?
    /// When the user last spoke to it (`lastHuman`), else when it was last active.
    var lastSpoken: Date?
    /// A CarPlay scene is connected: the activity says "In the car", and has no mic to
    /// dictate with.
    var inCar: Bool
    /// Settings → Live Activity → "Show the name when locked" (on by default): off, the name
    /// is marked private, so the locked screen hides it.
    var showName: Bool

    init(
      pairing: UUID? = nil, stamp: String? = nil, title: String = SpeakLink.appName,
      window: String? = nil, lastSpoken: Date? = nil, inCar: Bool = false, showName: Bool = true
    ) {
      self.pairing = pairing
      self.stamp = stamp
      self.title = title
      self.window = window
      self.lastSpoken = lastSpoken
      self.inCar = inCar
      self.showName = showName
    }
  }

  /// The tap link's key (`SpeakLink`): random, kept in the app's own defaults too, so another
  /// app opening `fxisoscope://live` without it does nothing.
  var key: String
}

/// The activity's tap links: `fxisoscope://live?key=K` opens the conversation, and the mic's
/// `fxisoscope://live?key=K&dictate=1` opens it dictating, through FXDictate.
enum SpeakLink {
  static let scheme = "fxisoscope"
  static let host = "live"
  static let appName = "FXIsoscope"
  static let dictateItem = URLQueryItem(name: "dictate", value: "1")

  static func url(key: String, dictate: Bool = false) -> URL {
    var parts = URLComponents()
    parts.scheme = scheme
    parts.host = host
    parts.queryItems = [URLQueryItem(name: "key", value: key)] + (dictate ? [dictateItem] : [])
    return parts.url!
  }

  /// Whether a tap link is the mic's, to dictate.
  static func dictates(_ url: URL) -> Bool {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(dictateItem) ?? false
  }

  /// The key a tap link carries; nil for any other URL.
  static func key(of url: URL) -> String? {
    guard url.scheme == scheme, url.host == host,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let key = parts.queryItems?.first(where: { $0.name == "key" })?.value, !key.isEmpty
    else { return nil }
    return key
  }
}
