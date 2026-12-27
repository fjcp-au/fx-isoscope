import Foundation
import MacroHarness
import MacsSharedCore
import SwiftUI
import Testing

@testable import FXIsoscope

/// Item 091521 (the isos part of 073538): which colour an agent gets, that the phone and the Mac
/// agree on it, how the pins of the `hello` are kept and cleared, and the tint and swatch drawn.
@MainActor
struct AgentColorLookTests {
  /// An agent's start stamp, and the name scopekit's `AgentColor` gives it (checked here by an
  /// independent FNV-1a over the seven core names, as the Mac's test does for its own).
  private static let stamp = "2026-12-11-133719+0800"
  private static let stampName = WindowColor.Name.ink
  private static let other = "2026-11-21-112916+1100"
  private static let otherName = WindowColor.Name.violet

  // MARK: One id, one name, on the Mac and the phone

  @Test func theMacsAndThePhonesNamesAgreeForOneID() {
    // The Mac asks `AgentColor.name(forID: stamp)`; the phone asks with the summary's conversation.
    #expect(AgentColor.name(forID: Self.stamp) == Self.stampName)
    #expect(AgentColors.name(conversation: Self.stamp, table: .init()) == Self.stampName)
    #expect(AgentColor.name(forID: Self.other) == Self.otherName)
    #expect(AgentColors.name(conversation: Self.other, table: .init()) == Self.otherName)
  }

  @Test func aRenameKeepsTheColour() {
    #expect(
      AgentColors.name(conversation: Self.stamp + "-engineer", table: .init()) == Self.stampName)
    #expect(
      AgentColors.name(conversation: Self.stamp + "-renamed-agent", table: .init())
        == Self.stampName)
  }

  @Test func aPinWinsOverTheHashAndSurvivesARename() {
    let table = AgentColors.Table(pins: [Self.stamp: "magenta"])
    #expect(AgentColors.name(conversation: Self.stamp, table: table) == .magenta)
    #expect(AgentColors.name(conversation: Self.stamp + "-renamed", table: table) == .magenta)
    #expect(AgentColors.name(conversation: Self.other, table: table) == Self.otherName)
  }

  @Test func aPinThatIsNotAPaletteNameIsIgnored() {
    let table = AgentColors.Table(pins: [Self.stamp: "#336699", Self.other: "red"])
    #expect(AgentColors.name(conversation: Self.stamp, table: table) == Self.stampName)
    #expect(AgentColors.name(conversation: Self.other, table: table) == Self.otherName)
  }

  @Test func noConversationHasNoColour() {
    #expect(AgentColors.name(conversation: nil, table: .init()) == nil)
    #expect(AgentColors.name(conversation: "", table: .init()) == nil)
  }

  // MARK: None (160948 of 144913)

  @Test func aNonePinGivesNoColourEvenWithTheHashAround() {
    let table = AgentColors.Table(pins: [Self.stamp: " None "])
    #expect(AgentColors.name(conversation: Self.stamp, table: table) == nil)
    #expect(AgentColors.name(conversation: Self.stamp + "-renamed", table: table) == nil)
    #expect(AgentColors.name(conversation: Self.other, table: table) == Self.otherName)
  }

  @Test func theDefaultNoneGivesNoColourUnlessPinned() {
    let table = AgentColors.Table(pins: [Self.other: "magenta"], fallback: .none)
    #expect(AgentColors.name(conversation: Self.stamp, table: table) == nil)
    #expect(AgentColors.name(conversation: Self.other, table: table) == .magenta)
  }

  @Test func aBadPinUnderTheDefaultNoneIsNoColourNotTheHash() {
    let table = AgentColors.Table(pins: [Self.stamp: "nonsense"], fallback: .none)
    #expect(AgentColors.name(conversation: Self.stamp, table: table) == nil)
  }

  @Test func aNoneHelloGivesNoColour() async {
    let fake = FakeHarness()
    let harness = await connect(
      fake,
      hello: Self.hello(##"{"\##(Self.stamp)":"none"}"##, default: "none"))
    #expect(
      await eventually {
        harness.agentColors == .init(pins: [Self.stamp: "none"], fallback: .none)
      })
    #expect(harness.agentColor(conversation: Self.stamp + "-engineer") == nil)
    #expect(harness.agentColor(conversation: Self.other) == nil)
    harness.suspend()
  }

  // MARK: Kept from the hello, cleared by the next

  private static func hello(_ pins: String?, default fallback: String? = nil) -> String {
    let field =
      (pins.map { #","agent_colors":\#($0)"# } ?? "")
      + (fallback.map { #","agent_color_default":"\#($0)""# } ?? "")
    return #"{"type":"hello","protocol":1,"version":"1.142.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1\#(field)}"#
  }

  private func connect(_ fake: FakeHarness, hello: String) async -> HarnessConnection {
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(3, resumed: false), hello], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  @Test func theHellosPinsAreKeptAndTheNextHelloClearsThem() async {
    let fake = FakeHarness()
    let harness = await connect(fake, hello: Self.hello(##"{"\##(Self.stamp)":"magenta"}"##))
    #expect(await eventually { harness.agentColors == .init(pins: [Self.stamp: "magenta"]) })
    #expect(harness.agentColor(conversation: Self.stamp + "-engineer") == .magenta)
    harness.suspend()

    // The harness comes back with no pin: the table is the new hello's alone.
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(4, resumed: false), Self.hello(nil)],
        stayOpen: true)
    ]
    harness.connect()
    #expect(await eventually { harness.agentColors == .init() })
    #expect(harness.agentColor(conversation: Self.stamp) == Self.stampName)
    harness.suspend()
  }

  // MARK: What is drawn

  @Test func theRowShowsItsAgentsColourAsASwatch() {
    let row = HarnessAgentRow(
      info: HarnessSessionInfo(session: "s1", kind: "agent", location: "/a", watchers: 1),
      summary: nil, colour: .vermilion)
    #expect(row.sidebarRow.colour == .vermilion)
    #expect(HarnessAgentRow(info: row.info, summary: nil).sidebarRow.colour == nil)
  }

  @Test func theTintIsLightButNotThePlainBackground() {
    for name in WindowColor.Name.core {
      for dark in [false, true] {
        #expect(
          AgentColorLook.tint(name, dark: dark) != AgentColorLook.plain(dark: dark),
          "\(name) \(dark ? "dark" : "light") differs from plain")
      }
    }
  }

  @Test func textKeepsItsContrastOnEveryTint() {
    for name in WindowColor.Name.core {
      let light = AgentColorLook.tint(name, dark: false)
      let dark = AgentColorLook.tint(name, dark: true)
      #expect(AgentColor.contrast(light, RGBA(red: 0, green: 0, blue: 0)) >= 4.5, "\(name) light")
      #expect(AgentColor.contrast(dark, RGBA(red: 1, green: 1, blue: 1)) >= 4.5, "\(name) dark")
    }
  }

  @Test func lessTransparencyOrMoreContrastKeepsThePlainBackground() {
    for dark in [false, true] {
      let plain = AgentColorLook.plain(dark: dark)
      #expect(AgentColorLook.tint(.vermilion, dark: dark, reduced: true) == plain)
    }
    #expect(AgentColorLook.isReduced(reduceTransparency: true, contrast: .standard))
    #expect(AgentColorLook.isReduced(reduceTransparency: false, contrast: .increased))
    #expect(!AgentColorLook.isReduced(reduceTransparency: false, contrast: .standard))
  }
}
