import Foundation
import FXLog

/// What the phone's links to the Macs did, and when, kept so the user can share it off the
/// phone (Settings → Connection log, with a Share button): the stream opening and dropping,
/// the Mac found unreachable and back, each agent's attach asked and answered, its
/// catch-up begun and done, a gate shown, and where a notification's tap went (arch → isos
/// 20261121083341: "Starting…" and "tap the approval, nothing shows" need the times).
/// Newest first, the last `limit` lines, in the app's defaults; the same lines go to the
/// app's log files (`AppLog`, category `connection`), at info.
enum ConnectionLog {
  static let key = "connection.log"
  static let limit = 300

  private static let logger = FXLog.Logger(category: "connection")

  /// Adds a line, stamped with the date and the time to the millisecond, at the top.
  static func record(_ line: String, defaults: UserDefaults = .standard, now: Date = Date()) {
    logger.info(line)
    var kept = lines(defaults: defaults)
    kept.insert("\(stamp(now))  \(line)", at: 0)
    defaults.set(Array(kept.prefix(limit)), forKey: key)
  }

  /// `21 Nov 19:41:07.215`, in the phone's time zone.
  static func stamp(_ date: Date) -> String {
    let day = date.formatted(.dateTime.day().month(.abbreviated))
    let time = date.formatted(
      .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        .secondFraction(.fractional(3)))
    return "\(day) \(time)"
  }

  /// Seconds to two places: `1.27 s`.
  static func seconds(_ interval: TimeInterval) -> String {
    String(format: "%.2f s", interval)
  }

  /// The lines kept, newest first.
  static func lines(defaults: UserDefaults = .standard) -> [String] {
    defaults.stringArray(forKey: key) ?? []
  }

  /// The whole log as one text to share, oldest first, under a heading that says what it is.
  static func text(defaults: UserDefaults = .standard, now: Date = Date()) -> String {
    let lines = lines(defaults: defaults)
    let heading = "FXIsoscope connection log, \(lines.count) lines, shared \(stamp(now))"
    return ([heading, ""] + lines.reversed()).joined(separator: "\n")
  }

  static func clear(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: key)
  }
}
