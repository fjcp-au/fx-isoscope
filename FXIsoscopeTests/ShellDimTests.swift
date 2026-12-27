import ShellMarks
import ShellMarksSwiftTerm
import SwiftTerm
import Testing
import UIKit

@testable import FXIsoscope

/// A filtered `run-shell` command's rows the model wasn't sent are dimmed, and its command
/// row isn't (arch, 15 Nov). The tagger is fx-scopekit's, attached to the emulator inside a
/// real `TerminalView`, as `TerminalContainer` does; the rows are the screen's.
@MainActor
struct ShellDimTests {
  private static func mark(_ payload: String) -> String { "\u{1B}]7717;\(payload)\u{07}" }
  private static let sent = mark("sent")
  private static func command(filter: Bool) -> String {
    mark("kind=command;origin=agent" + (filter ? ";filter=1" : ""))
  }

  /// A terminal view with the tagger attached, and what's drawn so far, row by row.
  @MainActor private final class Rig {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let kinds: ShellRowKinds

    init() throws {
      let emulator = try #require(view.reflectedTerminal)
      kinds = ShellRowKinds.attach(to: emulator)
      view.resize(cols: 40, rows: 8)
    }

    func feed(_ text: String) {
      view.feed(text: text)
      kinds.sync()
    }

    var dimmed: [Int] { ShellDimView.dimmedRows(kinds, rows: 8) }
  }

  @Test func aFilteredCommandsUnsentRowsDimAndItsCommandRowDoesnt() throws {
    let rig = try Rig()
    rig.feed(Self.mark("kind=prompt") + "$ ")
    rig.feed(Self.command(filter: true) + "grep x\r\n")  // row 0: the command
    rig.feed(Self.mark("kind=stdout") + "one\r\n")  // row 1: not sent
    rig.feed("two" + Self.sent + "\r\n")  // row 2: sent
    rig.feed("three\r\n")  // row 3: not sent
    rig.feed(Self.mark("kind=prompt") + "$ ")
    #expect(rig.dimmed == [1, 3])
  }

  @Test func anUnfilteredCommandIsNeverDimmed() throws {
    let rig = try Rig()
    rig.feed(Self.mark("kind=prompt") + "$ ")
    rig.feed(Self.command(filter: false) + "ls\r\n")
    rig.feed(Self.mark("kind=stdout") + "one\r\ntwo\r\n")
    rig.feed(Self.mark("kind=prompt") + "$ ")
    #expect(rig.dimmed.isEmpty)
  }

  @Test func aShellWithNoMarksIsNeverDimmed() throws {
    let rig = try Rig()
    rig.feed("plain\r\nmore\r\n")
    #expect(rig.dimmed.isEmpty)
  }
}

/// The washes over the terminal (the dim and the flash) land on the terminal's rows as it
/// is scrolled: SwiftTerm's iOS view is a scroll view whose bounds' origin is its offset,
/// which the dim once copied, drawing a band in the wrong place that the text scrolled
/// under (arch backlog 20261123212225).
@MainActor
struct TerminalWashTests {
  @Test func theOriginIsTheOffsetLessTheTopRows() {
    #expect(TerminalWash.originY(contentOffset: 1000, topRow: 50, cellHeight: 20) == 0, "at rest")
    #expect(TerminalWash.originY(contentOffset: 1010, topRow: 50, cellHeight: 20) == 10, "mid-row, dragging")
    #expect(TerminalWash.originY(contentOffset: 1400, topRow: 50, cellHeight: 20) == 400, "a fling ahead of yDisp")
    #expect(TerminalWash.originY(contentOffset: 1000, topRow: 50, cellHeight: 0) == 0, "no cell yet")
  }

  @Test func theVisibleRowsAreThoseTheWashShows() {
    #expect(TerminalWash.visibleRows(originY: 0, height: 400, cellHeight: 20) == 0..<20)
    #expect(TerminalWash.visibleRows(originY: 10, height: 400, cellHeight: 20) == 0..<21, "part rows")
    #expect(TerminalWash.visibleRows(originY: -10, height: 400, cellHeight: 20) == -1..<20, "above the top row")
    #expect(TerminalWash.visibleRows(originY: 400, height: 400, cellHeight: 20) == 20..<40)
    #expect(TerminalWash.visibleRows(originY: 0, height: 0, cellHeight: 20).isEmpty)
    #expect(TerminalWash.visibleRows(originY: 0, height: 400, cellHeight: 0).isEmpty)
  }

  @Test func theFlashIsClippedToTheVisibleRows() {
    #expect(ShellFlashView.shownRows(of: 3..<6, top: 4, visible: -1..<4) == -1..<2)
    #expect(ShellFlashView.shownRows(of: 3..<6, top: 4, visible: 0..<5) == 0..<2)
    #expect(ShellFlashView.shownRows(of: 30..<36, top: 4, visible: 0..<5).isEmpty)
  }
}
