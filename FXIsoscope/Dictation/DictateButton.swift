import SwiftUI
import UIKit

/// The composer's dictation button, fed by FXDictate (`FXDictateClient`, the user's push-to-talk
/// app): with nothing recording it starts a recording (1.30.0), by a bounce through FXDictate
/// (iOS lets only the Action Button start the microphone in the background, so FXDictate comes
/// to the front for an instant, starts, and opens `fxisoscope://` to come back); while
/// recording it stops it and puts the text in the composer, with no keyboard. With a fresh
/// transcript waiting, not yet inserted anywhere, it takes that.
///
/// Always drawn, except in demo mode (where the simulator's container is there without
/// FXDictate): The user lost the mic once with no clue why (1.137.1; arch backlog
/// 20261122051627), so a mic that can't work is drawn greyed and a tap says why. FXDictate
/// out of reach (`.unavailable`: no app group container, so no entitlement at run time) is
/// asked again on appearing and on a tap; the container is there whenever this app has the
/// entitlement, FXDictate or not. Whether FXDictate is installed is found by trying: iOS 27
/// retired asking first (`canOpenURL`, item 110955), so a start that doesn't take the app
/// out of the front marks it missing, greyed, and says so (arch backlog 20261112102207); a
/// later tap tries again.
///
/// `inFront` tells the composer whether the transcript it takes next was both started and
/// stopped with FXIsoscope in front (`sendsAtOnce`): set just before each take.
///
/// `startNow`, set by the screen opened from the Live Activity's mic (arch backlog
/// 20261127100936), acts as one tap on this button as soon as the app is in front with the
/// composer on screen, then goes back to false.
struct DictateButton: View {
  @Binding var inFront: Bool
  var startNow: Binding<Bool> = .constant(false)
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  /// False in a greyed-out composer (the session ended): it takes nothing by itself.
  @Environment(\.isEnabled) private var isEnabled
  @State private var showingHint = false
  /// FXDictate is on this iPhone, as the last start found (`installed(afterStartLeftFront:)`),
  /// or as its own state shows (recording, transcribing or waiting).
  @State private var installed = true
  @State private var showingMissing = false
  /// Tapped to start, and not back from FXDictate yet: drawn as recording, so the way back
  /// shows no flash of idle before the foreground `refresh()`.
  @State private var starting = false
  /// The app left the front since the tap to start.
  @State private var leftSinceStart = false
  /// The client's state as last seen with the app in front and this composer on screen: the
  /// foreground `refresh()` and appearing reset it, so only a change seen after that counts
  /// for `takesAtOnce`.
  @State private var lastSeen = FXDictateClient.State.unavailable
  /// This composer is on screen (between appearing and disappearing).
  @State private var onScreen = false
  /// The user tapped to stop: the client takes that transcript itself, when it's saved.
  @State private var stopTapped = false
  /// The recording under way began with the app in front (by the Action Button, or by this
  /// button's bounce through FXDictate) and the app hasn't left the front since.
  @State private var startedInFront = false

  /// This button's claim on `DictationAwake`.
  @State private var awakeID = UUID()

  private var client: FXDictateClient { .shared }

  /// Whether the button is drawn at all (the composer leaves room for it inside the field):
  /// always, but in the demo.
  static func isDrawn(isDemo: Bool) -> Bool { !isDemo }

  private var shown: FXDictateClient.State { Self.shown(client.state, starting: starting) }

  /// The phone stays awake while this button draws the red microphone (the same `shown` that
  /// picks the icon), on screen, with the app in front.
  private var keepsAwake: Bool {
    DictationAwake.keepsAwake(state: shown, onScreen: onScreen, sceneActive: scenePhase == .active)
  }

  /// What the button is, from FXDictate's state and whether it's installed.
  enum Availability: Equatable {
    /// Not drawn: the demo.
    case hidden
    /// Drawn greyed: a tap says FXDictate's shared folder can't be reached.
    case unreachable
    /// Drawn greyed: a tap says FXDictate isn't installed.
    case notInstalled
    /// Drawn as FXDictate's state says.
    case ready
  }

  static func availability(
    _ state: FXDictateClient.State, installed: Bool, isDemo: Bool
  ) -> Availability {
    guard isDrawn(isDemo: isDemo) else { return .hidden }
    guard installed else { return .notInstalled }
    return state == .unavailable ? .unreachable : .ready
  }

