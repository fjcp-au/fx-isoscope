import CoreGraphics

/// Whether a transcript follows its live end or holds where the user put it, the same rule as
/// the Mac's (8 and 9 Nov; arch backlog 20261107233910):
///
/// - **Following:** at the bottom, and kept there as entries arrive; no capsule shows.
/// - **Held:** the user scrolled up by hand, and the view stays exactly where he put it while
///   entries arrive below, with the one capsule (`N new`, or Jump to Latest) to go back.
/// - **Reaching the bottom by any means follows, at once:** his own drag or fling there
///   (or past it, into the bounce), one tap of the capsule, his send or decision.
///
/// Only the user scrolling UP holds it: the view moving up while nothing else changed. The
/// content growing (new output, a replay), the composer's bar or the screen resizing (the
/// keyboard, an ask opening), and every move down (the view catching up with new output,
/// the capsule's own scroll) never do.
enum TranscriptFollow {
  /// What the scroll view's geometry watcher reports.
  struct Probe: Equatable {
    var offset: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat
    /// The bottom inset (the composer's bar, an ask, the keyboard): a change of it is
    /// layout, not a scroll.
    var bottomInset: CGFloat = 0
    /// The top inset (the navigation bar), likewise.
    var topInset: CGFloat = 0
    /// The viewport's bottom edge is at the content's (within `slack`).
    var atBottom: Bool

    /// How far the viewport's bottom edge is above the content's bottom (negative past it,
    /// in the bounce).
    var shortBy: CGFloat { contentHeight - (offset + topInset + containerHeight) }

    /// All the content fits in the viewport: nothing to hold.
    var fits: Bool { contentHeight <= containerHeight + topInset }
  }

  /// A move up must leave the viewport more than this short of the bottom to hold (the
  /// bounce settling onto the end isn't short of it).
  static let holdSlack: CGFloat = 1

  /// The bottom reached, to follow again: at the end, or past it. Tighter than `slack`, so
  /// a small move up from the bottom isn't released again by the next change of content.
  static let releaseSlack: CGFloat = 2

  /// How close to the content's bottom still counts as at it: about a line.
  static let slack: CGFloat = 20

  /// The probe for one geometry. SwiftUI's container height leaves out both insets (the
  /// navigation bar's above, the composer's bar below), and the offset is UIKit's,
  /// measured from the content's top, so the viewport is at the end when its offset, the
  /// top inset and the container reach the content's height. Until 1.13.1 the probe took
  /// the container for the whole frame and added the bottom inset instead: on an iPhone
  /// with an ask open, a transcript at its very bottom read about 390 pt short of it, so
  /// scrolling there never followed and any small move up held it again (9 Nov).
  static func probe(
    offset: CGFloat, containerHeight: CGFloat, contentHeight: CGFloat, bottomInset: CGFloat = 0,
    topInset: CGFloat = 0
  ) -> Probe {
    Probe(
      offset: offset, contentHeight: contentHeight, containerHeight: containerHeight,
      bottomInset: bottomInset, topInset: topInset,
      atBottom: offset + topInset + containerHeight >= contentHeight - slack)
  }

  /// Held after this change of geometry, from `held` before it. The user's own move up
  /// (`byHand`: his finger is on the view, or it is coasting) holds, however small and
  /// whatever the content is doing at the same moment: output streams in every few
  /// hundred milliseconds, so a rule that waited for a tick with the content unchanged
  /// never saw a scroll (the jumping of 15 Nov). Nothing else holds: new content, the
  /// bar, keyboard or screen resizing, and the view catching up are not his scroll. Once
  /// held it stays so until he, or the capsule or his send (which set it straight), reach
  /// the bottom: the content growing or shrinking never releases it.
  ///
  /// `bouncing`: the view is coasting back from past its end (`isBouncing`), so its move up
  /// is the rubber band, not the user: it never holds. Output streaming in the same ticks left
  /// the view short of the grown end as it sprang back, so a fling into the bounce followed
  /// and at once held again (the regression run of 27 Nov).
  static func isHeld(
    _ held: Bool, from old: Probe, to new: Probe, byHand: Bool = true, bouncing: Bool = false
  ) -> Bool {
    let sameLayout =
      old.containerHeight == new.containerHeight && old.bottomInset == new.bottomInset
      && old.topInset == new.topInset
    if byHand, !bouncing, sameLayout, new.offset < old.offset, new.shortBy > holdSlack {
      return true
    }
    if held, new.fits || (byHand && new.shortBy <= releaseSlack) { return false }
    return held
  }

