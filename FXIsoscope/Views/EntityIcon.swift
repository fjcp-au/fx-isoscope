import MacsShared
import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI

/// A navigation row's icon (fx-agents-arch `docs/2026-12-01-navigation-states-design.md`):
/// the row's symbol in its state's tone (scopekit's `NavLook`), the outline when off and the
/// `.fill` form when on. No badge, and no fade: off is the blue outline. A Starting or
/// Winding down row pulses (`NavLook.pulses`, the rule for the looks, items 112312 and 112313).
struct NavIconView: View {
  let symbol: String
  let look: NavLook

  var body: some View {
    Image(systemName: Self.symbolName(symbol, look: look)).foregroundStyle(look.tone.color)
      .symbolEffect(.pulse, options: .repeating, isActive: Self.pulses(look))
  }

  /// The symbol's filled form when the look is filled (`lock.shield.fill`), else the outline.
  static func symbolName(_ symbol: String, look: NavLook) -> String {
    look.filled ? symbol + ".fill" : symbol
  }

  /// Whether the icon fades in and out: a pulsing look, unless `still` (the UI tests, so a
  /// pulse never keeps the app from idling, as the row icons are still there too).
  static func pulses(_ look: NavLook, still: Bool = DemoScenario.uiTesting) -> Bool {
    look.pulses && !still
  }
}
