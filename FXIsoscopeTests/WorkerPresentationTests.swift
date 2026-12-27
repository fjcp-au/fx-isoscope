import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Only shells are workers (fx-agents-arch's `docs/2026-12-01-only-shells-are-workers-design.md`,
/// wk-isos-1): the output ticks kept are the shells' alone.
struct WorkerPresentationTests {
  @Test func ticksAreKeptForEveryShellsWorkerOnly() {
    let one = HarnessSessionSummary(
      shells: [HarnessShell(name: "1", worker: "w-1"), HarnessShell(name: "2")])
    let two = HarnessSessionSummary(shells: [HarnessShell(name: "1", worker: "w-2")])
    #expect(WorkerPresentation.knownWorkers([one, two]) == ["w-1", "w-2"], "no worker id, no tick")
  }

  @Test func noShellsKeepNoTicks() {
    #expect(WorkerPresentation.knownWorkers([HarnessSessionSummary()]).isEmpty)
  }
}
