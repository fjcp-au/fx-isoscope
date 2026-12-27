import Foundation
import SwiftTerm

/// Where each of a shell's commands began and ended, so a transcript row can scroll the
/// terminal to its command (the Mac's `ShellTerminal` keeps the same marks). A headless
/// SwiftTerm emulator is fed the shell's bytes, and sized as its frames say, whether or not
/// a view shows the terminal; a row can then lead to its command though no view had it
/// when it ran. It sits in this file because it is one of the two that import SwiftTerm
/// (`TerminalHost.swift` is the other), and `HarnessTerminalWatch` owns it without the
/// import: nothing here shows SwiftTerm's types.
///
/// A mark is a scroll-invariant row: the line counted from the very first, past those the
/// scrollback has dropped (`totalLinesTrimmed`). The view's emulator is fed the same bytes
/// and keeps as many lines, so its lines are the headless one's less what it dropped. (A
/// view made after the kept bytes overflowed their cap starts later, so it may land a
/// little off.)
@MainActor
final class ShellCommandMarks {
  /// Where each command began: its scroll-invariant row, by its run id.
  private(set) var marks: [String: Int] = [:]
  /// Where each finished command's output ended: the scroll-invariant row after its last
  /// line, by its run id. A running command's end is the cursor's row now.
  private(set) var ends: [String: Int] = [:]

  private let headless: Terminal
  private let delegate = Silent()

  init() {
    // The same options (so the same scrollback) as the phone's TerminalView: rows are mapped with this emulator's totalLinesTrimmed.
    headless = Terminal(delegate: delegate, options: TerminalOptions.default)
  }

  /// The shell's bytes, as they arrive.
  func feed(_ data: Data) {
    headless.feed(byteArray: [UInt8](data))
  }

  /// The terminal's size, as the harness last said it.
  func resize(rows: Int, cols: Int) {
    guard rows > 0, cols > 0 else { return }
    headless.resize(cols: cols, rows: rows)
  }

  /// Command `id` starts at the cursor's row (the shell's `command` frame comes before
  /// its output).
  func commandBegan(_ id: String) {
    forgetTrimmed()
    marks[id] = Self.cursorRow(of: headless)
  }

  /// Command `id`'s output ended where the cursor is.
  func commandEnded(_ id: String) {
    ends[id] = Self.endRow(of: headless)
  }

  /// The scroll-invariant row after the cursor's line, or the cursor's own when it is at
  /// the start of a line (the output ended with its newline).
  static func endRow(of terminal: Terminal) -> Int {
    cursorRow(of: terminal) + (terminal.getCursorLocation().x > 0 ? 1 : 0)
  }

  /// The cursor's scroll-invariant row in `terminal`: its line counted from the very
  /// first, past those the scrollback has dropped.
  static func cursorRow(of terminal: Terminal) -> Int {
    terminal.buffer.totalLinesTrimmed + terminal.getTopVisibleRow() + terminal.getCursorLocation().y
  }

  /// Command `id`'s first line is among the lines kept (its row wasn't scrolled out of
  /// the scrollback); false for a command with no mark (one from an earlier start).
  func canReveal(_ id: String) -> Bool {
    guard let row = marks[id] else { return false }
    return row >= headless.buffer.totalLinesTrimmed
  }

  /// The rows of command `id` in the view's buffer lines (as `scrollTo(row:)` counts
  /// them): from its mark to where its output ended (a running command's: to the
  /// cursor's line). At least one row. Nil when it can't be revealed.
  func lines(of id: String) -> Range<Int>? {
    guard canReveal(id), let start = marks[id] else { return nil }
    let end = max(ends[id] ?? Self.endRow(of: headless), start + 1)
    let trimmed = headless.buffer.totalLinesTrimmed
    return (start - trimmed)..<(end - trimmed)
  }

  /// Marks whose rows the scrollback has dropped can't be revealed: forget them, so the
  /// tables stay as long as the buffer.
  private func forgetTrimmed() {
    let trimmed = headless.buffer.totalLinesTrimmed
    guard trimmed > 0 else { return }
    marks = marks.filter { $0.value >= trimmed }
    ends = ends.filter { marks[$0.key] != nil }
  }

  /// The text the emulator holds, for tests.
  func text() -> String {
    String(decoding: headless.getBufferAsData(), as: UTF8.self)
  }

  /// The emulator's answers go nowhere: the shell's own end is what talks to the shell.
  private final class Silent: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
  }
}
