import Foundation

/// Which demo `FX_DEMO` asks for: a set of pretend shared windows (`DemoHarness`) on
/// pretend Macs. `1` (or any unknown word) is the standard set; the others set up a state
/// the UI tests and screenshots need to reach.
enum DemoScenario: String, Sendable {
  /// Two Macs: fx-agents and fx-research on the MacBook Air, fx-home on the Mac mini.
  case standard = "1"
  /// Nothing paired yet.
  case unpaired
  /// The standard windows, but fx-agents doesn't answer.
  case offline
  /// The standard windows, with an approval ("Phone notifications") and a question
  /// ("Rust port") longer than the screen.
  case longAsk
  /// The standard windows, with "Release notes" holding a long transcript, an approval
  /// open, and MICA's output arriving all the time, for following and holding.
  case streaming
  /// The standard windows, with "Phone notifications" holding rows that want more width
  /// than the screen has: a code block, a table, a long path and URL, a long tool call.
  case wide
  /// The standard windows, with "Phone notifications"'s approved command run in its shell,
  /// so its transcript row opens the terminal at it.
  case shellRun = "shell-run"
  /// The standard windows, with "Release notes" partway through a counted job
  /// (`set-progress`: 3 of 7 tests), for the list's bar and the agent screen's header.
  case progress
  /// The standard windows, with an agent attached to fx-isoscope's `README.md`, a file the
  /// tree lists and no view has open (item 142248): one row for the file, its agent under it.
  case fileAgent = "file-agent"
  /// The standard windows, with agents named coord-* in fx-isoscope: one carrying every mark
  /// after its name (034448), and a long name that wraps (120153).
  case marks
  /// The standard windows, with "Release notes" holding `loadRows` earlier rows; once the
  /// phone attaches, a reply streams in as chunks (item 231937). The UI test compares the
  /// CPU the app spent for 20 rows and for 400.
  case streamLoad = "stream-load"
  /// The standard windows, with "Phone notifications"'s approval holding two commands
  /// (the card's "Command 1 of 2").
  case twoCommands = "two-commands"

  /// The earlier rows `streamLoad` seeds: `FX_DEMO_ROWS`, else 20.
  static func loadRows(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
    environment["FX_DEMO_ROWS"].flatMap(Int.init) ?? 20
  }

  /// `streamLoad`'s reply: this many chunks of 40 characters, one every 80 ms.
  static let loadChunks = 200
  static let loadChunkInterval: TimeInterval = 0.08

  /// The scenario `FX_DEMO` names; nil when it's unset or empty (the real app).
  init?(environment: [String: String]) {
    guard let value = environment["FX_DEMO"], !value.isEmpty else { return nil }
    self = DemoScenario(rawValue: value) ?? .standard
  }

  /// Whether the UI tests launched the app (`FX_UI_TEST=1`, with `FX_DEMO`): animations
  /// off (XCUITest waits for each to finish) and the `streaming` scenario's output
  /// quicker. The same behaviour, sooner; never set outside the UI tests.
  static func isUITesting(
    _ environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    environment["FX_UI_TEST"] == "1" && DemoScenario(environment: environment) != nil
  }

  /// `isUITesting()` for this launch. Under the UI tests nothing moves for ever either
  /// (the status icons' pulse, the working arc): XCUITest waits for the app to be idle
  /// after every step, so a perpetual animation cost each step its two-second cap.
  static let uiTesting = isUITesting()

  /// How often the `streaming` scenario writes an entry: every 1.5 s, or every 0.5 s
  /// under the UI tests.
  static func streamingInterval(uiTesting: Bool = uiTesting) -> TimeInterval {
    uiTesting ? 0.5 : 1.5
  }

  /// The URL scheme of `resetURL`; registered in `Info.plist`.
  static let resetScheme = "fxisoscope-demo"

  /// The scenario a demo reset link names, `fxisoscope-demo://reset?scenario=streaming`
  /// (an unknown or missing one is the standard set); nil for any other link. The UI
  /// tests open one to start a test afresh without relaunching the app (`FXIsoscopeApp`).
  init?(resetURL url: URL) {
    guard url.scheme == Self.resetScheme, url.host() == "reset" else { return nil }
    let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "scenario" }?.value ?? ""
    self = DemoScenario(rawValue: value) ?? .standard
  }
}
