import Foundation
import MacroHarness
import MacsSharedCore

/// When this phone first saw each session's summary say a tool call is open (`tool`, item
/// 140832, fx-agents-arch's `docs/2026-11-30-working-indicator-model-or-tool-design.md`): a
/// row's cog ticks once the call has run `WorkingToolLook.threshold`. Each time is the phone's
/// clock, `Date.now.timeIntervalSinceReferenceDate`, as `OutputTicks`' are. A plain value, so it
/// is tested without a connection.
struct ToolSeen: Equatable {
  private(set) var since: [HarnessSessionID: Double] = [:]

  /// A session's summary at `time`: an open call keeps the time it was first seen, or starts
  /// it now; a closed one (or none) clears it.
  mutating func saw(_ session: HarnessSessionID, open: Bool, at time: Double) {
    if open {
      if since[session] == nil { since[session] = time }
    } else {
      since[session] = nil
    }
  }

  /// A session that ended: its time goes.
  mutating func forget(_ session: HarnessSessionID) { since[session] = nil }

  /// When a session's open call was first seen; nil when none is open.
  func toolSince(_ session: HarnessSessionID) -> Double? { since[session] }
}
