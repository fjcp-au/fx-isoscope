import Foundation
import FXLog

/// What went wrong with the car's audio, kept so the user can read it off the phone (Settings →
/// Nanoagents → CarPlay, "Car audio log"): the car's screen only says a short reason. Newest
/// first, the last few lines, in the app's defaults; the same lines go to the app's log files
/// (`AppLog`, category `car-audio`), at warning.
enum CarAudioLog {
  static let key = "car.audio.log"
  static let limit = 40

  private static let logger = FXLog.Logger(category: "car-audio")

  /// Adds a line, stamped with the time, at the top.
  static func record(_ line: String, defaults: UserDefaults = .standard, now: Date = Date()) {
    logger.warning(line)
    let stamp = now.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    var kept = lines(defaults: defaults)
    kept.insert("\(stamp)  \(line)", at: 0)
    defaults.set(Array(kept.prefix(limit)), forKey: key)
    // Written out now: the last line before a crash is the one that says where (the defaults
    // are otherwise written a moment later, which a crash can beat).
    defaults.synchronize()
  }

  /// The lines kept, newest first.
  static func lines(defaults: UserDefaults = .standard) -> [String] {
    defaults.stringArray(forKey: key) ?? []
  }

  static func clear(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: key)
  }
}
