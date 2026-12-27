import SwiftUI
import UIKit

/// A tap on the status bar scrolls the scroll view under it to the top (iOS's own
/// `scrollsToTop`). On the transcript, the user's taps that just miss the back button land
/// there and throw him to the top (15 Nov), so the transcript turns it off; a tap on the
/// title scrolls to the top instead (`HarnessAgentScreen`).
extension View {
  /// The nearest scroll view around this view ignores status-bar taps.
  func ignoresStatusBarTap() -> some View { background(StatusBarTapOff().frame(width: 0, height: 0)) }

  /// The nearest scroll view around this view moves only up and down: a drag that starts
  /// mostly vertical stays vertical (directional lock), it never bounces sideways, and
  /// it shows no horizontal indicator (arch backlog 20261116064615).
  func scrollsOnlyVertically() -> some View { background(VerticalOnly().frame(width: 0, height: 0)) }
}

private struct VerticalOnly: UIViewRepresentable {
  func makeUIView(context: Context) -> Probe { Probe() }
  func updateUIView(_ view: Probe, context: Context) { view.apply() }

  final class Probe: UIView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      apply()
    }

    func apply() {
      var up = superview
      while let view = up {
        if let scroll = view as? UIScrollView {
          scroll.isDirectionalLockEnabled = true
          scroll.alwaysBounceHorizontal = false
          scroll.showsHorizontalScrollIndicator = false
          return
        }
        up = view.superview
      }
    }
  }
}

private struct StatusBarTapOff: UIViewRepresentable {
  func makeUIView(context: Context) -> Probe { Probe() }
  func updateUIView(_ view: Probe, context: Context) { view.apply() }

  final class Probe: UIView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      apply()
    }

    func apply() {
      var up = superview
      while let view = up {
        if let scroll = view as? UIScrollView {
          scroll.scrollsToTop = false
          return
        }
        up = view.superview
      }
    }
  }
}
