import Foundation

/// What a URL opening the app does (`FXIsoscopeApp.onOpenURL`), decided here so it can be
/// tested. Any app or web page can open the app's schemes, so only the demo's links act, and
/// only in demo mode, and the Live Activity's tap link only with its key.
enum OpenedURL: Equatable {
  /// A tap on the "Speak to …" Live Activity (`fxisoscope://live?key=K`, K this app's own):
  /// the conversation spoken to last opens (`RootView.openSpoken`); `dictate`, from the
  /// activity's mic (`&dictate=1`), starts an FXDictate recording into its composer.
  case liveActivity(dictate: Bool)
  /// The demo reset (`fxisoscope-demo://reset`): the UI tests start each test afresh this way.
  case demoReset(DemoScenario)
  /// A notification to tap, posted as a harness's push (`fxisoscope-demo://notify`).
  case demoNotify(DemoNotification)
  /// Nothing: the app only comes to the front, as it was.
  case nothing

  /// The way back from FXDictate (1.29.0): it opens this once it's recording.
  /// `fxisoscope://`, with any path or query, never acts, never routes and never reaches
  /// the demo; the one exception is the Live Activity's link with this app's key.
  static let scheme = "fxisoscope"
  static let dictationReturn = URL(string: "\(scheme)://dictating")!

  /// `liveKey`: whether a Live Activity link's key is this app's (`SpeakActivityController`).
  init(_ url: URL, isDemo: Bool, liveKey: (String) -> Bool = { _ in false }) {
    if let key = SpeakLink.key(of: url) {
      self = liveKey(key) ? .liveActivity(dictate: SpeakLink.dictates(url)) : .nothing
      return
    }
    guard isDemo, url.scheme == DemoScenario.resetScheme else {
      self = .nothing
      return
    }
    if let scenario = DemoScenario(resetURL: url) {
      self = .demoReset(scenario)
    } else if let notification = DemoNotification(url: url) {
      self = .demoNotify(notification)
    } else {
      self = .nothing
    }
  }
}
