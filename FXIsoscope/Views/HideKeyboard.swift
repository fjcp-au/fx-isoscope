import SwiftUI
import UIKit

/// Whether the on-screen keyboard is up. With a hardware keyboard (an iPad's) iOS still
/// sends keyboard notifications for the short bar it shows, so a frame shorter than
/// `minimumHeight` doesn't count: there's nothing to hide.
@MainActor
@Observable
final class SoftwareKeyboard {
  static let shared = SoftwareKeyboard()

  private(set) var isShown = false
  /// Taller than any bar shown with a hardware keyboard (the shortcut bar, a terminal's
  /// key bar), shorter than any on-screen keyboard.
  nonisolated static let minimumHeight: CGFloat = 150

  @ObservationIgnored private var observers: [NSObjectProtocol] = []

  private init() {
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
      ) { note in
        // Delivered on the main queue, so the notification never leaves the main thread.
        nonisolated(unsafe) let note = note
        MainActor.assumeIsolated {
          SoftwareKeyboard.shared.isShown = SoftwareKeyboard.isOnScreenKeyboard(note)
        }
      },
      center.addObserver(
        forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated { SoftwareKeyboard.shared.isShown = false }
      },
    ]
  }

  /// The keyboard's end frame is an on-screen keyboard's: tall enough, and on the screen.
  static func isOnScreenKeyboard(_ note: Notification) -> Bool {
    guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return false }
    let screenHeight = (note.object as? UIScreen)?.bounds.height ?? .infinity
    return isOnScreenKeyboard(frame: frame, screenHeight: screenHeight)
  }

  nonisolated static func isOnScreenKeyboard(frame: CGRect, screenHeight: CGFloat) -> Bool {
    frame.height >= minimumHeight && frame.minY < screenHeight
  }
}

/// Puts the keyboard away from an agent session's composer: a full-width bar with a short
/// capsule handle, just above the on-screen keyboard (replacing the Hide Keyboard button
/// beside the field). Dragging it down puts the keyboard away, the bar following the
/// finger meanwhile; so does a tap. A tap on the field brings the keyboard back, with the
/// text as it was. (A terminal keeps the Hide Keyboard key at the end of its key bar.)
struct KeyboardGrabber: View {
  let action: () -> Void
  @State private var drag: CGFloat = 0

  /// How far down a drag must go to put the keyboard away.
  static let dismissDistance: CGFloat = 24

  static func dismisses(translation: CGFloat) -> Bool { translation >= dismissDistance }

  var body: some View {
    Capsule()
      .fill(Color.secondary.opacity(0.6))
      .frame(width: 44, height: 5)
      .frame(maxWidth: .infinity, minHeight: 24)
      .contentShape(Rectangle())
      .offset(y: max(drag, 0))
      .gesture(
        DragGesture(minimumDistance: 4)
          .onChanged { value in
            drag = value.translation.height
            if Self.dismisses(translation: value.translation.height) { action() }
          }
          .onEnded { _ in drag = 0 }
      )
      .onTapGesture(perform: action)
      .accessibilityElement()
      .accessibilityLabel("Hide Keyboard")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, action)
      .accessibilityIdentifier("keyboard-grabber")
  }
}
