import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import SwiftUI
import Testing

@testable import FXIsoscope

/// A folder session's terminal (phone concept, step 4a): its shells ride its own stream
/// (`shell-*` frames; the summary's `shells`), and the sidebar's tabs are Active | Files | All.
@MainActor
struct FolderShellTests {
  private func watch(sent: SentBox = SentBox()) -> HarnessAgentWatch {
    let watch = HarnessAgentWatch(session: "s1") { line, _ in
      sent.lines.append(line)
    }
    watch.attached()
    return watch
  }

  final class SentBox { var lines: [String] = [] }

  private func output(_ shell: String, _ text: String) -> HarnessMessage {
    let data = Data(text.utf8).base64EncodedString()
    return .event(
      session: "s1", payload: #"{"type":"shell-output","shell":"\#(shell)","data":"\#(data)"}"#)
  }

  @Test func aSessionWithNoShellsListIsNotAFolderSession() {
    let watch = watch()
    watch.summaryChanged(HarnessSessionSummary(state: "idle"))
    #expect(!watch.isFolderSession)
  }

  @Test func theSummarysShellsOpenAndCloseTerminals() {
    let watch = watch()
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1")]))
    #expect(watch.isFolderSession)
    #expect(watch.terminal("1") != nil)
    watch.summaryChanged(
      HarnessSessionSummary(shells: [HarnessShell(name: "1"), HarnessShell(name: "2", busy: true)]))
    #expect(watch.terminal("2")?.busy == true)
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "2", busy: true)]))
    #expect(watch.terminal("1") == nil)
    #expect(watch.terminal("2") != nil)
  }

  @Test func aShellsOutputReachesItsTerminalAndIsReplayedToANewHost() {
    let watch = watch()
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1")]))
    watch.receive(output("1", "hello "))
    watch.receive(output("1", "world"))
    var got = Data()
    watch.terminal("1")?.output = { got.append($0) }
    #expect(String(decoding: got, as: UTF8.self) == "hello world")
  }

  private func command(_ shell: String, id: String = "c1") -> HarnessMessage {
    .event(
      session: "s1",
      payload: #"{"type":"shell-command","shell":"\#(shell)","id":"\#(id)","command":"ls","origin":"agent"}"#)
  }

  private func done(_ shell: String, id: String = "c1", cwd: String?) -> HarnessMessage {
    let dir = cwd.map { #","cwd":"\#($0)""# } ?? ""
    return .event(
      session: "s1",
      payload: #"{"type":"shell-done","shell":"\#(shell)","id":"\#(id)","status":0,"duration_ms":5\#(dir)}"#)
  }

  private func twoShells() -> HarnessAgentWatch {
    let watch = watch()
    watch.summaryChanged(
      HarnessSessionSummary(shells: [HarnessShell(name: "1"), HarnessShell(name: "2")]))
    return watch
  }

  @Test func aShellsDirectoryIsTheOneItsLastCommandEndedIn() {
    let watch = twoShells()
    #expect(watch.terminal("1")?.directory == nil)
    watch.receive(command("1"))
    watch.receive(done("1", cwd: "Sources"))
    #expect(watch.terminal("1")?.directory == "Sources")
    watch.receive(command("1", id: "c2"))
    watch.receive(done("1", id: "c2", cwd: nil))
    #expect(watch.terminal("1")?.directory == nil, "outside the microspace: none")
    #expect(watch.terminal("2")?.directory == nil)
  }

  @Test func theUnsandboxedShellIsNeverShownAsATextBang() {
    #expect(ShellLabelView.isUnsandboxed("!"))
    #expect(!ShellLabelView.isUnsandboxed("1"))
    #expect(ShellLabelView.words("!") == "unsandboxed")
    #expect(ShellLabelView.words("3") == "sandboxed 3")
  }

  /// The unsandboxed shell reads plain `unsandboxed` (shell names design, isos-1, item
  /// 042542; no `-1` since item 141117).
  @Test func theUnsandboxedShellReadsPlainUnsandboxed() {
    #expect(ShellLabelView.unsandboxedWords == "unsandboxed")
    #expect(ShellLabelView.shown("!", label: nil) == "unsandboxed")
    #expect(ShellLabelView.shown("!", label: "x") == "unsandboxed", "the derived name wins")
    #expect(ShellLabelView.words("!", label: "x") == "unsandboxed")
  }

  /// The unsandboxed shell's label ends with the yellow triangle, the audit's mark, in place
  /// of the old red shield (item 101631; the unsandboxed-mark design); a sandboxed shell's,
  /// labelled or not, has no mark. The bar, the header and the row all draw it from here.
  @Test func onlyTheUnsandboxedShellsLabelEndsWithTheTriangle() throws {
    let mark = try #require(ShellLabelView.dangerMark("!"))
    #expect(mark.symbol == "exclamationmark.triangle.fill")
    #expect(mark.tone == .caution, "yellow, not the orange of an open ask")
    #expect(mark.symbol == AuditPresentation.unsandboxedMark.symbol)
    #expect(ShellLabelView.dangerMark("1") == nil)
    #expect(ShellLabelView.dangerMark("2") == nil)
    #expect(ShellLabelView.dangerMark("cargo-build") == nil)
    let row = HarnessShellRow(shell: HarnessShell(name: "!", sandboxed: false))
    #expect(row.dangerMark?.symbol == mark.symbol, "the row reads the label's mark")
  }

  /// An unnamed shell shows the name derived from its id, the tools' handle for it (item
  /// 042542): plain `sandboxed` for the first, `sandboxed-N` from the second (item 141117).
  @Test func anUnnamedShellIsSandboxedThenItsNumberFromTheSecond() {
    #expect(ShellLabelView.shown("1", label: nil) == "sandboxed")
    #expect(ShellLabelView.words("1") == "sandboxed")
    #expect(ShellLabelView.shown("2", label: nil) == "sandboxed-2")
    #expect(ShellLabelView.shown("2", label: "") == "sandboxed-2", "an empty label is no label")
    #expect(ShellLabelView.words("2") == "sandboxed 2", "a space for the hyphen before the number")
    #expect(ShellLabelView.derived("4") == "sandboxed-4")
    #expect(ShellLabelView.derived("!") == "unsandboxed")
  }

  /// A label in an old derived form, as an older harness's agent may have given, shows as
  /// given: the phone reads ids, never names, so nothing is parsed from it.
  @Test func anOldFormLabelShowsAsGiven() {
    #expect(ShellLabelView.shown("2", label: "sandboxed-1") == "sandboxed-1")
    #expect(ShellLabelView.words("2", label: "sandboxed-1") == "sandboxed 1")
  }

  /// A shell the agent named shows its label; its id stays what is sent to it (arch backlog
  /// 20261124123327). Spoken, only a hyphen before a final number becomes a space.
  @Test func aNamedShellShowsItsLabelNotItsNumber() {
    #expect(ShellLabelView.shown("2", label: "cargo-build") == "cargo-build")
    #expect(ShellLabelView.words("2", label: "cargo-build") == "cargo-build")
    #expect(ShellLabelView.words("2", label: "leadarch-2") == "leadarch 2", "an old maha's label")
    #expect(ShellLabelView.words("2", label: "-2") == "-2")
    #expect(ShellLabelView.words("2", label: "build-") == "build-")
    let shells = [HarnessShell(name: "1", label: "dev-server"), HarnessShell(name: "2")]
    #expect(ShellCommandPresentation.label(shells[0]) == "dev-server, idle")
    #expect(ShellCommandPresentation.label(shells[1]) == "sandboxed 2, idle")
  }

  @Test func aShellFrameDoesNotReachTheTranscript() {
    let watch = watch()
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1")]))
    let before = watch.transcript.entries.count
    watch.receive(output("1", "x"))
    #expect(watch.transcript.entries.count == before)
  }

  @Test func keysReachAShellOnlyWhileItIsBusy() {
    let sent = SentBox()
    let watch = watch(sent: sent)
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1")]))
    watch.terminal("1")?.type(Data("a".utf8))
    #expect(sent.lines.isEmpty, "idle: keys are not sent")
    watch.summaryChanged(HarnessSessionSummary(shells: [HarnessShell(name: "1", busy: true)]))
    watch.terminal("1")?.type(Data("a".utf8))
    #expect(sent.lines.count == 1)
    #expect(sent.lines.first?.contains("shell-input") == true)
  }

  /// The Mac's filters, with its titles, Attention second (harmonise isos-4, scopekit 30.x).
  @Test func theFiltersAreSelectedAttentionActiveAllAgentsAllFiles() {
    #expect(AgentFilter.allCases.map(\.title) == ["Selected", "Attention", "Active", "All Agents", "All Files"])
    #expect(AgentFilter.allCases == AgentFilter.allCases.sorted(), "from least shown to most")
    #expect(AgentFilter.standard == .allFiles)
  }

  @Test func aChangeOfTabKeepsTheSelectedRowOrItsMicrospaceInView() {
    let info = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "ms", watchers: 0,
      summary: HarnessSessionSummary(state: "paused"))
    let busy = HarnessSessionInfo(
      session: "s2", kind: HarnessKinds.agent, location: "ms", watchers: 0,
      summary: HarnessSessionSummary(state: "idle"))
    func listing(_ view: AgentFilter, with others: [HarnessSessionInfo] = []) -> HarnessScreen.Listing {
      HarnessScreen.listing(
        sessions: [info] + others, mail: [:], inactive: [],
        folders: [HarnessMicrospace(location: "ms", name: "ms")], anonymous: false, view: view)
    }
    #expect(
      HarnessScreen.anchorRow(for: info, in: listing(.allFiles)) == HarnessScreen.sessionRowID("s1"))
    #expect(
      HarnessScreen.anchorRow(for: info, in: listing(.active, with: [busy]))
        == HarnessScreen.microspaceRowID("ms"),
      "paused: hidden in Active, so its microspace's row, which another active agent keeps there")
    #expect(
      HarnessScreen.anchorRow(for: info, in: listing(.active)) == nil,
      "paused and alone: Active drops the microspace too (scok 6.2.0), so nothing to keep in view")
    #expect(
      HarnessScreen.anchorRow(for: info, in: listing(.all)) == HarnessScreen.sessionRowID("s1"),
      "asleep: All Agents lists it (the Mac's filters)")
    #expect(HarnessScreen.anchorRow(for: nil, in: listing(.allFiles)) == nil)
  }

  /// The hidden line's tap scrolls to the first conversation it shows (isos-6b, item 230657):
  /// one shown before (held elsewhere, which Active keeps) is passed over.
  @Test func theHiddenTapScrollsToTheFirstNewlyShownConversation() {
    let held = HarnessConversation(location: "a", id: "held", stamp: "2026-11-01-100000+1100")
    let old = HarnessConversation(location: "b", id: "old", stamp: "2026-11-02-100000+1100")
    let older = HarnessConversation(location: "b", id: "older", stamp: "2026-11-03-100000+1100")
    var a = HarnessScreen.LocationGroup(location: "a")
    a.inactive = [held]
    var b = HarnessScreen.LocationGroup(location: "b")
    b.inactive = [old, older]
    let shown = HarnessScreen.Listing(groups: [a, b], hidden: 0)
    let before: Set<String> = [held.rowKey]
    #expect(
      HarnessScreen.firstNewlyShown(in: shown, shownBefore: before)
        == HarnessScreen.inactiveRowID(old.rowKey))
    #expect(HarnessScreen.inactiveKeys(shown) == [held.rowKey, old.rowKey, older.rowKey])
    #expect(HarnessScreen.firstNewlyShown(in: shown, shownBefore: HarnessScreen.inactiveKeys(shown)) == nil)
  }

  /// A folded microspace draws none of its rows, so its newly shown ones are passed over
  /// (review of 4da6f00).
  @Test func theHiddenTapPassesOverAFoldedMicrospace() {
    let first = HarnessConversation(location: "a", id: "first", stamp: "2026-11-01-100000+1100")
    let next = HarnessConversation(location: "b", id: "next", stamp: "2026-11-02-100000+1100")
    var a = HarnessScreen.LocationGroup(location: "a")
    a.inactive = [first]
    var b = HarnessScreen.LocationGroup(location: "b")
    b.inactive = [next]
    let shown = HarnessScreen.Listing(groups: [a, b], hidden: 0)
    #expect(
      HarnessScreen.firstNewlyShown(in: shown, shownBefore: [], isFolded: { $0 == "a" })
        == HarnessScreen.inactiveRowID(next.rowKey))
    #expect(HarnessScreen.firstNewlyShown(in: shown, shownBefore: [], isFolded: { _ in true }) == nil)
  }
}
