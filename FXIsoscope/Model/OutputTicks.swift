import Foundation
import MacroHarness
import MacsSharedCore

/// When each session last wrote output, from the hub's `output-ticks` line (item 131522,
/// isos-2 of fx-agents-arch's `docs/2026-11-30-working-cog-rows-and-size-design.md`): the
/// rows' cogs spin on it, as the transcript's spins on the thinking dots. Each time is the
/// phone's clock when the tick came, `Date.now.timeIntervalSinceReferenceDate`, the clock
/// `WorkingCog`'s `lastKick` reads. Shells' workers tick too (`workers`, scopekit 12.0.0,
/// isos-1), by worker id. A plain value, so it is tested without a connection.
struct OutputTicks: Equatable {
  private(set) var last: [HarnessSessionID: Double] = [:]
  private(set) var lastWorker: [String: Double] = [:]

  /// A tick naming `sessions` and `workers`, at `time`: each one this window knows gets the
  /// time; an unknown id is ignored, and one no longer known is dropped, so the store keeps
  /// only live ones.
  mutating func receive(
    _ sessions: [HarnessSessionID], at time: Double, known: Set<HarnessSessionID>,
    workers: [String] = [], knownWorkers: Set<String> = []
  ) {
    last = last.filter { known.contains($0.key) }
    for session in sessions where known.contains(session) { last[session] = time }
    lastWorker = lastWorker.filter { knownWorkers.contains($0.key) }
    for worker in workers where knownWorkers.contains(worker) { lastWorker[worker] = time }
  }

  /// A session's last tick; nil before its first.
  func lastKick(_ session: HarnessSessionID) -> Double? { last[session] }

  /// A worker's last tick (a shell's, by its worker id); nil before its first.
  func lastWorkerKick(_ worker: String) -> Double? { lastWorker[worker] }
}
