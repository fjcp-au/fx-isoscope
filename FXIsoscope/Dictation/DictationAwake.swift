import UIKit

/// What `DictationAwake` switches: `UIApplication`'s idle timer, behind a seam so the
/// mapping from dictation to the timer is tested without UIKit.
@MainActor protocol IdleTimerControl: AnyObject {
  var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: IdleTimerControl {}

/// Keeps the phone from auto-locking while FXDictate is recording (16 Nov): each
/// dictation button on screen reports whether it is drawing the red microphone, and the idle
/// timer is off while any does with the app in front. It goes back on the moment none does:
/// stopped, failed, cancelled, the screen gone, or the app out of the front. Only works with
/// FXIsoscope in the foreground; locking by hand still locks.
///
/// It only undoes its own change: nothing else in the app sets the idle timer, and if
/// something ever does, this never sets it back on top of that.
@MainActor final class DictationAwake {
  static let shared = DictationAwake(timer: UIApplication.shared)

  private let timer: IdleTimerControl
  /// The buttons drawing a recording right now, by the id each reports under.
  private var recording: Set<UUID> = []
  /// This object turned the idle timer off, so it is the one to turn it back on.
  private var holding = false

  init(timer: IdleTimerControl) {
    self.timer = timer
  }

  /// Whether a button keeps the phone awake: it is drawing the recording, is on screen, and
  /// the app is in front.
  static func keepsAwake(state: FXDictateClient.State, onScreen: Bool, sceneActive: Bool) -> Bool {
    state == .recording && onScreen && sceneActive
  }

  /// One button's word (`id` is its own): `true` while it keeps the phone awake.
  func report(_ id: UUID, awake: Bool) {
    if awake { recording.insert(id) } else { recording.remove(id) }
    apply()
  }

  private func apply() {
    if !recording.isEmpty && !holding {
      holding = true
      timer.isIdleTimerDisabled = true
    } else if recording.isEmpty && holding {
      holding = false
      timer.isIdleTimerDisabled = false
    }
  }
}
