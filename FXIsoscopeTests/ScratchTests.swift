import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Scratch microspaces (fx-macroharness 1.92.0, mitp `docs/scratch.md`): the harness's
/// scratch macrospace lists its microspaces on `microspaces` (`scratch`, `title`), listed
/// last under Scratch, by title else folder name; `scratch-new` makes one and starts its
/// agent with the phone its first watcher.
@MainActor
struct ScratchTests {
  static let tax = HarnessMicrospace(
    location: "/Users/me/Scratch/scratch-1", name: "scratch-1", scratch: true, title: "Tax receipts")
  static let untitled = HarnessMicrospace(
    location: "/Users/me/Scratch/scratch-2", name: "scratch-2", scratch: true)
  static let arch = HarnessMicrospace(location: "fx-agents-arch", name: "fx-agents-arch")
  static let zed = HarnessMicrospace(location: "zed", name: "zed")

  /// What the scratch macrospace's harness also lists: each scratch folder walked, by name.
  static let walkedTax = HarnessMicrospace(location: "scratch-1", name: "scratch-1")
  static let walkedUntitled = HarnessMicrospace(location: "scratch-2", name: "scratch-2")
  /// The scratch macrospace's root: the folder holding the scratch rows' folders.
  static let scratchRoot = "/Users/me/Scratch"
  static let agentsRoot = "/Users/me/Development/fx-agents"

  private func listing(
    _ folders: [HarnessMicrospace], anonymous: Bool = false, root: String? = ScratchTests.scratchRoot,
    sessions: [HarnessSessionInfo] = []
  ) -> HarnessScreen.Listing {
    HarnessScreen.listing(
      sessions: sessions, mail: [:], inactive: [], folders: folders, anonymous: anonymous,
      root: root, view: .allFiles)
  }

