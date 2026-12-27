import MacsSharedCore
import SwiftUI
import UIKit

/// How a macrospace's window colour (`[macroscope] color`, which the harness's `hello`
/// carries as `color`) is drawn on the phone, as the Mac draws it (backlog item
/// 20261124013616): a swatch beside the window's name in the switcher's card and in the
/// macrospace screen's title, and the band across that screen's top (the navigation bar
/// and the view picker under it). Every screen below it (an agent's, a file's, Macromail,
/// the Audit trail and its entries, Resuming) has the band as its navigation bar, and each
/// switcher card a strip of it across its miniature's top, on the iPhone and the iPad
/// (arch backlog 20261127085620). Nowhere else: the rows, transcripts and composer keep
/// their own colours. No colour draws none of it, and the screen looks as it always has.
@MainActor
enum WindowColorLook {
  /// The swatch's diameter beside a title.
  static let swatchSize: CGFloat = 10

  /// The colour itself (the swatch): a palette name is its own swatch colour, a system
  /// name UIKit's system colour, which follows light and dark mode; an RGB one is used as
  /// given, alpha and all.
  static func uiColor(_ color: WindowColor) -> UIColor {
    switch color {
    case .named(let name): name.uiColor
    case .rgb(let c): UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
  }

  /// The band's colour in light or dark mode: a palette name's own band
  /// (`WindowColor.paletteBand`); otherwise the colour over the screen's background at
  /// `WindowColor.bandStrength`. Always the active strength: the phone shows one window
  /// at a time, the one in use.
  static func band(_ color: WindowColor, dark: Bool) -> RGBA {
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
    let base =
      rgba(UIColor.systemBackground.resolvedColor(with: traits))
      ?? (dark ? RGBA(red: 0, green: 0, blue: 0) : RGBA(red: 1, green: 1, blue: 1))
    if case .named(let name) = color,
      let palette = WindowColor.paletteBand(name, over: base, dark: dark, active: true)
    {
      return palette
    }
    let top = rgba(uiColor(color).resolvedColor(with: traits)) ?? base
    return WindowColor.mix(top, over: base, strength: WindowColor.bandStrength(dark: dark, active: true))
  }

  /// A colour's components, as resolved for a mode.
  private static func rgba(_ color: UIColor) -> RGBA? {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
    return RGBA(red: red, green: green, blue: blue, alpha: alpha)
  }

  /// What VoiceOver says for a swatch.
  nonisolated static func accessibilityName(_ color: WindowColor) -> String {
    switch color {
    case .named(let name): "\(name.rawValue) window colour"
    case .rgb: "window colour"
    }
  }
}

extension WindowColor.Name {
  /// The name's colour: a palette name's own swatch, a system name's system colour.
  var uiColor: UIColor {
    if let c = swatch {
      return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
    return systemColor
  }

  /// A system name's system colour (a palette name, never asked, gets grey).
  private var systemColor: UIColor {
    switch self {
    case .navy, .steel, .violet, .vermilion, .yellow, .stone, .ink, .magenta, .cream: .systemGray
    case .red: .systemRed
    case .orange: .systemOrange
    case .green: .systemGreen
    case .mint: .systemMint
    case .teal: .systemTeal
    case .cyan: .systemCyan
    case .blue: .systemBlue
    case .indigo: .systemIndigo
    case .purple: .systemPurple
    case .pink: .systemPink
    case .brown: .systemBrown
    }
  }
}

extension Color {
  /// An sRGB colour from its components.
  init(_ rgba: RGBA) {
    self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
  }
}

/// The swatch before a macrospace's name; nothing when it has no colour.
struct WindowColorSwatch: View {
  let color: WindowColor?
  var size = WindowColorLook.swatchSize

  var body: some View {
    if let color {
      Circle()
        .fill(Color(uiColor: WindowColorLook.uiColor(color)))
        // A hairline edge, so a dark swatch (ink, navy) still shows on a dark screen.
        .overlay(Circle().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5))
        .frame(width: size, height: size)
        .accessibilityLabel(WindowColorLook.accessibilityName(color))
        .accessibilityIdentifier("window-color-swatch")
    }
  }
}

/// The strip at the top of a macrospace's screen, behind the filter bar: the band in the
/// window's colour, or the system's bar material with none. One modifier either way, so the
/// bar keeps its identity when a colour arrives. Not up under the navigation bar (091655):
/// drawn there, it covered the large title, an empty row over the filter bar.
///
/// The row is a `safeAreaBar` (034711): the system gives it the toolbar's own look and scroll
/// edge, so toolbar and row read as one bar. The colour fills the row only once the large
/// title has collapsed into the toolbar (`titleCollapsed`), when the toolbar is coloured too
/// (`WindowColorBar`); at rest, and with no colour, the row has no fill of its own.
struct WindowColorBand: ViewModifier {
  let color: WindowColor?
  /// The large title has collapsed into the toolbar: the colour shows on the row.
  var titleCollapsed = true
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content.background(fill, ignoresSafeAreaEdges: .horizontal)
      // The colour's name for VoiceOver, now the title has no swatch (091655); empty with none.
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("window-color-band")
      .accessibilityValue(color.map(WindowColorLook.accessibilityName) ?? "")
  }

  /// Whether the row has the colour: only with one, and once the title has collapsed.
  nonisolated static func fills(color: WindowColor?, titleCollapsed: Bool) -> Bool {
    color != nil && titleCollapsed
  }

  /// The colour the row is filled with: the colour, once the title has collapsed; else none.
  var fill: AnyShapeStyle {
    guard let color, Self.fills(color: color, titleCollapsed: titleCollapsed) else {
      return AnyShapeStyle(.clear)
    }
    return AnyShapeStyle(Color(WindowColorLook.band(color, dark: colorScheme == .dark)))
  }
}

/// A screen below a macrospace's: its navigation bar in the window's band, always shown
/// (not only once the content scrolls under it); the system's bar with no colour. A
/// window that isn't connected, or a screen of no window (a nano conversation), has none.
/// A screen with a large title shows it only once the title has shrunk into the bar
/// (091655): an opaque bar at rest covers the large title, which iOS 26 draws beneath it.
struct WindowColorBar: ViewModifier {
  let window: UUID?
  var largeTitle = false
  @Environment(AppState.self) private var state
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    if let window, let color = state.harness(window)?.windowColor {
      content
        .toolbarBackground(
          Color(WindowColorLook.band(color, dark: colorScheme == .dark)), for: .navigationBar
        )
        .toolbarBackgroundVisibility(largeTitle ? .automatic : .visible, for: .navigationBar)
    } else {
      content
    }
  }
}

extension View {
  /// The window's colour as this screen's navigation bar (`WindowColorBar`); `largeTitle`
  /// for a screen whose title is large, so the bar doesn't cover it.
  func windowColorBar(window: UUID?, largeTitle: Bool = false) -> some View {
    modifier(WindowColorBar(window: window, largeTitle: largeTitle))
  }
}

/// The band's strip across the top of a switcher card's miniature, as the macrospace
/// screen's band heads it; nothing with no colour.
struct WindowColorStrip: View {
  let color: WindowColor?
  static let height: CGFloat = 12
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if let color {
      Color(WindowColorLook.band(color, dark: colorScheme == .dark))
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
  }
}
