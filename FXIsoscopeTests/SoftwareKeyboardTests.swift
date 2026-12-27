import Foundation
import Testing
import UIKit

@testable import FXIsoscope

/// Which keyboard frames count as an on-screen keyboard, for Hide Keyboard: not the short
/// bar iOS shows with a hardware keyboard, and not one moving off the screen.
@MainActor
struct SoftwareKeyboardTests {
  private let screen: CGFloat = 874

  @Test func anIPhonesKeyboardCounts() {
    let frame = CGRect(x: 0, y: screen - 336, width: 402, height: 336)
    #expect(SoftwareKeyboard.isOnScreenKeyboard(frame: frame, screenHeight: screen))
  }

  @Test func aHardwareKeyboardsBarDoesnt() {
    let shortcuts = CGRect(x: 0, y: screen - 55, width: 820, height: 55)
    let terminalBar = CGRect(x: 0, y: screen - 103, width: 820, height: 103)
    #expect(!SoftwareKeyboard.isOnScreenKeyboard(frame: shortcuts, screenHeight: screen))
    #expect(!SoftwareKeyboard.isOnScreenKeyboard(frame: terminalBar, screenHeight: screen))
  }

  @Test func aKeyboardBelowTheScreenDoesnt() {
    let leaving = CGRect(x: 0, y: screen, width: 402, height: 336)
    #expect(!SoftwareKeyboard.isOnScreenKeyboard(frame: leaving, screenHeight: screen))
  }

  @Test func theGrabberDismissesPastAShortDragDown() {
    #expect(!KeyboardGrabber.dismisses(translation: 5))
    #expect(!KeyboardGrabber.dismisses(translation: -40), "up is not down")
    #expect(KeyboardGrabber.dismisses(translation: KeyboardGrabber.dismissDistance))
  }

  /// Always drawn but in the demo, FXDictate reachable or not (arch backlog 20261122051627).
  @Test func theMicIsDrawnUnlessItsTheDemo() {
    #expect(DictateButton.isDrawn(isDemo: false))
    #expect(!DictateButton.isDrawn(isDemo: true))
  }

  @Test func theNotificationsFrameIsRead() {
    let up = Notification(
      name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
      userInfo: [UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: 500, width: 402, height: 336)])
    #expect(SoftwareKeyboard.isOnScreenKeyboard(up))
    let none = Notification(name: UIResponder.keyboardWillChangeFrameNotification)
    #expect(!SoftwareKeyboard.isOnScreenKeyboard(none), "no frame, no keyboard")
  }
}