  /// The plain line a tap shows when FXDictate isn't installed.
  static let notInstalledLine = "FXDictate isn't installed on this iPhone."
  /// The plain line a tap shows when FXDictate's shared folder can't be reached.
  static let unreachableLine =
    "FXIsoscope can't reach FXDictate's shared folder (the app group). Open FXDictate once, then reinstall FXIsoscope if it's still greyed."

  private var availability: Availability {
    Self.availability(client.state, installed: installed, isDemo: state.isDemo)
  }

  var body: some View {
    if availability != .hidden {
      Button(action: tapped) {
        icon.frame(width: 30, height: 30)
      }
      .accessibilityLabel(
        availability == .notInstalled
          ? Self.notInstalledLabel
          : availability == .unreachable ? Self.unreachableLabel : Self.label(shown, canStart: client.canStart))
      .accessibilityIdentifier("dictate")
      .popover(isPresented: $showingHint) {
        Text("Start dictating with the Action Button, then tap here to stop and insert.")
          .font(.callout)
          .padding()
          .presentationCompactAdaptation(.popover)
      }
      .popover(isPresented: $showingMissing) {
        Text(availability == .unreachable ? Self.unreachableLine : Self.notInstalledLine)
          .font(.callout)
          .padding()
          .presentationCompactAdaptation(.popover)
      }
      .onChange(of: startNow.wrappedValue) { _, _ in startIfAsked() }
      .onChange(of: scenePhase) { _, phase in
        if phase != .active {
          // The bounce through FXDictate leaves the front by design; anything else ends
          // this recording's claim to have stayed in front.
          if starting { leftSinceStart = true } else { startedInFront = false }
          return
        }
        // Back in front: FXDictate's phase as it is now, in the same update that stops
        // drawing the start, so it goes straight from starting to recording.
        client.refresh()
        if starting { startedInFront = client.state == .recording }
        starting = false
        // A transcript waiting now was made while the app was away: it stays waiting.
        lastSeen = client.state
        // Opened from the Live Activity's mic before the app was in front: start now.
        startIfAsked()
      }
      .onAppear {
        if client.state == .unavailable { client.refresh() }
        onScreen = true
        lastSeen = client.state
        DictationAwake.shared.report(
          awakeID,
          awake: DictationAwake.keepsAwake(state: shown, onScreen: true, sceneActive: scenePhase == .active))
        startIfAsked()
      }
      .onDisappear {
        onScreen = false
        // Not left to `onChange`: a view that is gone sees no more changes.
        DictationAwake.shared.report(awakeID, awake: false)
      }
      .onChange(of: keepsAwake) { _, awake in
        DictationAwake.shared.report(awakeID, awake: awake)
      }
      .onChange(of: client.state) { _, new in
        let old = lastSeen
        lastSeen = new
        if Self.showsFXDictateRan(new) { installed = true }
        if new == .idle || new == .recording { stopTapped = false }
        if new == .recording && old != .recording {
          startedInFront = scenePhase == .active && onScreen
        }
        let takes = Self.takesAtOnce(
          from: old, to: new, active: scenePhase == .active, composerOnScreen: onScreen && isEnabled,
          stopTapped: stopTapped)
        // Checked again just before: another composer may have taken it already, and
        // `grab()` on idle would start a recording.
        if takes && client.state == .waiting {
          inFront = startedInFront
          client.grab()
        }
        if new == .idle { startedInFront = false }
      }
    }
  }

  /// The user stopped the recording with the app in front and a composer on screen: the
  /// transcript goes in at once, as a tap would (arch backlog
  /// `20261112102208-isos-dictate-auto-insert`). Not for one already waiting when the app came
  /// forward (`lastSeen` reset), nor with no composer on screen, nor while the app isn't
  /// active, nor after a stop tap, which the client finishes itself.
  static func takesAtOnce(
    from old: FXDictateClient.State, to new: FXDictateClient.State, active: Bool,
    composerOnScreen: Bool, stopTapped: Bool
  ) -> Bool {
    (old == .recording || old == .transcribing) && new == .waiting
      && active && composerOnScreen && !stopTapped
  }

  /// Whether a dictated transcript is sent as soon as it's in: one started and stopped with
  /// FXIsoscope in front, into an empty composer whose field isn't focused (arch backlog
  /// `20261112103955`, the user). Otherwise it's appended, unsent: a draft is being written, or
  /// it was carried in from elsewhere (the waiting button).
  static func sendsAtOnce(inFront: Bool, draftBlank: Bool, focused: Bool) -> Bool {
    inFront && draftBlank && !focused
  }

