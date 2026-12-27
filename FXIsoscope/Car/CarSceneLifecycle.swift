/// What the car's scene does to the voice loop: when the conversation first begins, and what the
/// scene going to the background and coming back does to it. Nothing listens or speaks while the
/// scene is in the background (the app holds no audio background mode), and coming back shows
/// New/Talk again rather than a loop that is no longer there.
///
/// The first begin waits for the voice control template to be shown and the scene to be in
/// front (Apple's CarPlay guide allows recording only with that template, and the audio session
/// is taken only when ready to use it), and happens once. Apart from the CarPlay types so the
/// fake loop of the tests can drive it.
@MainActor
final class CarSceneLifecycle {
  /// What is known of the template's showing.
  private enum Template {
    /// No completion yet.
    case unknown
    /// Shown (or assumed shown, when the completion never came).
    case shown
    /// The car refused it: the loop never begins on this connection.
    case failed
  }

  private let loop: CarVoiceLoop
  private let show: @MainActor (CarVoiceState) -> Void
  private let log: (String) -> Void
  private var template = Template.unknown
  /// Whether the loop has begun for this connection.
  private(set) var begun = false

  /// `show` puts a loop state on the car's screen.
  init(
    loop: CarVoiceLoop, log: @escaping (String) -> Void = { CarAudioLog.record($0) },
    show: @escaping @MainActor (CarVoiceState) -> Void
  ) {
    self.loop = loop
    self.log = log
    self.show = show
  }

  // MARK: Starting

  /// `setRootTemplate`'s completion. Shown: the loop begins now if the scene is in front, else
  /// when it comes to the front. Not shown: it never begins.
  func templateCompleted(shown: Bool, inFront: Bool, error: String) {
    guard template == .unknown else { return }
    guard shown else {
      template = .failed
      log("the voice control template was not shown (\(error)); not listening")
      return
    }
    template = .shown
    log("template shown, scene \(inFront ? "in front" : "not in front")")
    beginIfReady(inFront: inFront, why: "the template is shown")
  }

  /// The wait for the completion ran out. Nothing to do when the completion has come (or
  /// failed); otherwise the template is taken as shown, and the loop begins if the scene is in
  /// front, else when it comes to the front.
  func completionTimedOut(inFront: Bool) {
    guard template == .unknown else { return }
    template = .shown
    log("the template's completion never came; scene \(inFront ? "in front" : "not in front")")
    beginIfReady(inFront: inFront, why: "the template's completion never came")
  }

  private func beginIfReady(inFront: Bool, why: String) {
    guard !begun, template == .shown else { return }
    guard inFront else {
      log("waiting for the car's screen to come to the front")
      return
    }
    begun = true
    log("starting the conversation: \(why)")
    loop.begin()
  }

  // MARK: The scene

  /// The scene went to the background: the conversation ends and the audio session is let go.
  /// The car stays connected, and the screen shows the ended state with its New button.
  func didEnterBackground() {
    loop.end()
    show(loop.state)
  }

  /// The scene comes back. Before the first begin, with the template shown, it begins the
  /// loop. Otherwise it shows the loop's state again (ended, with New, unless it was started
  /// since), and nothing starts listening until the driver taps New or Talk.
  func willEnterForeground() {
    guard !begun, template == .shown else {
      show(loop.state)
      return
    }
    beginIfReady(inFront: true, why: "the car's screen came to the front")
  }
}
