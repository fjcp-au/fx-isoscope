import Foundation
import MacroHarness
import MacsSharedCore

/// The phone's workers: only shells are workers (fx-agents-arch's
/// `docs/2026-12-01-only-shells-are-workers-design.md`, wk-isos-1). An agent's shells show
/// under it as shell rows (`HarnessShellRow`); a command is its shell's state. Pure, for the
/// tests.
enum WorkerPresentation {
  /// The worker ids whose output ticks turn a cog: every shell's worker that the summaries
  /// list (the output ticks' `workers` name them). A summary's other workers, from an older
  /// harness, are ignored.
  static func knownWorkers(_ summaries: some Sequence<HarnessSessionSummary>) -> Set<String> {
    var ids = Set<String>()
    for summary in summaries {
      ids.formUnion((summary.shells ?? []).compactMap(\.worker))
    }
    return ids
  }
}
