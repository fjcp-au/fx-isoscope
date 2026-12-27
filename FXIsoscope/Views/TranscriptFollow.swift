import SwiftUI

extension View {
  /// A scroll view that follows its live end or holds (`TranscriptFollow`): it watches
  /// its geometry to set `isHeld` (telling `changed` each time it flips), keeps a short
  /// content at the bottom, and as the content grows a following view stays at the end
  /// (the bottom anchor) while a held one stays exactly where it is (the top anchor: rows
  /// arriving below move nothing). The caller opens it at the end with a `scrollTo`: the
  /// old `.defaultScrollAnchor(.bottom)` also set the size-changes anchor, which pulled a
  /// held view along as output arrived (the Mac's bug of 8 Nov, and the phone's). With
  /// `toEnd`, it also calls that on each change of geometry while the view is opening
  /// (`TranscriptFollow.isOpening`), for rows that are all there at its first layout;
  /// `untilFilled`, for rows that arrive after it (an agent's).
  /// `refollow` is called when a change of layout pushes a following view off its end
  /// (`TranscriptFollow.isPushedOffEnd`), to send it back.
  func followsLiveEnd(
    // `toEnd` and `refollow` last: before `changed`, a trailing `{ held in }` would bind to them.
    isHeld: Binding<Bool>, changed: @escaping (Bool) -> Void = { _ in }, toEnd: (() -> Void)? = nil,
    untilFilled: Bool = false, refollow: (() -> Void)? = nil
  ) -> some View {
    modifier(
      FollowsLiveEnd(
        isHeld: isHeld, toEnd: toEnd, untilFilled: untilFilled, refollow: refollow,
        changed: changed))
  }
}

/// `followsLiveEnd`'s body: it needs the scroll phase, to tell the user's own scrolling (his
/// finger down, or the view coasting) from the view moving for any other reason.
private struct FollowsLiveEnd: ViewModifier {
  @Binding var isHeld: Bool
  let toEnd: (() -> Void)?
  let untilFilled: Bool
  let refollow: (() -> Void)?
  let changed: (Bool) -> Void
  @State private var byHand = false
  @State private var coasting = false
  @State private var bouncing = false
  /// The content's height when the bounce began, for `isBouncing`'s `grownBy`.
  @State private var bounceContent: CGFloat = 0
  @State private var opening = true

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in
        byHand = phase == .interacting || phase == .decelerating
        coasting = phase == .decelerating
        bouncing = false
      }
      .onScrollGeometryChange(for: TranscriptFollow.Probe.self) { geometry in
        TranscriptFollow.probe(
          offset: geometry.contentOffset.y, containerHeight: geometry.containerSize.height,
          contentHeight: geometry.contentSize.height, bottomInset: geometry.contentInsets.bottom,
          topInset: geometry.contentInsets.top)
      } action: { old, new in
        if let toEnd, opening {
          opening = TranscriptFollow.isOpening(
            opening, at: new, byHand: byHand, untilFilled: untilFilled)
          if opening { toEnd() }
        }
        let wasBouncing = bouncing
        bouncing = TranscriptFollow.isBouncing(
          bouncing, at: new, coasting: coasting, grownBy: new.contentHeight - bounceContent)
        if bouncing, !wasBouncing { bounceContent = new.contentHeight }
        let held = TranscriptFollow.isHeld(
          isHeld, from: old, to: new, byHand: byHand, bouncing: bouncing)
        if let refollow,
          TranscriptFollow.isPushedOffEnd(from: old, to: new, held: held, byHand: byHand)
        {
          refollow()
        }
        guard held != isHeld else { return }
        isHeld = held
        changed(held)
      }
      // The geometry's action fires only on a change after its first value: a screen
      // whose first layout is already final would get none, so once, after layout, the
      // view is sent to its end if it is still opening (isos/reviewer, 22 Nov).
      .task {
        guard let toEnd else { return }
        try? await Task.sleep(for: .milliseconds(150))
        if opening, !byHand { toEnd() }
      }
      .defaultScrollAnchor(.bottom, for: .alignment)
      .defaultScrollAnchor(isHeld ? .top : .bottom, for: .sizeChanges)
  }
}

/// While a transcript is held, the one capsule: back to the live end, with how many
/// entries arrived since (`TranscriptFollow.capsuleTitle`).
struct JumpToLatestButton: View {
  let newCount: Int
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(TranscriptFollow.capsuleTitle(new: newCount), systemImage: "arrow.down")
        .font(.callout.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
    .buttonStyle(.plain)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5))
    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    .padding(.bottom, 10)
    .accessibilityLabel(newCount > 0 ? "Jump to latest, \(newCount) new" : "Jump to latest")
    .accessibilityIdentifier("jump-to-latest")
  }
}
