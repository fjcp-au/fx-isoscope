import MacsSharedCore
import SwiftUI
import UIKit

/// An agent's own background colour on the phone (item 091521, the isos part of 073538): a
/// light tint behind its transcript and composer, and a round swatch on its rows, so the user
/// knows who he is writing to before he sends. The window colour (`WindowColorLook`) is
/// separate and untouched; the agent's name stays everywhere, the colour being a second cue.
///
/// Which name an agent gets is `AgentColors.name` (scopekit's `AgentColor`, the same function
/// the Mac uses); this file only draws it.
enum AgentColorLook {
  /// The plain pane background in a mode: the system's, which the tint is laid over.
  static func plain(dark: Bool) -> RGBA {
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard
      UIColor.systemBackground.resolvedColor(with: traits)
        .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    else { return dark ? AgentColor.plainDark : AgentColor.plainLight }
    return RGBA(red: red, green: green, blue: blue)
  }

  /// The pane's tinted background for `name`; the plain one when the phone asks for less
  /// transparency or more contrast (`reduced`).
  static func tint(_ name: WindowColor.Name, dark: Bool, reduced: Bool = false) -> RGBA {
    let base = plain(dark: dark)
    if reduced { return base }
    return AgentColor.tint(name, over: base, dark: dark) ?? base
  }

  /// Reduce Transparency or Increase Contrast: the pane keeps its plain background.
  static func isReduced(reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Bool {
    reduceTransparency || contrast == .increased
  }

  /// A colour of the tint's components.
  static func color(_ rgba: RGBA) -> Color {
    Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: 1)
  }

  /// The swatch's size beside a name, as the window colour's.
  static let swatchSize: CGFloat = 10
}

/// The agent's tint behind a pane (the transcript, or the composer's strip): a fill that
/// follows light and dark mode and the accessibility settings. It also says its colour's name
/// as an element of its own (`agent-colour`), for VoiceOver's second cue and the UI tests.
struct AgentTintFill: View {
  let name: WindowColor.Name
  /// The element's identifier: the transcript's, or the composer's.
  var identifier = "agent-colour"
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  /// The fill's colour now.
  var rgba: RGBA {
    AgentColorLook.tint(
      name, dark: scheme == .dark,
      reduced: AgentColorLook.isReduced(reduceTransparency: reduceTransparency, contrast: contrast))
  }

  var body: some View {
    AgentColorLook.color(rgba)
      .ignoresSafeArea()
      .accessibilityElement()
      .accessibilityLabel("Agent colour")
      .accessibilityValue(name.rawValue)
      .accessibilityIdentifier(identifier)
  }
}

/// The small round swatch on an agent's row: its palette colour at full strength.
struct AgentSwatch: View {
  let name: WindowColor.Name
  @ScaledMetric(relativeTo: .caption) private var side = AgentColorLook.swatchSize

  var body: some View {
    Circle()
      .fill(Color(uiColor: name.uiColor))
      .frame(width: side, height: side)
      .overlay(Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5))
      .accessibilityHidden(true)
  }
}