  /// In the bounce after this change of geometry, from `bouncing` before it: a coasting
  /// view that has gone past its end is bouncing, and stays so as it springs back, until
  /// the scroll phase changes (the user's finger down again, or the view at rest) or the view
  /// is further short of the end than `grownBy` allows (below).
  ///
  /// `grownBy`: how much the content has grown since the bounce began. A spring-back stops
  /// at the end, so it is never more short of it than that growth (and `holdSlack`): a view
  /// that is further short is the user's flick carrying on up, in the same `.decelerating`
  /// phase, and the bounce is over. Until 2 Dec the bounce lasted the whole coast, so a
  /// drag past the end let go with a flick up never held (arch backlog 20261127112210).
  static func isBouncing(
    _ bouncing: Bool, at probe: Probe, coasting: Bool, grownBy: CGFloat
  ) -> Bool {
    coasting && (probe.shortBy < -holdSlack || (bouncing && probe.shortBy <= grownBy + holdSlack))
  }

  /// Still opening after this change of geometry, from `opening` before it: a view that
  /// should open at its end keeps being sent there until it has first reached it, laid out
  /// (some content measured), or until the user touches it. A `scrollTo` asked for as the
  /// screen appears comes before its scroll view is laid out, and is lost when the rows are
  /// all there at the first layout (a nano conversation's, kept on the phone): it opened
  /// at its start, and as the user hadn't scrolled up, no capsule showed (arch backlog
  /// 20261122081552). An agent's rows arrive after, from the harness, so its `scrollTo`
  /// lands. Not the `.initialOffset` anchor: SwiftUI re-applies that as the content
  /// changes, pulling a held view back to the end (the Mac's v1.30.7).
  ///
  /// `untilFilled`: a view whose rows arrive after it appears (an agent's, resumed from the
  /// harness) is still opening while all it holds fits: reaching the end of the few rows of
  /// its first layout isn't reaching the end of the transcript. Until then it opened with
  /// the latest resumed rows near the top, and only a small scroll sent it to the bottom
  /// (arch backlog 20261127122340).
  static func isOpening(
    _ opening: Bool, at probe: Probe, byHand: Bool, untilFilled: Bool = false
  ) -> Bool {
    guard opening, !byHand else { return false }
    if untilFilled, probe.fits { return true }
    return !(probe.contentHeight > 0 && probe.atBottom)
  }

  /// A following view the layout has pushed off its live end, to be sent back there: the
  /// bar under it (the queued prompts appearing, the composer growing a line, an ask
  /// opening) or the keyboard took height from the viewport, which keeps its offset, so
  /// the latest entries were left behind the bar (arch backlog 20261123212239). Only a
  /// change of layout, never the user's own scroll, and never while held.
  static func isPushedOffEnd(from old: Probe, to new: Probe, held: Bool, byHand: Bool) -> Bool {
    let relaid =
      old.containerHeight != new.containerHeight || old.bottomInset != new.bottomInset
      || old.topInset != new.topInset
    return !held && !byHand && relaid && !new.fits && new.shortBy > releaseSlack
  }

  /// The entries that arrived after `lastSeen` (the last entry's id when the view was
  /// held), for the capsule's count. Entry ids only grow.
  static func newCount(_ ids: [Int], after lastSeen: Int?) -> Int {
    guard let lastSeen else { return 0 }
    return ids.reduce(0) { $0 + ($1 > lastSeen ? 1 : 0) }
  }

  /// The one capsule's words while held: how many entries arrived since, or Jump to Latest
  /// when none have. The same control either way, gone once the view is at the bottom.
  static func capsuleTitle(new: Int) -> String { new > 0 ? "\(new) new" : "Jump to Latest" }
}