  @Test func scratchMicrospacesAreListedLastUnderScratchInTheScratchWindow() {
    let groups = listing([Self.tax, Self.untitled]).groups
    #expect(
      groups.map(\.location) == ["/Users/me/Scratch/scratch-1", "/Users/me/Scratch/scratch-2"])
    let panels = HarnessScreen.listPanels(groups)
    #expect(panels.map(\.scratchHeading) == [true, false], "one Scratch heading, above the first")
    #expect(Set(panels.map(\.id)).count == panels.count, "each panel its own id")
  }

  @Test func theScratchWindowListsEachScratchMicrospaceOnce() {
    // Its harness lists each one walked (relative, no title) and as a scratch row.
    let groups = listing([Self.walkedTax, Self.walkedUntitled, Self.tax, Self.untitled]).groups
    #expect(
      groups.map(\.location) == ["/Users/me/Scratch/scratch-1", "/Users/me/Scratch/scratch-2"])
    #expect(groups.allSatisfy { $0.isScratch })
  }

  @Test func whatTheWalkedLocationHadIsTheScratchRowsInTheScratchWindow() {
    let walked = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "scratch-1", watchers: 0)
    let absolute = HarnessSessionInfo(
      session: "s2", kind: HarnessKinds.agent, location: "/Users/me/Scratch/scratch-1", watchers: 0)
    let groups = listing(
      [Self.walkedTax, Self.tax], sessions: [walked, absolute]
    ).groups
    #expect(groups.map(\.location) == ["/Users/me/Scratch/scratch-1"])
    #expect(Set(groups.first?.sessions.map(\.session) ?? []) == ["s1", "s2"])
  }

  @Test func anotherWindowListsNoScratchMicrospace() {
    // Every harness serves them, so its list has them; the window leaves them out.
    let groups = listing([Self.tax, Self.zed, Self.untitled, Self.arch], root: Self.agentsRoot).groups
    #expect(groups.map(\.location) == ["fx-agents-arch", "zed"])
    #expect(HarnessScreen.listPanels(groups).allSatisfy { !$0.scratchHeading })
  }

  @Test func anotherWindowListsNoSessionInAScratchMicrospaceEither() {
    let session = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "/Users/me/Scratch/scratch-1",
      watchers: 1)
    let groups = listing([Self.tax, Self.arch], root: Self.agentsRoot, sessions: [session]).groups
    #expect(groups.map(\.location) == ["fx-agents-arch"])
  }

  @Test func theNoMacrospaceWindowListsNoScratchMicrospaceEither() {
    let folder = HarnessMicrospace(location: "/Users/me/Notes", name: "Notes")
    let groups = listing([Self.tax, folder], anonymous: true, root: nil).groups
    #expect(groups.map(\.location) == ["/Users/me/Notes"])
  }

  @Test func theScratchWindowIsTheOneWhoseRootHoldsAScratchFolder() {
    let folders = [Self.tax, Self.arch]
    #expect(
      HarnessScreen.isScratchWindow(root: Self.scratchRoot, folders: folders, anonymous: false))
    #expect(
      HarnessScreen.isScratchWindow(root: Self.scratchRoot + "/", folders: folders, anonymous: false))
    #expect(
      !HarnessScreen.isScratchWindow(root: Self.agentsRoot, folders: folders, anonymous: false))
    #expect(!HarnessScreen.isScratchWindow(root: nil, folders: folders, anonymous: false))
    #expect(!HarnessScreen.isScratchWindow(root: "", folders: folders, anonymous: false))
    #expect(
      !HarnessScreen.isScratchWindow(root: Self.scratchRoot, folders: folders, anonymous: true))
    #expect(
      !HarnessScreen.isScratchWindow(root: Self.scratchRoot, folders: [Self.arch], anonymous: false))
  }

  /// New Scratch Agent from another window goes to this one: found from the scratch rows any
  /// window serves, even before the scratch window has listed its own.
  @Test func theScratchWindowIsFoundAmongTheWindowsByTheRowsAnyOfThemServes() {
    let windows: [(root: String?, anonymous: Bool)] = [
      (Self.agentsRoot, false), (nil, true), (Self.scratchRoot, false),
    ]
    #expect(HarnessScreen.scratchWindowIndex(windows: windows, scratchRows: [Self.tax]) == 2)
    #expect(
      HarnessScreen.scratchWindowIndex(
        windows: windows, scratchRows: [Self.arch, Self.untitled, Self.tax]) == 2)
    // The scratch root with a trailing slash, as a hello may give it.
    let slashed: [(root: String?, anonymous: Bool)] = [
      (Self.agentsRoot, false), (Self.scratchRoot + "/", false),
    ]
    #expect(HarnessScreen.scratchWindowIndex(windows: slashed, scratchRows: [Self.tax]) == 1)
  }

  @Test func noScratchWindowIsFoundWithoutAPairedOneOrAScratchRow() {
    // Not paired: no window's root holds the scratch folders.
    let unpaired: [(root: String?, anonymous: Bool)] = [
      (Self.agentsRoot, false), ("/Users/me/Other", false),
    ]
    #expect(HarnessScreen.scratchWindowIndex(windows: unpaired, scratchRows: [Self.tax]) == nil)
    // No scratch microspace yet (a walked folder is not a scratch row).
    let scratch: [(root: String?, anonymous: Bool)] = [(Self.scratchRoot, false)]
    #expect(
      HarnessScreen.scratchWindowIndex(
        windows: scratch, scratchRows: [Self.arch, Self.walkedTax]) == nil)
    // An anonymous window, or one with no root yet, is never it.
    let never: [(root: String?, anonymous: Bool)] = [
      (Self.scratchRoot, true), (nil, false), ("", false),
    ]
    #expect(HarnessScreen.scratchWindowIndex(windows: never, scratchRows: [Self.tax]) == nil)
    #expect(HarnessScreen.scratchWindowIndex(windows: [], scratchRows: [Self.tax]) == nil)
  }

  /// The scratch macrospace is one per machine: another Mac's window with the same root path
  /// is not this Mac's scratch window.
  @Test func theScratchWindowIsFoundAmongOneMacsWindowsAlone() {
    let windows: [(root: String?, anonymous: Bool, mac: String)] = [
      (Self.scratchRoot, false, "mac-b"), (Self.agentsRoot, false, "mac-a"),
      (Self.scratchRoot, false, "mac-a"),
    ]
    #expect(
      HarnessScreen.scratchWindowIndex(windows: windows, scratchRows: [Self.tax], onMac: "mac-a")
        == 2)
    #expect(
      HarnessScreen.scratchWindowIndex(windows: windows, scratchRows: [Self.tax], onMac: "mac-b")
        == 0)
    #expect(
      HarnessScreen.scratchWindowIndex(windows: windows, scratchRows: [Self.tax], onMac: "mac-c")
        == nil)
    // This Mac has no scratch window paired, though another Mac's has the same root.
    let elsewhere: [(root: String?, anonymous: Bool, mac: String)] = [
      (Self.scratchRoot, false, "mac-b"), (Self.agentsRoot, false, "mac-a"),
    ]
    #expect(
      HarnessScreen.scratchWindowIndex(
        windows: elsewhere, scratchRows: [Self.tax], onMac: "mac-a") == nil)
  }

  @Test func anInactiveConversationInAScratchMicrospaceLandsOnItsRow() {
    let walked = HarnessConversation(
      location: "scratch-1", id: "2026-11-05-100000+1100-tabs", stamp: "2026-11-05-100000+1100",
      short: "tabs")
    let absolute = HarnessConversation(
      location: "/Users/me/Scratch/scratch-1", id: "2026-11-04-100000+1100",
      stamp: "2026-11-04-100000+1100", short: "100000")
    let groups = HarnessScreen.listing(
      sessions: [], mail: [:], inactive: [walked, absolute],
      folders: [Self.walkedTax, Self.tax], anonymous: false, root: Self.scratchRoot,
      view: .allFiles
    ).groups
    #expect(groups.map(\.location) == ["/Users/me/Scratch/scratch-1"])
    #expect(groups.first?.inactive.map(\.id) == [walked.id, absolute.id])
    // Another window lists neither the row nor what is at it.
    let other = HarnessScreen.listing(
      sessions: [], mail: [:], inactive: [absolute], folders: [Self.tax], anonymous: false,
      root: Self.agentsRoot, view: .allFiles)
    #expect(other.groups.isEmpty)
  }

  @Test func aMailMarkAtTheWalkedLocationLandsOnTheScratchRow() {
    let mark = HarnessMailKey(microspace: "scratch-1", conversation: nil)
    let waiting = HarnessMailWaiting(count: 2, reason: .heldElsewhere)
    let listing = HarnessScreen.listing(
      sessions: [], mail: [mark: waiting], inactive: [], folders: [Self.walkedTax, Self.tax],
      anonymous: false, root: Self.scratchRoot, view: .allFiles)
    #expect(listing.groups.map(\.location) == ["/Users/me/Scratch/scratch-1"])
    #expect(listing.groups.first?.mail.map(\.key) == [mark])
  }

  @Test func noScratchMicrospaceMeansNoScratchSection() {
    let panels = HarnessScreen.listPanels(
      listing([Self.arch, Self.zed], root: Self.agentsRoot).groups)
    #expect(panels.allSatisfy { !$0.scratchHeading })
  }

  @Test func aRowShowsItsTitleElseItsFolderName() {
    let groups = listing([Self.tax, Self.untitled]).groups
    func name(_ group: HarnessScreen.LocationGroup) -> String {
      HarnessLocation.heading(group.location, folder: group.folder, macrospace: "").name
    }
    #expect(groups.map(name) == ["Tax receipts", "scratch-2"])
  }

  // MARK: New Scratch

  private func online(_ fake: FakeHarness, reply: @escaping @Sendable (String, String) -> String)
    async -> HarnessConnection
  {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [reply(type, req)])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  @Test func newScratchOpensTheMadeSessionWithoutAStart() async {
    let fake = FakeHarness()
    let harness = await online(fake) { type, req in
      type == "scratch-new"
        ? #"{"type":"scratch-made","req":"\#(req)","location":"/Users/me/Scratch/s9","name":"s9","session":"s9"}"#
        : #"{"type":"sessions","req":"\#(req)","sessions":[]}"#
    }
    #expect(await harness.newScratch() == .success("s9"))
    #expect(harness.sessions.contains { $0.session == "s9" && $0.location == "/Users/me/Scratch/s9" })
    #expect(harness.watches["s9"] != nil, "its watch is ready for the screen")
    let types = fake.seen.map { FakeHarness.request($0.body).type }
    #expect(types.contains("scratch-new") && !types.contains("start"))
    harness.suspend()
  }

  @Test func aRefusalShowsItsMessage() async {
    let fake = FakeHarness()
    let harness = await online(fake) { type, req in
      type == "scratch-new"
        ? #"{"type":"scratch-refused","req":"\#(req)","reason":"failed","message":"the disk is full"}"#
        : #"{"type":"sessions","req":"\#(req)","sessions":[]}"#
    }
    #expect(
      await harness.newScratch()
        == .failure(HarnessConnection.StartFailure(message: "the disk is full")))
    harness.suspend()
  }

  // MARK: The Scratch window, always (20 Nov)

  /// A Scratch entry's list is the scratch microspaces alone, whatever root its backing
  /// window has: the other windows' rows stay out.
  @Test func theScratchEntryListsOnlyTheScratchMicrospaces() {
    let groups = HarnessScreen.listing(
      sessions: [], mail: [:], inactive: [], folders: [Self.tax, Self.zed, Self.untitled, Self.arch],
      anonymous: false, root: Self.agentsRoot, view: .allFiles, scratchOnly: true
    ).groups
    #expect(groups.map(\.location).sorted() == [Self.tax.location, Self.untitled.location].sorted())
  }

  @Test func theBackingWindowIsTheFirstConnectedInPairingOrder() {
    #expect(ScratchEntry.backingIndex(online: [true, true, false]) == 0)
    // The first is not connected: the next one that is.
    #expect(ScratchEntry.backingIndex(online: [false, true, true]) == 1)
    #expect(ScratchEntry.backingIndex(online: [false, false, true]) == 2)
    // None connected: no backing, so New Scratch is off.
    #expect(ScratchEntry.backingIndex(online: [false, false]) == nil)
    #expect(ScratchEntry.backingIndex(online: []) == nil)
  }

  @Test func theEntryReadsTheBackingElseTheFirstThatHasListedElseTheFirst() {
    #expect(ScratchEntry.readerIndex(online: [false, true], listed: [true, true]) == 1)
    #expect(ScratchEntry.readerIndex(online: [false, false], listed: [false, true]) == 1)
    #expect(ScratchEntry.readerIndex(online: [false, false], listed: [false, false]) == 0)
    #expect(ScratchEntry.readerIndex(online: [], listed: []) == nil)
  }

  @Test func eachMacHasItsOwnStableScratchWindowId() {
    let air = ScratchEntry.windowID(mac: "host:0f0b15e1328d58df")
    #expect(air == ScratchEntry.windowID(mac: "host:0f0b15e1328d58df"))
    #expect(air != ScratchEntry.windowID(mac: "link:mac-mini.local"))
  }

  /// The demo: the Air shares its scratch window, the mac mini shares no scratch window.
  private func demoState() -> AppState {
    AppState(
      defaults: UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!, tokens: MemoryTokens(),
      demo: .standard)
  }

  @Test func aMacWithNoScratchWindowSharedHasAScratchEntryAndOneThatSharesItHasNone() async {
    let state = demoState()
    state.connectHarnesses()  // the app does it when it becomes active
    let real = { state.harnessMacs.filter { state.scratchWindow(onMac: $0.id) != nil } }
    #expect(await eventually(timeout: .seconds(15)) { !real().isEmpty })
    // Never two: the Mac whose scratch window is shared has no entry, and the id of its Scratch
    // window is the real one's.
    for mac in real() {
      #expect(state.scratchEntry(onMac: mac.id) == nil)
      #expect(state.scratchTarget(onMac: mac.id)?.windowID == state.scratchWindow(onMac: mac.id)?.id)
    }
    // Every other Mac has one, and New Scratch goes through it.
    let others = state.harnessMacs.filter { state.scratchWindow(onMac: $0.id) == nil }
    #expect(!others.isEmpty)
    for mac in others {
      let entry = state.scratchEntry(onMac: mac.id)
      #expect(entry?.id == ScratchEntry.windowID(mac: mac.id))
      #expect(state.scratchTarget(onMac: mac.id)?.windowID == entry?.id)
    }
    #expect(state.scratchEntries.map(\.macID) == others.map(\.id))
    for harness in state.harnesses { harness.suspend() }
  }

  @Test func aMacWithNoWindowConnectedShowsItsEntryReadOnlyWithTheWhy() {
    // Windows paired but never connected: nothing backs the entry, so New Scratch is off and
    // the entry says why instead of an error.
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let state = AppState(
      defaults: defaults, tokens: MemoryTokens(), harnessSession: FakeHarness().session,
      probe: { _ in .harness }, demo: nil)
    let first = state.pairHarness(PairingLink(string: "http://mac.local:8123/?t=a")!)
    first.suspend()
    let entry = state.scratchEntry(onMac: first.macID)
    #expect(entry != nil)
    #expect(entry?.backing == nil)
    #expect(entry?.canMakeNew == false)
    #expect(entry?.line?.contains("connect") == true)
    #expect(state.scratchTarget(onMac: first.macID)?.harness == nil, "never the current window")
    #expect(state.scratchEntry(onMac: "host:nobody") == nil, "a Mac with no window has none")
  }
}
