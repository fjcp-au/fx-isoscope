import Foundation
import MicroProtocol

extension MicaTranscript {
  /// Each row's time by entry id, for the rows that have one (scopekit 7.2.0's `Entry.at`:
  /// a replayed row's record time, a live row's own): the long-press menu's title. The
  /// phone keeps no arrival clock of its own.
  nonisolated static func rowTimes(_ entries: [Entry]) -> [Int: Date] {
    var times: [Int: Date] = [:]
    for entry in entries {
      if let at = entry.at { times[entry.id] = at }
    }
    return times
  }
}
