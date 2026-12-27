import Foundation

/// One repo folder's file work, off the main actor and in order (214637). A File Provider
/// (Working Copy) can make a coordinated read or write wait; on a serial dispatch queue of its
/// own, the wait never freezes the app, and never blocks Swift's shared thread pool.
/// - One queue per folder, kept by `NanoRepos`: every conversation and answer on that folder
///   shares it, so an old answer's work and a new one's never overlap.
/// - `perform` resumes only when its work returns, even on a cancel: the cancel sets the work's
///   `CancelFlag`, and the work ends early.
final class RepoFileQueue: Sendable {
  let files: RepoFiles
  private let queue = DispatchQueue(label: "au.fjcp.fx-isoscope.repo-files", qos: .userInitiated)

  init(files: RepoFiles) {
    self.files = files
  }

  /// Runs `work` on the folder's queue, after everything before it.
  func perform<T: Sendable>(_ work: @escaping @Sendable (RepoFiles, CancelFlag) throws -> T) async throws -> T {
    let files = files
    return try await Self.perform(on: queue) { flag in try work(files, flag) }
  }

  /// Runs `work` on the folder's queue, after any work in flight, and doesn't wait for it: the
  /// repo's security scope closes this way, so a Stop never closes it under a running write.
  func enqueue(_ work: @escaping @Sendable () -> Void) {
    queue.async(execute: work)
  }

  /// Runs `work` on a serial queue, with a flag the task's cancel sets. Work not yet started
  /// when the flag is set doesn't start: it throws `RepoFiles.Failure.cancelled`.
  static func perform<T: Sendable>(
    on queue: DispatchQueue, _ work: @escaping @Sendable (CancelFlag) throws -> T
  ) async throws -> T {
    let flag = CancelFlag()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          continuation.resume(
            with: Result {
              try flag.check()
              return try work(flag)
            })
        }
      }
    } onCancel: {
      flag.cancel()
    }
  }
}

/// Stop for one piece of file work: a cancelled bit, and the file coordinator in flight.
/// - `cancel()` sets the bit and cancels the coordinator, which returns at once if it is still
///   waiting for a provider; one whose accessor has started finishes, so a file is never left
///   half written.
/// - A coordination that would start after the cancel never starts, so an `edit` cancelled
///   between its read and its write leaves the file alone.
final class CancelFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  private var coordinator: NSFileCoordinator?

  var isCancelled: Bool { lock.withLock { cancelled } }

  func cancel() {
    let waiting = lock.withLock { () -> NSFileCoordinator? in
      cancelled = true
      return coordinator
    }
    waiting?.cancel()
  }

  /// Throws `RepoFiles.Failure.cancelled` once the flag is set.
  func check() throws {
    if isCancelled { throw RepoFiles.Failure.cancelled }
  }

  /// Runs one coordination with a coordinator the flag can cancel; never nest them.
  func coordinate<T>(_ body: (NSFileCoordinator) throws -> T) throws -> T {
    let coordinator = NSFileCoordinator()
    try lock.withLock {
      if cancelled { throw RepoFiles.Failure.cancelled }
      self.coordinator = coordinator
    }
    defer { lock.withLock { self.coordinator = nil } }
    return try body(coordinator)
  }
}
