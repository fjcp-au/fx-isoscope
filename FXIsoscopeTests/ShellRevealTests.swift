import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// A shell call's row leading to its command in the terminal (backlog `20261116185530`):
/// the marks a headless emulator keeps, the guard on a command that has scrolled out of the
/// scrollback, the reveal waiting for a host, and the flash's times. The host itself
/// (SwiftTerm's view scrolling and flashing) has no hub frames to drive it in a UI test.
@MainActor
struct ShellRevealTests {
  private func watch() -> HarnessAgentWatch {
    let watch = HarnessAgentWatch(session: "s1") { _, _ in }
    watch.attached()
    watch.summaryChanged(
      HarnessSessionSummary(shells: [HarnessShell(name: "1"), HarnessShell(name: "2")]))
    return watch
  }

  private func event(_ payload: String) -> HarnessMessage { .event(session: "s1", payload: payload) }

  private func size(_ shell: String, rows: Int = 5, cols: Int = 40) -> HarnessMessage {
    event(#"{"type":"shell-size","shell":"\#(shell)","rows":\#(rows),"cols":\#(cols),"control":true}"#)
  }

  private func output(_ shell: String, _ text: String) -> HarnessMessage {
    let data = Data(text.utf8).base64EncodedString()
    return event(#"{"type":"shell-output","shell":"\#(shell)","data":"\#(data)"}"#)
  }

  private func command(_ shell: String, _ id: String) -> HarnessMessage {
    event(
      #"{"type":"shell-command","shell":"\#(shell)","id":"\#(id)","command":"ls","origin":"agent"}"#)
  }

  private func done(_ shell: String, _ id: String) -> HarnessMessage {
    event(#"{"type":"shell-done","shell":"\#(shell)","id":"\#(id)","status":0,"duration_ms":5}"#)
  }

  private func run(_ shell: String, _ id: String) -> ShellRun {
    ShellRun(shell: shell, id: id, command: "ls", origin: .agent)
  }

  /// Shell 1, five rows by forty columns: `c1` printed two lines, `c2` one, and `c3` runs.
  private func threeCommands() -> HarnessAgentWatch {
    let watch = watch()
    watch.receive(size("1"))
    watch.receive(command("1", "c1"))
    watch.receive(output("1", "one\r\ntwo\r\n"))
    watch.receive(done("1", "c1"))
    watch.receive(command("1", "c2"))
    watch.receive(output("1", "three\r\n"))
    watch.receive(done("1", "c2"))
    watch.receive(command("1", "c3"))
    return watch
  }

  // MARK: The marks

  @Test func aCommandsMarkIsTheCursorRowItBeganOn() {
    let marks = threeCommands().terminal("1")?.marks
    #expect(marks?.marks == ["c1": 0, "c2": 2, "c3": 3])
  }

  @Test func aFinishedCommandsLinesRunFromItsMarkToWhereItsOutputEnded() {
    let marks = threeCommands().terminal("1")?.marks
    #expect(marks?.ends == ["c1": 2, "c2": 3])
    #expect(marks?.lines(of: "c1") == 0..<2)
    #expect(marks?.lines(of: "c2") == 2..<3)
  }

  @Test func aRunningCommandsLinesEndAtTheCursor() {
    let watch = threeCommands()
    let marks = watch.terminal("1")?.marks
    #expect(marks?.lines(of: "c3") == 3..<4, "no output yet: its own line")
    watch.receive(output("1", "par"))
    #expect(marks?.lines(of: "c3") == 3..<4, "a line in progress counts")
    watch.receive(output("1", "tial\r\nmore\r\n"))
    #expect(marks?.lines(of: "c3") == 3..<5)
  }

  @Test func aCommandWithNoMarkCannotBeRevealed() {
    let marks = threeCommands().terminal("1")?.marks
    #expect(marks?.canReveal("never-ran") == false)
    #expect(marks?.lines(of: "never-ran") == nil)
  }

  @Test func eachShellKeepsItsOwnMarks() {
    let watch = threeCommands()
    watch.receive(command("2", "d1"))
    #expect(watch.terminal("2")?.marks.canReveal("d1") == true)
    #expect(watch.terminal("2")?.marks.canReveal("c1") == false)
    #expect(watch.terminal("1")?.marks.canReveal("d1") == false)
  }

  @Test func theMarksFollowTheBytesWhetherOrNotAHostShowsThem() {
    let watch = threeCommands()
    #expect(watch.terminal("1")?.marks.text().contains("three") == true)
    #expect(watch.terminal("1")?.output == nil, "no host was ever up")
  }

  // MARK: The guard

  /// Enough lines to push the first ones out of the 500-line scrollback.
  private func floodShell1(_ watch: HarnessAgentWatch) {
    watch.receive(output("1", String(repeating: "x\r\n", count: 700)))
  }

  @Test func aCommandThatScrolledOutOfTheScrollbackCannotBeRevealed() {
    let watch = threeCommands()
    floodShell1(watch)
    watch.receive(command("1", "late"))
    let terminal = watch.terminal("1")
    #expect(terminal?.marks.canReveal("c1") == false)
    #expect(terminal?.reveal("c1") == false)
    #expect(terminal?.pendingReveal == nil)
    #expect(terminal?.marks.canReveal("late") == true)
    #expect(terminal?.reveal("late") == true)
  }

  @Test func theTablesForgetMarksTheScrollbackDropped() {
    let watch = threeCommands()
    floodShell1(watch)
    watch.receive(command("1", "late"))
    #expect(watch.terminal("1")?.marks.marks["c1"] == nil)
    #expect(watch.terminal("1")?.marks.ends["c1"] == nil)
    #expect(watch.terminal("1")?.marks.marks["late"] != nil)
  }

  @Test func aRowForAScrolledOutCommandLeavesNothingToScrollTo() {
    let watch = threeCommands()
    floodShell1(watch)
    watch.showCommand(run("1", "c1"))
    #expect(watch.terminal("1")?.pendingReveal == nil, "no scroll")
  }

  // MARK: The pending reveal

  @Test func aTapLeavesTheRevealPendingUntilAHostIsUp() {
    let watch = threeCommands()
    watch.receive(command("2", "d1"))
    watch.showCommand(run("2", "d1"))
    #expect(watch.terminal("2")?.pendingReveal == "d1")
    #expect(watch.terminal("1")?.pendingReveal == nil, "only the tapped shell's terminal")
  }

  @Test func aHostThatComesUpLaterIsToldAtOnceAndTakesTheRevealOnce() {
    let watch = threeCommands()
    watch.showCommand(run("1", "c1"))
    var told = 0
    watch.terminal("1")?.onReveal = { told += 1 }
    #expect(told == 1, "the host was not up at the tap: it hears when it comes up")
    #expect(watch.terminal("1")?.takeReveal() == 0..<2)
    #expect(watch.terminal("1")?.takeReveal() == nil, "taken once")
    #expect(watch.terminal("1")?.pendingReveal == nil)
  }

  @Test func aHostThatIsUpIsToldAtTheTap() {
    let watch = threeCommands()
    var told = 0
    watch.terminal("1")?.onReveal = { told += 1 }
    #expect(told == 0, "nothing waits")
    watch.showCommand(run("1", "c2"))
    #expect(told == 1)
    #expect(watch.terminal("1")?.takeReveal() == 2..<3)
  }

  @Test func aRevealWhoseCommandScrolledOutWhileItWaitedScrollsNowhere() {
    let watch = threeCommands()
    watch.showCommand(run("1", "c1"))
    #expect(watch.terminal("1")?.pendingReveal == "c1")
    floodShell1(watch)
    #expect(watch.terminal("1")?.takeReveal() == nil)
    #expect(watch.terminal("1")?.pendingReveal == nil)
  }

  @Test func aSecondTapReplacesTheFirstWhileNoHostIsUp() {
    let watch = threeCommands()
    watch.showCommand(run("1", "c1"))
    watch.showCommand(run("1", "c2"))
    #expect(watch.terminal("1")?.takeReveal() == 2..<3)
  }

  @Test func aShellThatHasClosedHasNothingToReveal() {
    let watch = threeCommands()
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "2")]))
    watch.showCommand(run("1", "c1"))
    #expect(watch.terminal("1") == nil)
    #expect(watch.terminal("2")?.pendingReveal == nil, "no other shell takes the reveal")
  }