  /// The Live Activity's mic asked for a recording: one tap's worth, once the app is in
  /// front and this composer is on screen and enabled (opening FXDictate from an app not yet
  /// in front can fail).
  private func startIfAsked() {
    guard Self.startsNow(asked: startNow.wrappedValue, active: scenePhase == .active, onScreen: onScreen && isEnabled)
    else { return }
    startNow.wrappedValue = false
    tapped()
  }

  nonisolated static func startsNow(asked: Bool, active: Bool, onScreen: Bool) -> Bool {
    asked && active && onScreen
  }

  private func tapped() {
    client.refresh()
    guard client.state != .unavailable else {
      showingMissing = true
      return
    }
    let stopping = client.state == .recording || client.state == .transcribing
    if stopping { stopTapped = true }
    // A stop takes the recording's own transcript; a tap on a waiting one carries it in.
    inFront = stopping && startedInFront
    guard client.state == .idle else { return client.grab() }
    guard client.canStart else {
      if installed { showingHint = true } else { showingMissing = true }
      return
    }
    starting = true
    leftSinceStart = false
    client.grab()
    // FXDictate didn't come up: back to idle, and taken to be missing until a start opens it.
    Task {
      try? await Task.sleep(for: Self.startWait)
      guard starting else { return }
      installed = Self.installed(afterStartLeftFront: leftSinceStart)
      guard !leftSinceStart else { return }
      starting = false
      showingMissing = true
    }
  }

  /// How long a start waits for FXDictate to take the app out of the front.
  static let startWait = Duration.seconds(3)

  /// What a start says of FXDictate: there if opening it took the app out of the front within
  /// `startWait`. iOS 27 deprecates asking first (`canOpenURL`: "Prefer attempting to open URLs
  /// and handling any failures"), and FXDictate's client (a copy of fx-dictate's) opens it with
  /// no word back, so leaving the front is the answer.
  static func installed(afterStartLeftFront left: Bool) -> Bool { left }

  /// FXDictate's own state shows it is installed: only it records, transcribes or leaves a
  /// transcript waiting.
  static func showsFXDictateRan(_ state: FXDictateClient.State) -> Bool {
    state == .recording || state == .transcribing || state == .waiting
  }

  @ViewBuilder private var icon: some View {
    if availability == .notInstalled || availability == .unreachable {
      Image(systemName: "mic.slash")
        .font(.system(size: 22))
        .foregroundStyle(Color.secondary)
    } else {
      stateIcon
    }
  }

  @ViewBuilder private var stateIcon: some View {
    switch shown {
    case .recording:
      Image(systemName: "mic.fill")
        .font(.system(size: 22))
        .foregroundStyle(.red)
        .symbolEffect(.pulse)
    case .transcribing:
      ProgressView()
    case .waiting:
      Image(systemName: "mic.badge.plus")
        .font(.system(size: 22))
        .foregroundStyle(Color.accentColor)
    case .idle, .unavailable:
      Image(systemName: "mic")
        .font(.system(size: 22))
        .foregroundStyle(client.canStart ? Color.accentColor : Color.secondary)
    }
  }

  /// The state drawn: a start under way is drawn as recording.
  static func shown(_ state: FXDictateClient.State, starting: Bool) -> FXDictateClient.State {
    starting && state == .idle ? .recording : state
  }

  /// VoiceOver's name for the button in each state.
  static func label(_ state: FXDictateClient.State, canStart: Bool) -> String {
    switch state {
    case .recording: "Stop Dictation and Insert"
    case .transcribing: "Transcribing Dictation"
    case .waiting: "Insert Dictation"
    case .idle, .unavailable: canStart ? "Start Dictation" : "Dictation, Start With the Action Button"
    }
  }

  /// VoiceOver's name for the button when FXDictate isn't installed.
  static let notInstalledLabel = "Dictation, FXDictate Isn't Installed"

  /// VoiceOver's name for the button when FXDictate's shared folder can't be reached.
  static let unreachableLabel = "Dictation, FXDictate Can't Be Reached"
}

extension View {
  /// Puts `mic` inside the field's trailing end, its vertical centre on the field's, however
  /// many lines the field has (it was pinned to the bottom before).
  func trailingMic<Mic: View>(@ViewBuilder _ mic: () -> Mic) -> some View {
    overlay(alignment: .trailing) { mic().padding(.trailing, 6) }
  }
}
