import CarPlay
import UIKit

/// The CarPlay scene: one voice control template, listening from the moment it opens (arch's
/// `docs/nanoagents-carplay-design.md`). It shares the phone's `NanoAgents`, so the car's
/// conversations are the phone's, marked with a car.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private var controller: CarPlayController?

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController
  ) {
    // First: a running trial on the phone ends here, before the car's loop takes the audio.
    CarPlayConnection.shared.connect()
    let controller = CarPlayController(interface: interfaceController, agents: .shared)
    self.controller = controller
    controller.start(scene: templateApplicationScene)
  }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnectInterfaceController interfaceController: CPInterfaceController
  ) {
    controller?.end()
    controller = nil
    CarPlayConnection.shared.connected = false
  }

  /// The car's screen left the foreground: the loop ends (no audio background mode), the car
  /// stays connected.
  func sceneDidEnterBackground(_ scene: UIScene) {
    controller?.sceneDidEnterBackground()
  }

  /// The car's screen is back: New/Talk shows again.
  func sceneWillEnterForeground(_ scene: UIScene) {
    controller?.sceneWillEnterForeground()
  }
}

/// Shows the voice loop's state in the car: the voice control template with a state each for
/// listening, thinking, speaking, an error and waiting, each with its buttons, and Recent in
/// the navigation bar.
@MainActor
final class CarPlayController {
  private let interface: CPInterfaceController
  private let agents: NanoAgents
  private let loop: CarVoiceLoop
  private var template: CPVoiceControlTemplate?
  private var lifecycle: CarSceneLifecycle?
  private weak var scene: UIScene?
  /// Lets the lifecycle go on if the template's completion never comes (it begins the loop only
  /// when the scene is in front).
  private var fallback: Task<Void, Never>?

  /// How long the template may take to show before the loop begins regardless.
  static let showTimeout: Duration = .seconds(3)

  /// Conversations the Recent list offers.
  static let recentCount = 8

  init(interface: CPInterfaceController, agents: NanoAgents) {
    self.interface = interface
    self.agents = agents
    loop = CarVoiceLoop(
      recognizer: AppleSpeechRecognizer(), synthesizer: AppleSpeechSynthesizer(), audio: AppleCarAudioSession(),
      notes: CarNotes.shared,
      newAnswerer: { agents.newCarSession() }, resumeAnswerer: { agents.carSession(id: $0) })
  }

  /// Shows the template, and starts listening once it is shown and the car's screen is in
  /// front: Apple's CarPlay guide allows recording only with the voice control template, and
  /// the audio session is taken only when ready to use it. Before 1.128.1 the loop began at once
  /// and the session was activated before the template showed.
  func start(scene: UIScene) {
    let template = CPVoiceControlTemplate(voiceControlStates: makeStates())
    template.leadingNavigationBarButtons = [
      CPBarButton(title: "Recent", handler: CarCallback.barButton { [weak self] in self?.showRecent() })
    ]
    self.template = template
    self.scene = scene
    fallback?.cancel()
    loop.onState = { [weak self] state in self?.show(state) }
    lifecycle = CarSceneLifecycle(loop: loop) { [weak self] state in self?.show(state) }
    CarAudioLog.record("car connected, scene \(Self.describe(scene.activationState)); showing the template")
    interface.setRootTemplate(
      template, animated: false,
      completion: CarCallback.completion { [weak self] shown, error in self?.templateCompleted(shown, error) })
    fallback = Task { [weak self] in
      try? await Task.sleep(for: Self.showTimeout)
      guard !Task.isCancelled else { return }
      self?.completionTimedOut()
    }
  }

  /// Whether the scene is in front now; a scene that is gone is not.
  private var sceneInFront: Bool {
    let state = scene?.activationState
    return state == .foregroundActive || state == .foregroundInactive
  }

  /// The template's completion: the lifecycle begins the loop when the car's screen is in
  /// front, else when it comes to the front; a template that wasn't shown never begins it.
  private func templateCompleted(_ shown: Bool, _ error: String) {
    if let state = scene?.activationState { CarAudioLog.record("scene \(Self.describe(state))") }
    lifecycle?.templateCompleted(shown: shown, inFront: sceneInFront, error: error)
  }

  /// The wait ran out with no completion: it begins only with the scene in front.
  private func completionTimedOut() {
    lifecycle?.completionTimedOut(inFront: sceneInFront)
  }

  private static func describe(_ state: UIScene.ActivationState) -> String {
    switch state {
    case .unattached: "unattached"
    case .foregroundActive: "foreground, active"
    case .foregroundInactive: "foreground, inactive"
    case .background: "background"
    @unknown default: "unknown"
    }
  }

  /// The scene went to the background: the loop ends, the template stays, showing New.
  func sceneDidEnterBackground() { lifecycle?.didEnterBackground() }

  /// The scene is back: shows New/Talk again, or, when it came to the front before the loop
  /// first began, begins it.
  func sceneWillEnterForeground() {
    lifecycle?.willEnterForeground()
  }

