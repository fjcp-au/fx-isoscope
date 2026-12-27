import CarPlay
import Foundation

/// The handlers CarPlay calls: buttons, list items and the template's completion. They are made
/// here, outside the main actor, so they carry no main-actor isolation of their own to be checked
/// when CarPlay calls them (a Swift 6 closure made in a `@MainActor` method traps if it is called
/// on another thread). Each hops to the main actor to do its work, at once when it is already
/// there. Before 1.128.2 they asserted the main actor instead.
enum CarCallback {
  /// Runs `work` on the main actor: now, when this is the main thread, else as soon as it can.
  nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { work() }
    } else {
      Task { @MainActor in
        CarAudioLog.record("handler came in off the main thread")
        work()
      }
    }
  }

  /// A button's handler (the voice control states' buttons).
  nonisolated static func button(_ work: @escaping @MainActor @Sendable () -> Void) -> (CPButton) -> Void {
    { _ in onMain(work) }
  }

  /// A navigation bar button's handler.
  nonisolated static func barButton(_ work: @escaping @MainActor @Sendable () -> Void) -> (CPBarButton) -> Void {
    { _ in onMain(work) }
  }

  /// A list item's handler: the work, then the completion CarPlay waits for.
  nonisolated static func listItem(
    _ work: @escaping @MainActor @Sendable () -> Void
  ) -> (any CPSelectableListItem, @escaping () -> Void) -> Void {
    { _, completion in
      onMain(work)
      completion()
    }
  }

  /// The completion of showing, pushing or popping a template: whether it worked, and the error
  /// in words (`"no error"` when there is none), as the log reads it.
  nonisolated static func completion(
    _ work: @escaping @MainActor @Sendable (Bool, String) -> Void
  ) -> (Bool, (any Error)?) -> Void {
    { success, error in
      let words = error.map { "\($0)" } ?? "no error"
      onMain { work(success, words) }
    }
  }
}