  // MARK: The flash

  @Test func theFlashHoldsASecondThenFadesOverASecond() {
    #expect(ShellFlashView.intensity(at: 0) == 1)
    #expect(ShellFlashView.intensity(at: 1) == 1)
    #expect(ShellFlashView.intensity(at: 1.5) == 0.5)
    #expect(ShellFlashView.intensity(at: 2) == 0)
    #expect(ShellFlashView.intensity(at: 5) == 0)
    #expect(ShellFlashView.strength == 0.30)
  }

  @Test func theFlashCoversTheCommandsRowsThatAreOnScreen() {
    #expect(ShellFlashView.screenRows(of: 3..<6, top: 4, screenRows: 5) == 0..<2, "starts above")
    #expect(ShellFlashView.screenRows(of: 7..<20, top: 4, screenRows: 5) == 3..<5, "runs past")
    #expect(ShellFlashView.screenRows(of: 5..<7, top: 4, screenRows: 5) == 1..<3)
    #expect(ShellFlashView.screenRows(of: 0..<2, top: 5, screenRows: 5).isEmpty, "scrolled away")
    #expect(ShellFlashView.screenRows(of: 12..<14, top: 5, screenRows: 5).isEmpty, "below")
  }

  @Test func theFlashTakesNoTouchesAndShowsItsRowsOnceFlashed() {
    let view = ShellFlashView()
    #expect(!view.isUserInteractionEnabled)
    #expect(!view.isAccessibilityElement)
    #expect(view.rows == nil)
    view.flash(rows: 1..<3)
    #expect(view.rows == 1..<3)
    #expect(view.intensity == 1)
  }
}
