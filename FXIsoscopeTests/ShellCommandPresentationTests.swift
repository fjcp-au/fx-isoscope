import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Background shells on the phone (isos-9, arch's `docs/background-tasks-design.md`): the
/// busy shells under an agent's row, the badge, and each command's age and state mark.
struct ShellCommandPresentationTests {
  let now = Date(timeIntervalSince1970: 1_000_000)

  func command(_ state: HarnessShellCommandState, ago: TimeInterval = 0, status: Int? = nil)
    -> HarnessShellCommand
  {
    HarnessShellCommand(
      id: "c1", text: "npm run dev", state: state, started: now.addingTimeInterval(-ago),
      ended: state.hasEnded ? now : nil, status: status)
  }

  @Test func onlyShellsWithAQueuedRunningOrBackgroundCommandAreListed() {
    let summary = HarnessSessionSummary(shells: [
      HarnessShell(name: "1"),
      HarnessShell(name: "2", busy: true, command: command(.background)),
      HarnessShell(name: "3", busy: false, command: command(.finished)),
      HarnessShell(name: "4", busy: true, command: command(.queued)),
      HarnessShell(name: "!", sandboxed: false, busy: true, command: command(.running)),
      HarnessShell(name: "5", busy: true),  // an older harness: no command to show
    ])
    #expect(ShellCommandPresentation.busyShells(summary).map(\.name) == ["2", "4", "!"])
    #expect(ShellCommandPresentation.busyShells(nil).isEmpty)
  }

  @Test func theBadgeCountsBackgroundAndUncollectedCommands() {
    let summary = HarnessSessionSummary(shells: [
      HarnessShell(name: "1", busy: true, command: command(.background), uncollected: 1),
      HarnessShell(name: "2", busy: true, command: command(.running)),
    ])
    #expect(summary.backgroundCommandCount == 2)
    #expect(ShellCommandPresentation.badgeLabel(2) == "2 background commands")
    #expect(ShellCommandPresentation.badgeLabel(1) == "1 background command")
    #expect(ShellCommandPresentation.badgeLabel(0) == nil)
  }

  @Test func agesReadInMinutesAndHours() {
    #expect(ShellCommandPresentation.age(30) == "<1m")
    #expect(ShellCommandPresentation.age(4 * 60 + 59) == "4m")
    #expect(ShellCommandPresentation.age(3600) == "1h")
    #expect(ShellCommandPresentation.age(72 * 60) == "1h 12m")
    #expect(ShellCommandPresentation.age(command(.running, ago: 300), now: now) == "5m")
    #expect(ShellCommandPresentation.age(command(.queued, ago: 300), now: now) == nil)
  }

  @Test func eachStateHasItsMark() {
    typealias P = ShellCommandPresentation
    #expect(P.mark(command(.queued)).text == "Queued")
    #expect(P.mark(command(.running)).spins)
    #expect(P.mark(command(.background)) == .init(symbol: P.badgeSymbol, text: "Background"))
    #expect(P.mark(command(.finished)).text == "Done, not collected")
    #expect(P.mark(command(.failed, status: 2)) == .init(symbol: "xmark", text: "Failed (2)", isFailure: true))
    #expect(P.mark(command(.stopped, status: 130)).text == "Stopped")
  }

  /// isos-10 (item 101534, scopekit 24.2.0): a running command whose shell is `sleeping` reads
  /// "Sleeping until 00:35" with the `zzz` mark, or "Sleeping" with no wake time; the age
  /// still shows. Only the shell's status says it: `wakes` alone changes nothing.
  @Test func aSleepingShellsCommandSaysWhenItWakes() {
    typealias P = ShellCommandPresentation
    let sydney = TimeZone(identifier: "Australia/Sydney")!
    // 2026-12-05 00:35 in Sydney (+11:00).
    let wakes = ISO8601DateFormatter().date(from: "2026-12-04T13:35:00Z")!
    var sleeping = command(.running, ago: 180)
    sleeping.wakes = wakes
    #expect(
      P.mark(sleeping, shell: .sleeping, timeZone: sydney)
        == .init(symbol: P.sleepSymbol, text: "Sleeping until 00:35"))
    #expect(P.mark(command(.running), shell: .sleeping) == .init(symbol: "zzz", text: "Sleeping"))
    #expect(P.mark(sleeping, shell: .running).spins, "wakes alone: still Running")
    #expect(P.mark(sleeping).spins)
    #expect(P.mark(command(.failed, status: 1), shell: .sleeping).isFailure, "an ended command")
    #expect(P.age(sleeping, now: now) == "3m")
    let shell = HarnessShell(name: "2", busy: true, command: sleeping, status: .sleeping)
    #expect(P.label(shell, now: now).hasPrefix("sandboxed 2, npm run dev, sleeping until "))
  }

  @Test func aShellReadsAloudWithItsCommandStateAndAge() {
    let shell = HarnessShell(name: "!", sandboxed: false, busy: true, command: command(.background, ago: 240), queued: 1)
    #expect(
      ShellCommandPresentation.label(shell, now: now)
        == "unsandboxed, npm run dev, background, 4m, 1 more queued")
    #expect(ShellCommandPresentation.label(HarnessShell(name: "1"), now: now) == "sandboxed, idle")
    #expect(ShellCommandPresentation.label(HarnessShell(name: "2"), now: now) == "sandboxed 2, idle")
  }

  @Test func stopIsOfferedOnlyWhileACommandRuns() {
    #expect(HarnessShell(name: "1", busy: true, command: command(.running)).canStop)
    #expect(HarnessShell(name: "1", busy: true, command: command(.background)).canStop)
    #expect(!HarnessShell(name: "1", busy: true, command: command(.queued)).canStop)
    #expect(!HarnessShell(name: "1", busy: true).canStop)
  }
}
