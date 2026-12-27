import ActivityKit
import SwiftUI
import WidgetKit

/// FXIsoscope's widget extension: only the "Speak to …" Live Activity (no Home Screen widget).
@main
struct FXIsoscopeWidgets: WidgetBundle {
  var body: some Widget {
    SpeakActivityWidget()
  }
}

/// The Lock Screen banner and the Dynamic Island of `SpeakActivityAttributes`. A tap opens
/// `fxisoscope://live?key=K`: the app opens the conversation spoken to last. A tap on the mic
/// (on the Lock Screen and in the expanded island) opens `…&dictate=1`: the same, dictating
/// through FXDictate (arch backlog 20261127100936). In the car there is no mic.
struct SpeakActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SpeakActivityAttributes.self) { context in
      SpeakLockScreenView(state: context.state, key: context.attributes.key)
        .widgetURL(SpeakLink.url(key: context.attributes.key))
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          SpeakGlyph()
        }
        DynamicIslandExpandedRegion(.trailing) {
          SpeakMicLink(inCar: context.state.inCar, key: context.attributes.key)
        }
        DynamicIslandExpandedRegion(.center) {
          SpeakName(state: context.state)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(spacing: 2) {
            SpeakDetail(state: context.state)
            Text(SpeakWords.tapHint(inCar: context.state.inCar))
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tint)
          }
        }
      } compactLeading: {
        SpeakGlyph()
      } compactTrailing: {
        SpeakMic(inCar: context.state.inCar)
      } minimal: {
        SpeakMic(inCar: context.state.inCar)
      }
      .widgetURL(SpeakLink.url(key: context.attributes.key))
    }
  }
}

/// The words the activity says, in one place.
enum SpeakWords {
  static func tapHint(inCar: Bool) -> String {
    inCar ? "In the car · tap to open" : "Tap to open · mic to dictate"
  }
}

/// The Lock Screen's banner: glyph, "Speak to **name**", "window · N min ago", mic.
struct SpeakLockScreenView: View {
  let state: SpeakActivityAttributes.ContentState
  let key: String

  var body: some View {
    HStack(spacing: 12) {
      SpeakGlyph()
        .font(.title2)
      VStack(alignment: .leading, spacing: 2) {
        SpeakName(state: state)
        SpeakDetail(state: state)
      }
      Spacer(minLength: 8)
      SpeakMicLink(inCar: state.inCar, key: key)
        .font(.title)
    }
    .padding(16)
  }
}

struct SpeakGlyph: View {
  var body: some View {
    Image(systemName: "bubble.left.and.text.bubble.right.fill")
      .foregroundStyle(.tint)
      .accessibilityHidden(true)
  }
}

struct SpeakMic: View {
  let inCar: Bool

  var body: some View {
    Image(systemName: inCar ? "car.fill" : "mic.fill")
      .foregroundStyle(inCar ? Color.secondary : Color.accentColor)
      .accessibilityLabel(inCar ? "In the car" : "Dictate")
  }
}

/// The mic as its own link, to dictate through FXDictate; in the car, only the car glyph.
struct SpeakMicLink: View {
  let inCar: Bool
  let key: String

  var body: some View {
    if inCar {
      SpeakMic(inCar: true)
    } else {
      Link(destination: SpeakLink.url(key: key, dictate: true)) {
        SpeakMic(inCar: false)
      }
    }
  }
}

/// "Speak to **name**"; the name marked private when "Show the name when locked" is off.
struct SpeakName: View {
  let state: SpeakActivityAttributes.ContentState

  var body: some View {
    HStack(spacing: 4) {
      Text("Speak to")
      Text(state.title)
        .fontWeight(.semibold)
        .privacySensitive(!state.showName)
    }
    .font(.headline)
    .lineLimit(1)
  }
}

/// "window · N min ago", either part left out when unknown.
struct SpeakDetail: View {
  let state: SpeakActivityAttributes.ContentState

  var body: some View {
    Group {
      switch (state.window, state.lastSpoken) {
      case (let window?, let date?):
        Text("\(window) · \(Text(date, style: .relative)) ago")
      case (let window?, nil):
        Text(window)
      case (nil, let date?):
        Text("\(Text(date, style: .relative)) ago")
      case (nil, nil):
        Text(SpeakWords.tapHint(inCar: state.inCar))
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .lineLimit(1)
  }
}
