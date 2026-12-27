import Foundation
import SwiftUI
import Testing

@testable import FXIsoscope

/// The iPad's layout (arch backlog 20261108233411): chosen by size class, never on a
/// phone; each window keeps the session beside its sidebar.
struct SplitLayoutTests {
  @Test func onlyAnIPadAtRegularWidthSplits() {
    #expect(SplitLayout.applies(idiom: .pad, sizeClass: .regular))
    #expect(!SplitLayout.applies(idiom: .pad, sizeClass: .compact), "Split View, Slide Over")
    #expect(!SplitLayout.applies(idiom: .pad, sizeClass: nil))
    #expect(!SplitLayout.applies(idiom: .phone, sizeClass: .regular), "a Max in landscape")
    #expect(!SplitLayout.applies(idiom: .phone, sizeClass: .compact))
  }

  @Test func aDetailRouteGoesOnThePhonesStackAsOneScreen() {
    let pairing = UUID()
    var path = NavigationPath()
    DetailRoute.agent(HarnessSessionRef(pairingID: pairing, session: "s3")).append(to: &path)
    DetailRoute.viewer(HarnessViewerRef(pairingID: pairing, session: "s5")).append(to: &path)
    #expect(path.count == 2)
  }

  @Test func theNanoWindowKeepsItsConversationBesideItsSidebar() {
    let mac = UUID()
    let nano = DetailRoute.nano(NanoRef(id: "conversation-1"))
    var stacks = WindowStacks<WindowPlace>()
    var place = stacks.switching(
      from: NanoAgents.windowID, leaving: WindowPlace(detail: nano), to: mac, empty: WindowPlace())
    #expect(place.detail == nil)
    place = stacks.switching(
      from: mac, leaving: place, to: NanoAgents.windowID, empty: WindowPlace())
    #expect(place.detail == nano)
    #expect(DetailRoute.nano(NanoRef(id: "a")) != DetailRoute.nano(NanoRef(id: "b")))
  }

  @Test func eachWindowKeepsTheSessionBesideItsSidebar() {
    let one = UUID()
    let two = UUID()
    let a = DetailRoute.agent(HarnessSessionRef(pairingID: one, session: "s1"))
    let b = DetailRoute.viewer(HarnessViewerRef(pairingID: two, session: "s2"))
    var stacks = WindowStacks<WindowPlace>()
    var place = stacks.switching(
      from: one, leaving: WindowPlace(detail: a), to: two, empty: WindowPlace())
    #expect(place.detail == nil, "a window not seen yet: nothing beside it")
    place = stacks.switching(
      from: two, leaving: WindowPlace(detail: b), to: one, empty: WindowPlace())
    #expect(place.detail == a)
    place = stacks.switching(from: one, leaving: place, to: two, empty: WindowPlace())
    #expect(place.detail == b)
  }

  /// An agent's one row is lit while its agent is beside the sidebar (no ghost row since
  /// arch item 105446, so no unlit twin).
  @Test func anAgentsRowIsLitWhileItsAgentIsBesideTheSidebar() {
    let agent = DetailRoute.agent(HarnessSessionRef(pairingID: UUID(), session: "s1"))
    let other = DetailRoute.agent(HarnessSessionRef(pairingID: UUID(), session: "s2"))
    typealias Link = DetailLink<EmptyView>
    #expect(Link.isLit(agent, selected: agent))
    #expect(!Link.isLit(agent, selected: other))
    #expect(!Link.isLit(agent, selected: nil))
  }
}
