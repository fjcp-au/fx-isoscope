import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// 074814 (row 10): the Scratch rows last listed are remembered per Mac, so a cold launch shows
/// them before a window has listed.
@MainActor
struct ScratchRowsStoreTests {
  static let tax = HarnessMicrospace(
    location: "/Users/me/Scratch/scratch-1", name: "scratch-1", scratch: true, title: "Tax receipts")
  static let other = HarnessMicrospace(location: "fx-agents-arch", name: "fx-agents-arch")
  static let stamp = "2026-12-17-100000+0800"

  private func conversation(_ location: String, stamp: String, slug: String?) -> HarnessConversation {
    HarnessConversation(location: location, id: stamp, stamp: stamp, short: slug ?? stamp, slug: slug)
  }

  @Test func captureKeepsOnlyScratchRowsAndTheirAgents() throws {
    let rows = try #require(
      StoredScratchRows.capture(
        folders: [Self.tax, Self.other],
        inactive: [
          conversation(Self.tax.location, stamp: Self.stamp, slug: "receipts"),
          conversation("fx-agents-arch", stamp: "other", slug: nil),
        ],
        live: [(stamp: "live", location: Self.tax.location, title: "Live one")]))
    #expect(rows.folders.map(\.location) == [Self.tax.location])
    #expect(rows.agents.map(\.stamp) == ["live", Self.stamp])
  }

  @Test func nothingListedYetCapturesNothing() {
    #expect(StoredScratchRows.capture(folders: nil, inactive: [], live: []) == nil)
  }

  @Test func aLiveAgentAlsoInTheConversationsIsKeptOnce() throws {
    let rows = try #require(
      StoredScratchRows.capture(
        folders: [Self.tax],
        inactive: [conversation(Self.tax.location, stamp: Self.stamp, slug: nil)],
        live: [(stamp: Self.stamp, location: Self.tax.location, title: nil)]))
    #expect(rows.agents.count == 1)
  }

  @Test func rowsRoundTripThroughDefaultsAndKeepEachMacApart() throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let one = try #require(
      StoredScratchRows.capture(folders: [Self.tax], inactive: [], live: []))
    StoredScratchRows.save(one, defaults, mac: "mac-a")
    #expect(StoredScratchRows.load(defaults, mac: "mac-a") == one)
    #expect(StoredScratchRows.load(defaults, mac: "mac-b") == nil)
  }

  private func pairedState(_ defaults: UserDefaults) -> (AppState, HarnessConnection) {
    let state = AppState(
      defaults: defaults, tokens: MemoryTokens(), harnessSession: FakeHarness().session,
      probe: { _ in .harness }, demo: nil)
    let first = state.pairHarness(PairingLink(string: "http://mac.local:8123/?t=a")!)
    first.suspend()
    return (state, first)
  }

  private func tax() throws -> StoredScratchRows {
    try #require(
      StoredScratchRows.capture(
        folders: [Self.tax],
        inactive: [conversation(Self.tax.location, stamp: Self.stamp, slug: "receipts")],
        live: []))
  }

  @Test func aColdLaunchEntryHasTheStoredRowsAndSaysWhy() throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (state, first) = pairedState(defaults)
    StoredScratchRows.save(try tax(), defaults, mac: first.macID)
    let entry = try #require(state.scratchEntry(onMac: first.macID))
    #expect(entry.stored == (try tax()))
    #expect(entry.showsStored, "nothing has listed, so the rows are the stored ones")
    #expect(entry.line?.contains("last listed") == true)
  }

  @Test func withNothingStoredTheEntryShowsNoStoredRows() throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (state, first) = pairedState(defaults)
    let entry = try #require(state.scratchEntry(onMac: first.macID))
    #expect(entry.stored == nil)
    #expect(!entry.showsStored)
  }

  @Test func nothingIsWrittenWhileTheReaderHasNotListed() async throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (state, first) = pairedState(defaults)
    _ = state.scratchEntry(onMac: first.macID)
    try await Task.sleep(for: .milliseconds(200))  // the watcher has run again
    #expect(StoredScratchRows.load(defaults, mac: first.macID) == nil)
  }

  @Test func theScreenListsTheStoredRowsWhileTheReaderHasNotListed() throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (_, first) = pairedState(defaults)
    let rows = try tax()
    let shown = HarnessScreen.listing(of: first, view: .all, scratchOnly: true, stored: rows)
    #expect(shown.groups.map(\.location) == [Self.tax.location])
    #expect(shown.groups.first?.inactive.map(\.stamp) == [Self.stamp])
    let none = HarnessScreen.listing(of: first, view: .all, scratchOnly: true)
    #expect(none.groups.isEmpty, "with nothing stored the unlisted reader shows nothing")
  }

  static let second = HarnessMicrospace(
    location: "/Users/me/Scratch/scratch-2", name: "scratch-2", scratch: true)

  @Test func theLiveRowsReplaceTheStoredOnesAndDropWhatIsGone() throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (state, first) = pairedState(defaults)
    let rows = try #require(
      StoredScratchRows.capture(folders: [Self.tax, Self.second], inactive: [], live: []))
    StoredScratchRows.save(rows, defaults, mac: first.macID)
    #expect(state.scratchEntry(onMac: first.macID)?.showsStored == true)
    first.handle(.message(.microspacesChanged(items: [Self.tax])))
    let entry = try #require(state.scratchEntry(onMac: first.macID))
    #expect(!entry.showsStored, "the reader has listed")
    let shown = HarnessScreen.listing(
      of: first, view: .all, scratchOnly: true, stored: entry.stored)
    #expect(shown.groups.map(\.location) == [Self.tax.location], "the stored second row is dropped")
  }

  @Test func aChangedListingIsSaved() async throws {
    let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
    let (state, first) = pairedState(defaults)
    try await Task.sleep(for: .milliseconds(200))  // the watcher tracks the new window
    first.handle(.message(.microspacesChanged(items: [Self.tax])))
    try await Task.sleep(for: .milliseconds(300))
    let saved = try #require(StoredScratchRows.load(defaults, mac: first.macID))
    #expect(saved.folders.map(\.location) == [Self.tax.location])
    #expect(state.scratchEntry(onMac: first.macID)?.stored == saved)
  }

  @Test func storedRowsBuildTheScreensListingBeforeAnyLiveOne() throws {
    let rows = try #require(
      StoredScratchRows.capture(
        folders: [Self.tax],
        inactive: [conversation(Self.tax.location, stamp: Self.stamp, slug: "receipts")],
        live: []))
    let listing = HarnessScreen.listing(
      sessions: [], mail: [:], inactive: rows.conversations, folders: rows.microspaces,
      anonymous: false, root: nil, view: .all, scratchOnly: true)
    #expect(listing.groups.map(\.location) == [Self.tax.location])
    #expect(listing.groups.first?.inactive.map(\.stamp) == [Self.stamp])
  }
}
