import Foundation
import MicroProtocol

/// The usage level the app last saw, kept so a headless intent can say it: the limits
/// arrive only on a live session's events (not on `list`), so the app writes them here as
/// they come, and Siri says the last one, within a day.
enum UsageMemory {
  struct Level: Equatable, Sendable, Codable {
    /// 0 normal, 1 nearing the cap, 2 at the cap (`UsageGauge.Level`'s raw values).
    var level: Int
    /// The limiting window, short: `5-hour 24%`; nil when none is known.
    var detail: String?
    var at: Date

    var sentence: String {
      let words =
        switch level {
        case 2: "Usage is at its limit"
        case 1: "Usage is nearing its limit"
        default: "Usage is normal"
        }
      return words + (detail.map { ", \($0)." } ?? ".")
    }
  }

  static let key = "usageLevel"
  /// How old the figure may be and still be said.
  static let freshFor: TimeInterval = 24 * 3600

  /// The worst level across the sources, with the limiting (else the fullest) window.
  static func level(of limits: some Sequence<UsageLimits>, now: Date = Date()) -> Level? {
    let gauges = limits.map { UsageGauge($0, now: now) }
    guard let worst = gauges.map(\.level).max() else { return nil }
    let lines = gauges.flatMap(\.lines)
    let shown = lines.first { $0.isLimiting } ?? lines.max { ($0.percent ?? -1) < ($1.percent ?? -1) }
    return Level(level: worst.rawValue, detail: shown?.short, at: now)
  }

  static func remember(_ limits: some Sequence<UsageLimits>, defaults: UserDefaults = .standard) {
    guard let level = level(of: limits), let data = try? JSONEncoder().encode(level) else { return }
    defaults.set(data, forKey: key)
  }

  /// The remembered level, when fresh.
  static func recall(defaults: UserDefaults = .standard, now: Date = Date()) -> Level? {
    guard let data = defaults.data(forKey: key),
      let level = try? JSONDecoder().decode(Level.self, from: data),
      now.timeIntervalSince(level.at) < freshFor
    else { return nil }
    return level
  }
}
