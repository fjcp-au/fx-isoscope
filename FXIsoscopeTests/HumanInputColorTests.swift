import MacsSharedSwiftUI
import SwiftTerm
import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

@MainActor
struct HumanInputColorTests {
  @Test(arguments: [UIUserInterfaceStyle.light, .dark])
  func theTerminalCursorIsTheComposersBlue(style: UIUserInterfaceStyle) {
    let traits = UITraitCollection(userInterfaceStyle: style)
    let terminal = TerminalView(frame: .zero)
    terminal.applyCursorColor(for: traits)
    let expected = HumanInputColor.platform.resolvedColor(with: traits)
    #expect(components(terminal.caretColor) == components(expected))
  }

  @Test func theInputBlueIsOpaqueAndDiffersBetweenAppearances() {
    let light = HumanInputColor.platform.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    let dark = HumanInputColor.platform.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
    #expect(components(light).last == 1)
    #expect(components(light) != components(dark))
  }

  private func components(_ color: UIColor) -> [CGFloat] {
    var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    color.getRed(&r, green: &g, blue: &b, alpha: &a)
    return [r, g, b, a].map { (($0 * 1000).rounded()) / 1000 }
  }
}
