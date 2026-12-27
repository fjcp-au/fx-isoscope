import Foundation
import Testing

@testable import FXIsoscope

/// Following or held (`TranscriptFollow`, the Mac's rule): only the user's own move up holds
/// the transcript, and reaching the bottom by any means follows again.
struct TranscriptHoldTests {
  /// A viewport `container` high (both insets left out, as SwiftUI reports it) onto
  /// `content`, scrolled to `offset`, with `inset` under the bar and `top` under the
  /// navigation bar.
  private func probe(
    _ offset: CGFloat, content: CGFloat = 2000, container: CGFloat = 400, inset: CGFloat = 0,
    top: CGFloat = 0
  ) -> TranscriptFollow.Probe {
    TranscriptFollow.probe(
      offset: offset, containerHeight: container, contentHeight: content, bottomInset: inset,
      topInset: top)
  }

  /// The iPhone 18 Pro simulator with an approval open, as measured on 9 Nov: an 874 pt
  /// frame, 116 under the navigation bar, 270.7 under the ask, so a 487.3 pt container;
  /// at the very bottom of 2597 pt of content the offset is 1993.7.
  private func iPhone(_ offset: CGFloat) -> TranscriptFollow.Probe {
    probe(offset, content: 2597, container: 487.3, inset: 270.7, top: 116)
  }

  /// Replays a coast as the modifier sees it, from `start`, neither bouncing nor held: for
  /// each change of geometry, `isBouncing` (with the content's growth since the bounce
  /// began), then `isHeld`. Whether it ends held.
  private func coastEndsHeld(
    from start: TranscriptFollow.Probe, through steps: [TranscriptFollow.Probe]
  ) -> Bool {
    var old = start
    var bouncing = false
    var bounceContent: CGFloat = 0
    var held = false
    for new in steps {
      let wasBouncing = bouncing
      bouncing = TranscriptFollow.isBouncing(
        bouncing, at: new, coasting: true, grownBy: new.contentHeight - bounceContent)
      if bouncing, !wasBouncing { bounceContent = new.contentHeight }
      held = TranscriptFollow.isHeld(held, from: old, to: new, bouncing: bouncing)
      old = new
    }
    return held
  }

  @Test func atTheBottomItFollows() {
    #expect(probe(1600).atBottom)
    #expect(probe(1590).atBottom, "within the slack")
    #expect(!probe(1500).atBottom)
    #expect(probe(0, content: 300).atBottom, "a short transcript is all at the bottom")
  }

  @Test func atTheBottomUnderBothBarsAsTheiPhoneMeasuresIt() {
    #expect(iPhone(1993.7).atBottom, "the very bottom")
    #expect(iPhone(1980).atBottom, "within a line of it")
    #expect(iPhone(2100).atBottom, "past it, in the bounce")
    #expect(!iPhone(1940).atBottom, "a few lines up")
    // Before 1.13.1 the bottom was reckoned about 390 pt below the reachable end.
    #expect(iPhone(1993.7).offset + 487.3 < 2597 + 270.7 - TranscriptFollow.slack)
  }

  @Test func aShortTranscriptUnderTheBarsIsAtTheBottom() {
    #expect(probe(-116, content: 300, container: 487.3, inset: 270.7, top: 116).atBottom)
  }

  @Test func scrollingUpByHandHolds() {
    #expect(TranscriptFollow.isHeld(false, from: probe(1600), to: probe(1200)))
    let bar = (from: probe(1660, inset: 60), to: probe(1560, inset: 60))
    #expect(TranscriptFollow.isHeld(false, from: bar.from, to: bar.to), "with the bar below")
  }

  @Test func onlyAMoveUpHolds() {
    #expect(!TranscriptFollow.isHeld(false, from: probe(1000), to: probe(1300)))
    #expect(TranscriptFollow.isHeld(true, from: probe(800), to: probe(1000)), "still held")
  }

