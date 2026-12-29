import SwiftUI

/// FXIsoscope: the iPhone remote control for MACS (FXMacroscope) on a Mac. It shows
/// the Mac's shared windows (fx-macroharness over HTTP) and writes back to them; it runs
/// nothing itself.
@main
struct FXIsoscopeApp: App {
  /// The APNs token and background pushes (`PushCenter`).
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var state = AppState()
  /// How many demo resets this launch has had.
  @State private var demoGeneration = 0

  init() {
    // First, so every later line has its file (`Documents/logs/fx-isoscope/`).
    AppLog.start()
    // Listening from launch, so a keyboard already up when a screen first asks is known.
    _ = SoftwareKeyboard.shared
    // The UI tests run with no animations: XCUITest waits for each one to finish.
    if DemoScenario.uiTesting { UIView.setAnimationsEnabled(false) }
    // How hot the phone says it is, every 30 s, in the connection log (item 231937).
    if DemoScenario(environment: ProcessInfo.processInfo.environment) == nil {
      ThermalLog.shared.start()
    }
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(state)
        // A new state is a new root: its stacks, sheets and alerts start afresh.
        .id(ObjectIdentifier(state))
        .transaction { transaction in
          if DemoScenario.uiTesting {
            transaction.disablesAnimations = true
            transaction.animation = nil
          }
        }
        .overlay(alignment: .topLeading) {
          if state.isDemo { DemoGenerationMark(generation: demoGeneration) }
        }
        .onOpenURL { url in
          // Working Copy's x-callback, back from a nanoagent's git command.
          if WorkingCopyBridge.shared.handle(url) { return }
          let live = SpeakActivityController.shared
          switch OpenedURL(url, isDemo: state.isDemo, liveKey: { live.accepts(key: $0) }) {
          case .liveActivity(let dictate):
            // A tap on the Live Activity: the conversation spoken to last; on its mic,
            // dictating through FXDictate.
            live.tapped(dictating: dictate)
          case .demoReset(let scenario):
            // The UI tests start each test afresh this way instead of relaunching.
            // Nothing is saved in demo mode, so a new state is the same as a new launch.
            DemoStateBoard.shared.clear()
            state = AppState(demo: scenario)
            demoGeneration += 1
          case .demoNotify(let notification):
            // A notification to tap, as a harness's push (`NotificationTapUITests`).
            Task { await notification.post(in: state) }
          case .nothing:
            // `fxisoscope://` (FXDictate's way back) and anything else: the app is in
            // front now, as it was.
            break
          }
        }
    }
    // The iPad's menu bar (and a hardware keyboard's shortcuts): the editor's commands.
    .commands { EditorCommands() }
  }
}

/// Demo mode only: an invisible element naming the reset the screen is from,
/// `demo-generation-N`, so a UI test waits for the new root rather than finding the old.
/// Its value is the demo harnesses' agents (`DemoStateBoard`), for a failing test's summary.
private struct DemoGenerationMark: View {
  let generation: Int

  var body: some View {
    Color.clear
      .frame(width: 1, height: 1)
      .accessibilityElement()
      .accessibilityLabel("Demo")
      .accessibilityIdentifier("demo-generation-\(generation)")
      .accessibilityValue(DemoStateBoard.shared.text)
      .allowsHitTesting(false)
  }
}

// measure run for 124135: one-file change, not for merging.
