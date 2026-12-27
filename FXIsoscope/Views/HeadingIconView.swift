import MacsShared
import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI
import UIKit

/// A heading's icon (chunkier icons design, 30 Nov 2026, 020944): an SF Symbol at the text
/// style and image scale, or the macrospace's outlined cubes (scki's `MacrospaceIconView`)
/// at the same text style, shrunk as the symbol's image scale would shrink a symbol. With a
/// `look` (a microspace's or the macrospace's roll-up, navigation states isos-3), it is
/// drawn in the look's tone, the filled form when on, and pulses when the look does: only
/// Starting, as a roll-up counts Waking and Winding down as Resting (scopekit's
/// `NavRollUp.highest`; roll-up looks isos-2, 074106). A symbol pulses with its own effect, the
/// macrospace's drawn cubes with scopekit's fade; both stay still under Reduce Motion and in
/// the UI tests. Without a look, the caller tints it.
struct HeadingIconView: View {
  let icon: HarnessLocation.Heading.Icon
  var textStyle: Font.TextStyle = .body
  var scale: Image.Scale = .medium
  var look: NavLook? = nil

  var body: some View {
    switch icon {
    case .symbol(let name):
      if let look {
        Image(systemName: NavIconView.symbolName(name, look: look))
          .font(.system(textStyle))
          .imageScale(scale)
          .foregroundStyle(look.tone.color)
          .symbolEffect(.pulse, options: .repeating, isActive: Self.pulses(look))
      } else {
        Image(systemName: name)
          .font(.system(textStyle))
          .imageScale(scale)
      }
    case .macrospace:
      let factor = Self.factor(scale)
      ShrunkLayout(factor: factor) {
        Group {
          if let look {
            MacrospaceIconView(look: look, textStyle: textStyle, animates: Self.animates)
          } else {
            MacrospaceIconView(style: .outline, textStyle: textStyle)
          }
        }
        .scaleEffect(factor)
      }
    }
  }

  /// False in the UI tests, which keep every icon still.
  static var animates: Bool { !DemoScenario.uiTesting }

  /// Whether a heading with this look pulses: a pulsing look (Starting), outside the UI tests.
  static func pulses(_ look: NavLook?) -> Bool { look?.pulses == true && animates }

  /// How much an image scale shrinks or grows a symbol, measured on the `cube` symbol (the
  /// one `MacrospaceIconView` matches): about 0.8 for `.small`; 1 for `.medium`. Measured at
  /// the body style alone: the ratio hardly changes with the text style.
  static func factor(_ scale: Image.Scale) -> CGFloat {
    let symbolScale: UIImage.SymbolScale
    switch scale {
    case .small: symbolScale = .small
    case .large: symbolScale = .large
    default: return 1
    }
    let font = UIFont.preferredFont(forTextStyle: .body)
    func height(_ scale: UIImage.SymbolScale) -> CGFloat? {
      let config = UIImage.SymbolConfiguration(font: font, scale: scale)
      return UIImage(systemName: "cube", withConfiguration: config)?.size.height
    }
    guard let scaled = height(symbolScale), let medium = height(.medium), medium > 0 else {
      return scale == .small ? 0.8 : 1.25
    }
    return scaled / medium
  }
}

/// Lays out its one subview at `factor` times its own size, centred; the subview scales its
/// drawing to match (`scaleEffect`), so the space taken and the drawing agree.
private struct ShrunkLayout: Layout {
  let factor: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
    return CGSize(width: size.width * factor, height: size.height * factor)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
  }
}
