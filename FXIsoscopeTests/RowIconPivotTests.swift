import MacsShared
import MacsSharedCore
import QuartzCore
import Testing
import UIKit

/// Item 020919: a working sparkle spun around one of its tips, not its centre (30 Nov,
/// FXIsoscope 1.183.0). The icon is scopekit's `RowIconView`; a redraw while its spinner was
/// turned set the spinner's `frame`, which reads the turn and shrinks its bounds, so the
/// glyph sat off the pivot. These drive the view as `RowIcon` does on the phone.
@MainActor
struct RowIconPivotTests {
  private static let side: CGFloat = 20
  private static let working = RowIconLook(shape: .sparkle, tone: .working, motion: .pulse)

  /// The spinner pivots on its own centre, and the glyph sits on that centre.
  private func expectCentred(_ view: RowIconView) {
    let spinner = view.icon.spinner
    let box = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
    #expect(spinner.bounds == box)
    #expect(spinner.position == CGPoint(x: box.midX, y: box.midY))
    #expect(spinner.anchorPoint == CGPoint(x: 0.5, y: 0.5))
    for layer in [view.icon.glyph, view.icon.rays] {
      #expect(layer.frame.midX == spinner.bounds.midX)
      #expect(layer.frame.midY == spinner.bounds.midY)
    }
  }

  /// A working icon kicked mid-spin, laid out at its side.
  private func kicked() -> RowIconView {
    let view = RowIconView(size: Self.side)
    view.look = Self.working
    view.icon.visible = true
    view.kick()
    // A spin's model value is a turn: hold one, so the test doesn't hang on the angle.
    view.icon.spinner.transform = CATransform3DMakeRotation(.pi / 4, 0, 0, 1)
    return view
  }

  private func layOut(_ view: RowIconView) {
    view.setNeedsLayout()
    view.layoutIfNeeded()
    view.icon.layoutIfNeeded()
  }

  /// `RowIcon` sets the look and kicks in `updateUIView`, before the view's first layout.
  @Test func theFirstLayoutAfterAKickKeepsThePivotAtTheCentre() {
    let view = kicked()
    layOut(view)
    expectCentred(view)
  }

  /// A relayout (a row scrolled back, a size change) while turned.
  @Test func aRelayoutWhileTurnedKeepsThePivotAtTheCentre() {
    let view = RowIconView(size: Self.side)
    view.look = Self.working
    view.icon.visible = true
    layOut(view)
    view.kick()
    view.icon.spinner.transform = CATransform3DMakeRotation(.pi / 4, 0, 0, 1)
    // A new scale redraws, as a move to another screen or a trait change does.
    view.icon.contentsScale = 7
    layOut(view)
    expectCentred(view)
  }
}
