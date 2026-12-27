import MacsSharedCore
import SwiftUI

/// Books one callback for when an open tool call reaches `WorkingToolLook`'s threshold, so
/// the caller draws again and a quiet long call switches to the tool look. A timeline of
/// its own never fired in the UI test (the line stayed "Working…"), so this books its own.
/// It draws nothing, so it can sit in a `.background` and leave its owner's views fixed
/// (item 072454).
struct ToolLookBooker: View {
  let toolStartedAt: Double
  /// Called with the time (on `Date.now`'s clock) the threshold was reached.
  let reached: (Double) -> Void

  var body: some View {
    Color.clear
      .task(id: toolStartedAt) {
        guard
          let again = WorkingToolLook.lookAgainAt(
            toolStartedAt: toolStartedAt, now: Date.now.timeIntervalSinceReferenceDate)
        else { return }
        let wait = again - Date.now.timeIntervalSinceReferenceDate
        if wait > 0 { try? await Task.sleep(for: .seconds(wait + 0.05)) }
        guard !Task.isCancelled else { return }
        reached(Date.now.timeIntervalSinceReferenceDate)
      }
  }
}

/// Draws `content` with `now` (on `Date.now`'s clock), and again when an open tool call
/// reaches the threshold. The content is one view whatever `toolStartedAt` is, so its
/// identity (a cog's spin) never restarts; only the booker comes and goes.
struct ToolLookRedraw<Content: View>: View {
  let toolStartedAt: Double?
  @ViewBuilder let content: (Double) -> Content
  /// Set when the call reaches the threshold, so the body reads the clock again.
  @State private var reached: Double?

  var body: some View {
    let _ = reached
    content(Date.now.timeIntervalSinceReferenceDate)
      .background {
        if let toolStartedAt { ToolLookBooker(toolStartedAt: toolStartedAt) { reached = $0 } }
      }
  }
}
