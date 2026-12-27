import Foundation

/// What the line under an agent's transcript says (arch → isos 20261121083341): the work
/// under way, or why the phone can't tell. Worked out here, apart from the view, so the
/// rules are tested.
enum WorkLine: Equatable {
  /// Nothing: MICA is idle, at a gate, or the session has ended.
  case nothing
  /// MICA is starting, or the phone has attached and heard nothing yet.
  case starting
  /// MICA is mid-turn.
  case working
  /// "Connecting…" with nothing heard for `patience`: the phone offers a Retry.
  case noResponse
  /// The link to the Mac is down: the words for why (`HarnessConnection.offlineWords`),
  /// in place of a "Connecting…" or "Working…" the phone can no longer vouch for.
  case offline(String)

  /// How long "Connecting…" may go with nothing heard before it says "no response": the
  /// stream's own idle timeout (`HTTPHarnessTransport.streamIdleTimeout`). The harness
  /// sends a blank line every 15 s, so a live stream that brings nothing for this long
  /// has a session that isn't answering, and a dead one has dropped by then anyway. Any
  /// line from the session restarts the clock, so a slow start that is getting
  /// somewhere is never cut short.
  static let patience: TimeInterval = HTTPHarnessTransport.streamIdleTimeout

  /// The line's state, from what the screen knows: whether the transcript is working and
  /// says so (`working`), the connection's `offlineWords`, when the watch last heard from
  /// the session, and the time now.
  static func state(
    isWorking: Bool, saysWorking: Bool, hasEnded: Bool, offlineWords: String?,
    lastHeard: Date, now: Date
  ) -> WorkLine {
    if hasEnded { return .nothing }
    if let offlineWords { return .offline(offlineWords) }
    guard isWorking else { return .nothing }
    if saysWorking { return .working }
    return now.timeIntervalSince(lastHeard) >= patience ? .noResponse : .starting
  }

  /// The words "no response" shows.
  static let noResponseWords = "No response from the agent."
}
