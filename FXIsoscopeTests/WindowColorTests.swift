import Foundation
import MacroHarness
import MacsSharedCore
import Testing
import UIKit

@testable import FXIsoscope

/// The window colour (backlog item 20261124013616): the harness's `hello` carries the
/// macrospace's `[macroscope] color` (fx-scopekit 7.6.0's `HarnessHelloInfo.color`), the
/// phone keeps it with the pairing, and draws it as the Mac does: the swatch, and the band
/// (a palette name's own, or the colour over the background at the band's strength).
@MainActor
struct WindowColorTests {
  private static func hello(color: String?) -> String {
    let field = color.map { #","color":"\#($0)""# } ?? ""
    return #"{"type":"hello","protocol":1,"version":"1.142.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1\#(field)}"#
  }

  /// A harness online, its hello giving `color` (none when nil), its pairing starting with
  /// `kept` as the colour an earlier hello left.
  private func online(_ fake: FakeHarness, color: String?, kept: String? = nil) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), Self.hello(color: color)],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
    }
    var pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    pairing.color = kept
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  // MARK: Kept from the hello

  @Test func theHellosColorIsKeptWithThePairing() async {
    let fake = FakeHarness()
    let harness = await online(fake, color: "navy")
    #expect(await eventually { harness.pairing.color == "navy" })
    #expect(harness.windowColor == .named(.navy))
    harness.suspend()
  }

  @Test func aHelloWithoutAColorClearsTheOneKept() async {
    let fake = FakeHarness()
    let harness = await online(fake, color: nil, kept: "navy")
    #expect(await eventually { harness.pairing.color == nil })
    #expect(harness.windowColor == nil, "absent means no colour")
    harness.suspend()
  }

  @Test func noneAndABadValueShowNoColor() {
    var pairing = Pairing(id: UUID(), baseURL: URL(string: "https://mac.example")!, addedAt: .now)
    pairing.color = "none"
    #expect(pairing.windowColor == nil)
    pairing.color = "chartreuse"
    #expect(pairing.windowColor == nil)
    pairing.color = "#336699"
    #expect(pairing.windowColor == .rgb(RGBA(hex: 0x336699)))
  }

  @Test func theColorIsSavedAndAnOlderSaveHasNone() throws {
    var pairing = Pairing(id: UUID(), baseURL: URL(string: "https://mac.example")!, addedAt: .now)
    pairing.color = "steel"
    let decoded = try JSONDecoder().decode(Pairing.self, from: JSONEncoder().encode(pairing))
    #expect(decoded.color == "steel")
    let older = #"{"id":"\#(UUID().uuidString)","baseURL":"https://mac.example","addedAt":0,"kind":"harness"}"#
    #expect(try JSONDecoder().decode(Pairing.self, from: Data(older.utf8)).color == nil)
  }

  // MARK: Drawn as the Mac draws it

  @Test func aPaletteNamesBandIsItsOwn() {
    for name in WindowColor.Name.core + WindowColor.Name.extras {
      #expect(WindowColorLook.band(.named(name), dark: false) == name.band(dark: false))
      #expect(WindowColorLook.band(.named(name), dark: true) == name.band(dark: true))
    }
  }

  @Test func aHexColorsBandIsItOverTheBackground() {
    // Red over the light background (white) at the light band's 55%.
    let band = WindowColorLook.band(.rgb(RGBA(hex: 0xFF0000)), dark: false)
    #expect(abs(band.red - 1) < 0.01)
    #expect(abs(band.green - 0.45) < 0.01)
    #expect(abs(band.blue - 0.45) < 0.01)
    #expect(band.alpha == 1)
  }

  @Test func aSystemNameIsUIKitsSystemColor() {
    let dark = UITraitCollection(userInterfaceStyle: .dark)
    #expect(
      components(WindowColor.Name.red.uiColor.resolvedColor(with: dark))
        == components(UIColor.systemRed.resolvedColor(with: dark)))
    let navy = components(WindowColor.Name.navy.uiColor)
    let swatch = WindowColor.Name.navy.swatch!
    #expect(abs(navy[0] - swatch.red) < 0.001 && abs(navy[2] - swatch.blue) < 0.001, "a palette name is its own swatch")
  }

  private func components(_ color: UIColor) -> [Double] {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    color.getRed(&r, green: &g, blue: &b, alpha: &a)
    return [r, g, b, a]
  }

  @Test func voiceOverNamesTheSwatch() {
    #expect(WindowColorLook.accessibilityName(.named(.vermilion)) == "vermilion window colour")
    #expect(WindowColorLook.accessibilityName(.rgb(RGBA(hex: 0x123456))) == "window colour")
  }

  /// 034711: the filter row is the toolbar's own bar, and takes the window colour only once the
  /// large title has collapsed into the toolbar, as the toolbar does; never without a colour.
  @Test func theFilterRowIsColouredOnlyOnceTheTitleHasCollapsed() {
    #expect(WindowColorBand.fills(color: .named(.navy), titleCollapsed: true))
    #expect(!WindowColorBand.fills(color: .named(.navy), titleCollapsed: false), "plain at rest")
    #expect(!WindowColorBand.fills(color: nil, titleCollapsed: true), "no colour, no fill")
    #expect(HarnessScreen.titleCollapseOffset > 0)
  }

  /// 145432: the title collapses past one offset and expands below a lower one, so a nudge
  /// across the collapse point doesn't flip it back and forth.
  @Test func theTitleCollapseHasAGapBeforeItExpandsAgain() {
    let up = HarnessScreen.titleCollapseOffset
    let down = HarnessScreen.titleExpandOffset
    #expect(down < up)
    let mid = (up + down) / 2
    let inset: CGFloat = 100
    func flag(_ y: CGFloat, _ was: Bool, _ rest: CGFloat? = inset) -> Bool {
      HarnessScreen.titleCollapsed(offset: y - inset, restInset: rest, previous: was)
    }
    #expect(flag(up + 1, false))
    #expect(!flag(mid, false))
    #expect(flag(mid, true))
    #expect(!flag(down - 1, true))
    #expect(!flag(up + 20, true, nil), "no rest inset yet, not collapsed")
  }
}
