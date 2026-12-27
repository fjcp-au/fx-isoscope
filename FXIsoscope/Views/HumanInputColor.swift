import MacsSharedSwiftUI
import SwiftTerm
import SwiftUI
import UIKit

// The human's input blue is scopekit's (MacsShared 6.5.0, MacsSharedSwiftUI since 9.0.0): `Color.humanInput` and
// `HumanInputColor.platform`, the accent at 30% over `systemBackground`, opaque, one colour per
// appearance. The focused composer field, the human's bubble in the transcript and every
// terminal's cursor use it, so they stay the same blue.

extension SwiftUI.Color {
  /// The unfocused composer field's fill, and the queued lines'. It sits on the `.bar` material,
  /// which is near `systemBackground`, so `secondarySystemBackground` (the old fill) was almost
  /// the same colour and the field looked unfilled (19 Nov). `systemGray5` is a step
  /// darker in both appearances, opaque, so it shows against the bar.
  static let composerFill = SwiftUI.Color(uiColor: .systemGray5)
}

extension TerminalView {
  /// The cursor is the input blue, as the focused composer field: blue means "active"
  /// throughout the app. Resolved for the view's appearance, since the caret takes one fixed
  /// colour.
  func applyCursorColor(for traits: UITraitCollection? = nil) {
    caretColor = HumanInputColor.platform.resolvedColor(with: traits ?? traitCollection)
  }
}
