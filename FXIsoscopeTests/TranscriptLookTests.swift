import MicroProtocol
import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

/// The new-look transcript's values (item 142118; design: analysis 120439, values from the
/// Mac's 020349). A change to one of these is a change to the look, so each is pinned.
@MainActor
struct TranscriptLookTests {
  private func rgba(_ color: Color) -> [Int] {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
    return [r, g, b, a].map { Int(($0 * 255).rounded()) }
  }

  private func call(running: Bool = false, ok: Bool? = true) -> CallDetail {
    CallDetail(
      entryID: 1, name: "run-shell", args: "git status", running: running, ok: ok, summary: "",
      output: "")
  }

  @Test func theSizesAreTheMacsExceptWhereThePhoneDiffers() {
    #expect(TranscriptLook.cellRadius == 10, "a cell's radius is the Mac's")
    #expect(TranscriptLook.entryGap == 8)
    #expect(TranscriptLook.lineHeight == 38, "a one-line call is 38 pt")
    #expect(TranscriptLook.tagWidth == 110, "the tag is 110 wide (Mac 118)")
    #expect(TranscriptLook.cellPadding == 12)
    #expect(TranscriptLook.columnPadding == 12, "the column's side padding (Mac 16)")
    #expect(TranscriptLook.lineSpacing == 18)
  }

  @Test func theCellsAndColumnHaveThePalettesFills() {
    #expect(rgba(TranscriptLook.cellFill) == [0x2C, 0x2C, 0x2E, 255])
    #expect(rgba(TranscriptLook.columnFill) == [0x1E, 0x1E, 0x1E, 255])
    #expect(rgba(TranscriptLook.tagFill) == [0x8E, 0x8E, 0x93, 255])
    #expect(rgba(TranscriptLook.tagInk) == [0x1C, 0x1C, 0x1E, 255])
    #expect(rgba(TranscriptLook.clickedFill) == [0x1A, 0x30, 0x46, 255])
  }

  @Test func usersBubbleIsTheDarkBlue() {
    #expect(rgba(TranscriptLook.humanFill) == [0x18, 0x3D, 0x62, 255], "not the old #0A5FBF")
  }

  @Test func theWaitingCallsOutlineIsYellowAtSixtyPercent() {
    #expect(rgba(TranscriptLook.waitingStroke) == [255, 0xD6, 0x0A, 153])
  }

  @Test func theResultMarkFollowsTheCallsState() {
    #expect(TranscriptLook.ResultMark.of(failed: false, call: call(ok: true)) == .ok)
    #expect(TranscriptLook.ResultMark.of(failed: false, call: call(ok: false)) == .failed)
    #expect(TranscriptLook.ResultMark.of(failed: true, call: call(ok: true)) == .failed, "the line says so")
    #expect(TranscriptLook.ResultMark.of(failed: false, call: call(running: true, ok: nil)) == .running)
    #expect(TranscriptLook.ResultMark.of(failed: false, call: call(ok: nil)) == nil, "no result: no mark")
    #expect(TranscriptLook.ResultMark.of(failed: false, call: nil) == nil)
  }

  @Test func eachLabelHasItsIcon() {
    #expect(TranscriptLook.symbol(forLabel: "run-shell") == "terminal")
    #expect(TranscriptLook.symbol(forLabel: "edit-file") == "pencil")
    #expect(TranscriptLook.symbol(forLabel: "write-file") == "pencil")
    #expect(TranscriptLook.symbol(forLabel: "read-file") == "doc.text")
    #expect(TranscriptLook.symbol(forLabel: "chrome-screenshot") == "photo")
    #expect(TranscriptLook.symbol(forLabel: "git-commit") == "arrow.triangle.branch")
    #expect(TranscriptLook.symbol(forLabel: "mail-send") == "envelope")
    #expect(TranscriptLook.symbol(forLabel: "note") == "info.circle")
  }

  @Test func lineSpacingGrowsWithTheTextSizeAndNeverGoesNegative() {
    let at13 = TranscriptLook.lineSpacingExtra(bodySize: 13)
    #expect(abs((13 * 1.19 + at13) - 18) < 0.001, "13 pt text gives 18 pt lines")
    #expect(TranscriptLook.lineSpacingExtra(bodySize: 17) > at13)
    #expect(TranscriptLook.lineSpacingExtra(bodySize: 0) == 0)
  }

  /// 142117's rule, as the Mac's `StaticSharedRows.waiting`: only the latest running call
  /// waits while an approval is open.
  @Test func onlyTheLatestRunningCallWaitsWhileAnApprovalIsOpen() {
    let running = call(running: true, ok: nil)
    #expect(TranscriptLook.ResultMark.isWaiting(running, approving: true, latestEntry: 1))
    #expect(!TranscriptLook.ResultMark.isWaiting(running, approving: false, latestEntry: 1))
    #expect(!TranscriptLook.ResultMark.isWaiting(running, approving: true, latestEntry: 2))
    #expect(!TranscriptLook.ResultMark.isWaiting(call(), approving: true, latestEntry: 1))
    #expect(!TranscriptLook.ResultMark.isWaiting(nil, approving: true, latestEntry: 1))
    #expect(
      TranscriptLook.ResultMark.of(failed: false, call: running, waiting: true) == .waiting)
  }
}