  @Test func theBarOrKeyboardChangingIsntAScroll() {
    let before = probe(1650, inset: 50)
    #expect(!TranscriptFollow.isHeld(false, from: before, to: probe(1500, inset: 300)))
    #expect(!TranscriptFollow.isHeld(false, from: before, to: probe(1500, container: 300, inset: 50)))
  }

  @Test func newOutputBelowDoesntHoldAFollowingView() {
    #expect(!TranscriptFollow.isHeld(false, from: probe(1600), to: probe(1600, content: 2300)))
    #expect(!TranscriptFollow.isHeld(false, from: probe(1600), to: probe(1800, content: 2300)))
  }

  @Test func aHeldViewStaysHeldAsEntriesArrive() {
    #expect(TranscriptFollow.isHeld(true, from: probe(800), to: probe(800, content: 2600)))
  }

  @Test func reachingTheBottomFollows() {
    #expect(!TranscriptFollow.isHeld(true, from: probe(1200), to: probe(1600)))
    #expect(!TranscriptFollow.isHeld(true, from: iPhone(1500), to: iPhone(1993.7)), "a drag")
    #expect(!TranscriptFollow.isHeld(true, from: iPhone(1900), to: iPhone(2150)), "a fling past")
  }

  @Test func theBounceBackAndASmallSettleStayFollowing() {
    #expect(!TranscriptFollow.isHeld(false, from: iPhone(2150), to: iPhone(1993.7)), "bounce")
    #expect(
      !TranscriptFollow.isHeld(false, from: iPhone(1993.7), to: iPhone(1983.7), byHand: false),
      "a settle that isn't his scroll")
  }

  @Test func aSmallMoveUpByHandHoldsEvenWhileOutputStreams() {
    // 15 Nov: output arrives every few hundred ms, so the content has usually grown in the
    // same tick as his move, and the old rule (nothing else changed) never held.
    let before = probe(1600, content: 2000)
    #expect(TranscriptFollow.isHeld(false, from: before, to: probe(1585, content: 2040)))
    #expect(TranscriptFollow.isHeld(false, from: before, to: probe(1597, content: 2000)), "3 pt")
    #expect(!TranscriptFollow.isHeld(false, from: before, to: probe(1600, content: 2040)))
  }

  @Test func aMoveThatIsntHisNeverHolds() {
    let before = probe(1600)
    #expect(!TranscriptFollow.isHeld(false, from: before, to: probe(1500), byHand: false))
  }

  @Test func aHeldViewStaysHeldNearTheBottomWhileContentChanges() {
    // Held 10 pt short of the end: new content, or a smaller transcript, release nothing.
    let held = probe(1590)
    #expect(TranscriptFollow.isHeld(true, from: held, to: probe(1590, content: 2100)))
    #expect(TranscriptFollow.isHeld(true, from: held, to: probe(1590, content: 1995)))
    #expect(TranscriptFollow.isHeld(true, from: held, to: probe(1590, content: 2100), byHand: false))
  }

  @Test func aHeldViewIsOnlyReleasedByHandAtTheEnd() {
    let held = probe(1500)
    #expect(TranscriptFollow.isHeld(true, from: held, to: probe(1600), byHand: false), "not by hand")
    #expect(!TranscriptFollow.isHeld(true, from: held, to: probe(1600)), "by hand")
    #expect(!TranscriptFollow.isHeld(true, from: held, to: probe(0, content: 300), byHand: false), "all fits")
  }

  @Test func theBounceSettlingOntoTheEndIsntAMoveUp() {
    #expect(!TranscriptFollow.isHeld(false, from: iPhone(2150), to: iPhone(1993.7)))
    #expect(!TranscriptFollow.isHeld(false, from: iPhone(1994.2), to: iPhone(1993.7)))
  }

  @Test func reachingTheBottomWhileOutputArrivesFollows() {
    let grown = probe(1993.7, content: 2640, container: 487.3, inset: 270.7, top: 116)
    #expect(TranscriptFollow.isHeld(true, from: iPhone(1993.7), to: grown), "pushed off it")
    let caughtUp = probe(2036.7, content: 2640, container: 487.3, inset: 270.7, top: 116)
    #expect(!TranscriptFollow.isHeld(true, from: grown, to: caughtUp), "and back on")
  }

  @Test func theBounceBackWhileOutputArrivesStaysFollowing() {
    // 27 Nov: springing back from past the end while the content grew left the view
    // short of the new end, and the move up held it again.
    let past = iPhone(2010)
    let grown = probe(2000, content: 2640, container: 487.3, inset: 270.7, top: 116)
    #expect(TranscriptFollow.isHeld(false, from: past, to: grown), "the old rule held it")
    #expect(!TranscriptFollow.isHeld(false, from: past, to: grown, bouncing: true))
  }

  @Test func onlyACoastPastTheEndBounces() {
    #expect(TranscriptFollow.isBouncing(false, at: iPhone(2010), coasting: true, grownBy: 0), "past the end")
    #expect(TranscriptFollow.isBouncing(true, at: iPhone(2000), coasting: true, grownBy: 0), "springing back")
    #expect(TranscriptFollow.isBouncing(true, at: iPhone(1993.2), coasting: true, grownBy: 0), "settling")
    #expect(!TranscriptFollow.isBouncing(true, at: iPhone(1990), coasting: true, grownBy: 0), "on past the end")
    #expect(!TranscriptFollow.isBouncing(false, at: iPhone(1993.7), coasting: true, grownBy: 0), "at it")
    #expect(!TranscriptFollow.isBouncing(false, at: iPhone(2010), coasting: false, grownBy: 0), "a drag")
    #expect(!TranscriptFollow.isBouncing(true, at: iPhone(2000), coasting: false, grownBy: 0), "at rest")
  }

  /// 2 Dec (arch backlog 20261127112210): a drag past the end let go with a flick up
  /// coasts on up through the content in one `.decelerating` phase, so the bounce never
  /// ended and the view never held.
  @Test func aFlickUpFromPastTheEndHolds() {
    #expect(coastEndsHeld(from: iPhone(2150), through: [iPhone(2000), iPhone(1900), iPhone(1700)]))
  }

  @Test func aShortFlickUpFromPastTheEndHoldsToo() {
    // About 94 pt short of the end: less than a screen.
    #expect(coastEndsHeld(from: iPhone(2150), through: [iPhone(2000), iPhone(1900)]))
  }

  @Test func aFlickUpFromPastTheEndHoldsWhileOutputArrives() {
    // The content grows 20 pt a tick through the flick.
    let steps = [(2020, 2617), (1900, 2637), (1700, 2657)].map {
      probe($0.0, content: $0.1, container: 487.3, inset: 270.7, top: 116)
    }
    #expect(coastEndsHeld(from: iPhone(2150), through: steps))
  }

  @Test func theSpringBackIsStillTheBounce() {
    #expect(!coastEndsHeld(from: iPhone(2150), through: [iPhone(2050), iPhone(1993.7)]), "no growth")
    let grown = probe(2000, content: 2640, container: 487.3, inset: 270.7, top: 116)
    #expect(
      TranscriptFollow.isBouncing(true, at: grown, coasting: true, grownBy: 43),
      "grown by 43, 36.7 short")
    let caughtUp = probe(2036.7, content: 2640, container: 487.3, inset: 270.7, top: 116)
    #expect(
      !coastEndsHeld(from: iPhone(2150), through: [iPhone(2010), grown, caughtUp]),
      "while output arrives")
  }

  @Test func theNavigationBarChangingIsntAScroll() {
    #expect(!TranscriptFollow.isHeld(false, from: probe(1650, top: 50), to: probe(1400, top: 100)))
  }

  /// The queued prompts appearing (or the composer growing, or the keyboard) take height
  /// from the bottom: a following view is sent back to its end, so its latest entry isn't
  /// left behind the bar (arch backlog 20261123212239).
  @Test func theBarGrowingSendsAFollowingViewBackToItsEnd() {
    let before = probe(1600, inset: 50)
    let queued = probe(1600, container: 300, inset: 150)
    #expect(TranscriptFollow.isPushedOffEnd(from: before, to: queued, held: false, byHand: false))
    let keyboard = probe(1600, container: 100)
    #expect(TranscriptFollow.isPushedOffEnd(from: probe(1600), to: keyboard, held: false, byHand: false))
  }

  @Test func onlyLayoutPushingAFollowingViewOffItsEndSendsItBack() {
    let before = probe(1600, inset: 50)
    let queued = probe(1600, container: 300, inset: 150)
    #expect(!TranscriptFollow.isPushedOffEnd(from: before, to: queued, held: true, byHand: false), "held")
    #expect(!TranscriptFollow.isPushedOffEnd(from: before, to: queued, held: false, byHand: true), "his finger")
    let grown = probe(1600, content: 2300)
    #expect(!TranscriptFollow.isPushedOffEnd(from: probe(1600), to: grown, held: false, byHand: false), "content only")
    let still = probe(1700, container: 300, inset: 150)
    #expect(!TranscriptFollow.isPushedOffEnd(from: before, to: still, held: false, byHand: false), "still at its end")
    let short = probe(0, content: 200, container: 300, inset: 150)
    #expect(!TranscriptFollow.isPushedOffEnd(from: probe(0, content: 200), to: short, held: false, byHand: false), "all fits")
  }

  @Test func theCapsuleSaysWhatArrivedOrJumpToLatest() {
    #expect(TranscriptFollow.capsuleTitle(new: 16) == "16 new")
    #expect(TranscriptFollow.capsuleTitle(new: 0) == "Jump to Latest")
  }

  @Test func aViewOpensUntilItFirstReachesItsEnd() {
    #expect(TranscriptFollow.isOpening(true, at: probe(0), byHand: false), "laid out at its start")
    #expect(
      TranscriptFollow.isOpening(true, at: probe(0, content: 0), byHand: false),
      "not laid out yet")
    #expect(!TranscriptFollow.isOpening(true, at: probe(1600), byHand: false), "at its end")
    #expect(!TranscriptFollow.isOpening(true, at: probe(0, content: 300), byHand: false), "short")
    #expect(!TranscriptFollow.isOpening(false, at: probe(0), byHand: false), "opened stays so")
  }

  @Test func anAgentsViewOpensUntilItsRowsFillIt() {
    let short = probe(0, content: 300)
    #expect(
      TranscriptFollow.isOpening(true, at: short, byHand: false, untilFilled: true),
      "the first rows fit: the resumed ones are still to come")
    #expect(
      TranscriptFollow.isOpening(true, at: probe(0), byHand: false, untilFilled: true),
      "filled, but at its start")
    #expect(
      !TranscriptFollow.isOpening(true, at: probe(1600), byHand: false, untilFilled: true),
      "filled and at its end")
    #expect(
      !TranscriptFollow.isOpening(true, at: short, byHand: true, untilFilled: true),
      "The user touched it")
  }

  @Test func userTouchingAnOpeningViewStopsIt() {
    #expect(!TranscriptFollow.isOpening(true, at: probe(800), byHand: true))
  }

  @Test func jumpToLatestCountsWhatArrivedSinceTheHold() {
    #expect(TranscriptFollow.newCount([1, 2, 3, 4, 5], after: 3) == 2)
    #expect(TranscriptFollow.newCount([1, 2, 3], after: 3) == 0)
    #expect(TranscriptFollow.newCount([1, 2, 3], after: nil) == 0, "not held")
  }
}
