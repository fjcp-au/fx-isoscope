import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Shells as rows (isos-c, arch backlog 20261127085858): each shell is its own row under its
/// agent in the tree, the filter bar decides whether idle ones show, with the working cog and
/// no command text while busy (arch item 20261128054502), and a tap opens the shell's own
/// screen.
@MainActor
struct ShellRowTests {
  private let shells = HarnessSessionSummary(shells: [
    HarnessShell(name: "1"),
    HarnessShell(
      name: "2", busy: true,
      command: HarnessShellCommand(
        id: "c1", text: "cargo test", state: .running, started: Date(), ended: nil, status: nil)),
  ])

  /// 013930: with Active on, an agent's screen still listed only its busy shells, so an idle
  /// sandbox shell was missing. The screen lists every shell, as the Mac's tree does.
  @Test func anAgentsScreenListsEveryShellWhateverTheFilter() {
    #expect(ShellCommandPresentation.agentShells(shells).map(\.name) == ["1", "2"])
    #expect(ShellCommandPresentation.agentShells(nil).isEmpty)
  }

  /// Only a busy shell's row pulses the cog; the command is off the row, in its context menu
  /// (and still in the VoiceOver label).
  @Test func aBusyShellPulsesAndKeepsItsCommandOffTheRow() {
    let idle = shells.shells![0]
    let busy = shells.shells![1]
    #expect(!ShellCommandPresentation.isBusy(idle))
    #expect(ShellCommandPresentation.isBusy(busy))
    #expect(ShellCommandPresentation.commandText(busy) == "cargo test")
    #expect(ShellCommandPresentation.commandText(idle) == nil)
    let empty = HarnessShell(
      name: "3", busy: true,
      command: HarnessShellCommand(id: "c2", text: "", state: .queued, started: nil, ended: nil, status: nil))
    #expect(ShellCommandPresentation.commandText(empty) == nil)
    #expect(ShellCommandPresentation.label(busy).contains("cargo test"))
  }

  @Test func theHeadersSecondLineIsTheAgentAndTheDirectory() {
    #expect(HarnessShellScreen.detail(agent: "engineer", directory: "Sources") == "engineer · Sources")
    #expect(HarnessShellScreen.detail(agent: "engineer", directory: nil) == "engineer")
    #expect(HarnessShellScreen.detail(agent: "", directory: "Sources") == "Sources")
    #expect(HarnessShellScreen.detail(agent: nil, directory: nil) == nil)
  }

  @Test func aShellThatClosedSaysSo() {
    #expect(FolderTerminalPane.absentWords("1", shells: nil) == "Waiting for the shell…")
    #expect(FolderTerminalPane.absentWords("1", shells: []) == "The shell sandboxed is no longer open.")
    #expect(FolderTerminalPane.absentWords("3", shells: []) == "The shell sandboxed-3 is no longer open.")
    #expect(FolderTerminalPane.absentWords("!", shells: []) == "The shell unsandboxed is no longer open.")
    #expect(
      FolderTerminalPane.absentWords("2", shells: [], label: "cargo-build")
        == "The shell cargo-build is no longer open.", "named by the label it last had")
  }

  @Test func aShellsRouteBelongsToItsWindow() {
    let window = UUID()
    let route = DetailRoute.shell(
      HarnessShellTarget(ref: HarnessSessionRef(pairingID: window, session: "s1"), shell: "2"))
    #expect(route.window == window)
  }
}
