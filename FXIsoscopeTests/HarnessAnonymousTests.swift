import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The "(no macrospace)" window (fx-macroharness 0.14.0, "Anonymous: no macrospace"): its
/// `hello` says `anonymous` and has no root; its folders are listed by absolute location,
/// a plain one (no `.microspace/`) marked, and `microspaces-changed` carries the whole new
/// list. A macrospace's harness is listed the same way (fx-macroharness 0.16.0), by
/// location relative to its root.
@MainActor
struct HarnessAnonymousTests {
  static let anonymousHello =
    #"{"type":"hello","protocol":1,"version":"0.14.0","kinds":["agent","terminal"],"client":1,"anonymous":true,"host":{"id":"0f0b15e1328d58df","name":"home-mac"}}"#

  static let notes = HarnessMicrospace(location: "/Users/me/notes", name: "notes", plain: true)
  static let agents = HarnessMicrospace(location: "/Users/me/fx-agents", name: "fx-agents")

  private func connection(
    _ fake: FakeHarness, reply: @escaping @Sendable (String, String) -> String
  ) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [reply(type, req)])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  private func stream(hello: String, _ lines: [String] = []) -> [FakeHarness.Response] {
    [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), hello] + lines,
        stayOpen: true)
    ]
  }

  nonisolated private static func reply(_ type: String, _ req: String) -> String {
    switch type {
    case "microspaces":
      #"{"type":"microspaces","req":"\#(req)","items":[{"location":"/Users/me/notes","name":"notes","plain":true}]}"#
    case "conversations": #"{"type":"conversations","req":"\#(req)","items":[]}"#
    default: #"{"type":"sessions","req":"\#(req)","sessions":[]}"#
    }
  }

  // MARK: Decoding

  @Test func aHelloSaysWhetherItsAnonymous() throws {
    #expect(HarnessHelloInfo(line: Self.anonymousHello)?.anonymous == true)
    #expect(HarnessHelloInfo(line: FakeHarness.hello)?.anonymous == false, "a macrospace's has a root")
    // MacroHarness still reads the anonymous hello: no root, no mover.
    let message = try #require(HarnessMessage(line: Self.anonymousHello))
    guard case .hello(_, _, let kinds, let root, _) = message else {
      Issue.record("not a hello: \(message)")
      return
    }
    #expect(root == "")
    #expect(!kinds.contains(HarnessKinds.mover))
  }

  @Test func theBroadcastCarriesTheWholeList() throws {
    let line =
      #"{"type":"microspaces-changed","items":[{"location":"/Users/me/fx-agents","name":"fx-agents"},{"location":"/Users/me/notes","name":"notes","plain":true}]}"#
    #expect(HarnessMessage(line: line) == .microspacesChanged(items: [Self.agents, Self.notes]))
  }

  // MARK: The connection

  @Test func anAnonymousWindowListsItsFoldersAndFollowsThem() async {
    let fake = FakeHarness()
    fake.streams = stream(hello: Self.anonymousHello)
    let harness = connection(fake, reply: Self.reply)
    harness.connect()
    #expect(await eventually { harness.folders.items == [Self.notes] })
    #expect(harness.anonymous)
    #expect(harness.name == "(no macrospace)")
    #expect(harness.folder(at: "/Users/me/notes")?.plain == true)

    harness.handle(.message(.microspacesChanged(items: [Self.agents, Self.notes])))
    #expect(harness.folders.items == [Self.agents, Self.notes], "an added folder")
    harness.handle(.message(.microspacesChanged(items: [Self.agents])))
    #expect(harness.folders.items == [Self.agents], "a removed folder")
    harness.suspend()
  }

  @Test func theBroadcastArrivesOnTheStream() async {
    let fake = FakeHarness()
    fake.streams = stream(
      hello: Self.anonymousHello,
      [#"{"type":"microspaces-changed","items":[{"location":"/Users/me/fx-agents","name":"fx-agents"}]}"#])
    // The listing never answers, so only the broadcast can fill the list.
    let harness = connection(fake) { type, req in
      type == "microspaces" ? #"{"type":"error","req":"\#(req)","message":"busy"}"# : Self.reply(type, req)
    }
    harness.connect()
    #expect(await eventually { harness.folders.items == [Self.agents] })
    harness.suspend()
  }

  static let isoscope = HarnessMicrospace(location: "scopes/fx-isoscope", name: "fx-isoscope")
  static let arch = HarnessMicrospace(location: "fx-agents-arch", name: "fx-agents-arch")

  nonisolated private static func macrospaceReply(_ type: String, _ req: String) -> String {
    switch type {
    case "microspaces":
      #"{"type":"microspaces","req":"\#(req)","items":[{"location":"scopes/fx-isoscope","name":"fx-isoscope"}]}"#
    default: reply(type, req)
    }
  }

  @Test func aMacrospacesHarnessListsItsMicrospacesAndFollowsThem() async {
    let fake = FakeHarness()
    fake.streams = stream(hello: FakeHarness.hello)
    let harness = connection(fake, reply: Self.macrospaceReply)
    harness.connect()
    #expect(await eventually { harness.folders.items == [Self.isoscope] }, "listed after its hello")
    #expect(!harness.anonymous)
    #expect(harness.name == "fx-agents")
    harness.handle(.message(.microspacesChanged(items: [Self.arch, Self.isoscope])))
    #expect(harness.folders.items == [Self.arch, Self.isoscope], "the broadcast, in a macrospace too")
    await harness.folders.refresh()
    #expect(harness.folders.items == [Self.isoscope], "and on pull to refresh")
    harness.suspend()
  }

  @Test func anOlderHarnessThatDoesntListThemListsNone() async {
    let fake = FakeHarness()
    fake.streams = stream(hello: FakeHarness.hello)
    let harness = connection(fake) { type, req in
      type == "microspaces" ? #"{"type":"error","req":"\#(req)","message":"unknown request"}"# : Self.reply(type, req)
    }
    harness.connect()
    #expect(await eventually { harness.status == .online && harness.root != nil })
    await harness.folders.refresh()
    #expect(harness.folders.items == nil, "the window lists what it knows of, as before")
    harness.suspend()
  }

  @Test func aMacrospaceWindowsListHasEveryMicrospace() {
    let session = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "scopes/fx-macroscope", watchers: 0)
    func listing(_ view: AgentFilter) -> HarnessScreen.Listing {
      HarnessScreen.listing(
        sessions: [session], mail: [:], inactive: [], folders: [Self.isoscope, Self.arch],
        anonymous: false, view: view)
    }
    #expect(
      listing(.allFiles).groups.map(\.location)
        == ["fx-agents-arch", "scopes/fx-isoscope", "scopes/fx-macroscope"],
      "the idle ones too, and one the list hasn't caught up with, by path")
    #expect(
      listing(.all).groups.map(\.location)
        == ["fx-agents-arch", "scopes/fx-isoscope", "scopes/fx-macroscope"],
      "All Agents lists a microspace even with nothing in it")
    #expect(
      listing(.active).groups.map(\.location) == ["scopes/fx-macroscope"],
      "Active lists only a microspace with an active agent (scok 6.2.0)")
    #expect(listing(.allFiles).groups.allSatisfy { $0.folder == nil }, "headed by location, not name")
  }

  // MARK: How it shows

  @Test func itsFoldersShowByName() {
    #expect(HarnessLocation.display("/Users/me/notes") == "notes")
    #expect(HarnessLocation.display("docs") == "$/docs/", "a macrospace's locations are unchanged")
    #expect(HarnessLocation.display(".") == "$/")
    #expect(HarnessScreen.sectionTitle("/Users/me/notes", folder: Self.notes) == "notes")
    #expect(HarnessScreen.sectionTitle("/Users/me/gone", folder: nil) == "gone")
    #expect(HarnessScreen.folderSymbol(plain: true) == "folder")
    #expect(HarnessScreen.folderSymbol(plain: false) == "cube")
  }
}
