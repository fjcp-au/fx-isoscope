import MacsSharedSwiftUI
import MacsSharedCore
import SwiftUI

// A row's status on the phone is the Mac's own: MacsSharedCore's `SessionStatusKind`
// (FXMacroscope v1.29.24) gives the urgency order and `mostUrgent`, and its `tone`, through
// MacsSharedSwiftUI's `StatusTone.color`, gives the colour, so the two screens can't drift apart
// (7 Nov: orange only for an open ask, green working, muted blue idle, grey
// asleep). A shared window's row in the switcher wears the most urgent status of its
// agent sessions, so an agent waiting on the user is never hidden in another window. The
// symbol is scopekit's `glyph` too (10.0.0), where a row's icon doesn't stand in for it
// (`RowIconState`); only the spoken words are the phone's own.

extension SessionStatusKind {
  /// The shared colour for the status.
  var color: Color { tone.color }

  /// The words a screen reader says for a status.
  var words: String {
    switch self {
    case .approval: "needs approval"
    case .waiting: "waiting for you"
    case .limited: "limited"
    case .failed: "failed"
    case .working: "working"
    case .starting: "starting"
    case .held: "waiting for a slot"
    case .idle: "idle"
    case .stopped: "held"
    case .paused: "asleep"
    case .unknown: "unknown state"
    case .exited: "exited"
    case .elsewhere: "active in another app"
    case .inactive: "inactive"
    }
  }
}

/// How a harness session ended, from `session-ended`'s `code` (nil: no exit status,
/// killed by a signal), read by the Mac's rule (MacsSharedCore, FXMacroscope v1.30.24).
struct HarnessExit: Equatable, Sendable {
  let code: Int32?

  /// `.exited` for exit 0, `.failed` (red) for any other code or none.
  var status: SessionStatusKind { SessionStatusKind(exitCode: code.map(Int.init)) }

  /// "Exited", "Exited (1)" or "Ended", as the Mac's row.
  var label: String { SessionStatusKind.exitLabel(code: code.map(Int.init)) }
}