  /// The car disconnected: nothing listens or speaks, the audio session is let go.
  func end() {
    fallback?.cancel()
    loop.onState = nil
    loop.end()
    template = nil
    lifecycle = nil
  }

  // MARK: States

  private enum StateID {
    static let idle = "idle"
    static let listening = "listening"
    static let thinking = "thinking"
    static let speaking = "speaking"
    static let failed = "failed"
    static let ended = "ended"
  }

  private func show(_ state: CarVoiceState) {
    let id: String
    switch state {
    case .idle: id = StateID.idle
    case .listening: id = StateID.listening
    case .thinking: id = StateID.thinking
    case .speaking: id = StateID.speaking
    case .failed: id = StateID.failed
    case .ended: id = StateID.ended
    }
    template?.activateVoiceControlState(withIdentifier: id)
  }

  private func makeStates() -> [CPVoiceControlState] {
    [
      state(StateID.listening, ["Listening…", "Listening"], "mic.fill", [endButton()]),
      state(StateID.thinking, ["Thinking…", "Thinking"], "ellipsis", [stopButton(), endButton()]),
      state(StateID.speaking, ["Speaking…", "Speaking"], "speaker.wave.2.fill", [stopButton(), endButton()]),
      state(
        StateID.failed, ["Something went wrong", "Error"], "exclamationmark.triangle.fill",
        [retryButton(), endButton()]),
      state(StateID.idle, ["Tap Talk to speak", "Waiting"], "mic.slash.fill", [talkButton(), endButton()]),
      state(StateID.ended, ["Ended", "Ended"], "checkmark.circle.fill", [talkButton("New")]),
    ]
  }

  private func state(_ id: String, _ titles: [String], _ symbol: String, _ buttons: [CPButton]) -> CPVoiceControlState {
    let configuration = UIImage.SymbolConfiguration(pointSize: 100, weight: .regular)
    let image = UIImage(systemName: symbol, withConfiguration: configuration)?
      .withTintColor(.white, renderingMode: .alwaysOriginal)
    let state = CPVoiceControlState(identifier: id, titleVariants: titles, image: image, repeats: false)
    state.actionButtons = Array(buttons.prefix(CPVoiceControlState.maximumActionButtonCount))
    return state
  }

  // MARK: Buttons

  private func button(_ title: String, _ symbol: String, _ action: @escaping @MainActor @Sendable (CarVoiceLoop) -> Void)
    -> CPButton
  {
    let image = UIImage(systemName: symbol) ?? UIImage()
    // Made outside the main actor (`CarCallback`): CarPlay may call it on any thread.
    let button = CPButton(
      image: image,
      handler: CarCallback.button { [weak self] in
        guard let self else { return }
        CarAudioLog.record("button \(title), state \(loop.state)")
        action(loop)
        CarAudioLog.record("button \(title) done, state \(loop.state)")
      })
    button.title = title
    return button
  }

  private func stopButton() -> CPButton { button("Stop", "stop.fill") { $0.stop() } }
  private func endButton() -> CPButton { button("End", "xmark") { $0.end() } }
  private func retryButton() -> CPButton { button("Retry", "arrow.clockwise") { $0.retry() } }
  private func talkButton(_ title: String = "Talk") -> CPButton { button(title, "mic.fill") { $0.talk() } }

  // MARK: Recent

  /// The latest conversations, to carry one on. Listening ends while the list shows.
  private func showRecent() {
    CarAudioLog.record("button Recent, state \(loop.state)")
    loop.end()
    var items: [CPListItem] = []
    let new = CPListItem(text: "New conversation", detailText: nil)
    new.handler = CarCallback.listItem { [weak self] in self?.chose(nil) }
    items.append(new)
    for summary in agents.summaries.prefix(Self.recentCount) {
      let item = CPListItem(
        text: summary.title,
        detailText: summary.lastActivity.formatted(.relative(presentation: .named)))
      let id = summary.id
      item.handler = CarCallback.listItem { [weak self] in self?.chose(id) }
      items.append(item)
    }
    let list = CPListTemplate(title: "Recent", sections: [CPListSection(items: items)])
    // With no completion, a failure to push throws (the app would end): it is logged instead,
    // and the car goes on with a new conversation.
    interface.pushTemplate(
      list, animated: true,
      completion: CarCallback.completion { [weak self] shown, error in
        CarAudioLog.record(shown ? "Recent shown" : "Recent not shown: \(error)")
        if !shown { self?.loop.begin() }
      })
  }

  private func chose(_ id: String?) {
    CarAudioLog.record("Recent chose \(id == nil ? "a new conversation" : "a conversation")")
    interface.popToRootTemplate(
      animated: true,
      completion: CarCallback.completion { shown, error in
        if !shown { CarAudioLog.record("back from Recent failed: \(error)") }
      })
    if let id { loop.carryOn(id) } else { loop.begin() }
  }
}
