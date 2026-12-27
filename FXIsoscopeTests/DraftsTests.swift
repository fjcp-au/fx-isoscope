import Foundation
import MacsRemoteAPI
import Testing

@testable import FXIsoscope

/// Each session's unsent composer text (`Drafts`): kept per session, dropped on send,
/// surviving a relaunch (never in the demo), and forgotten with its window.
@MainActor
struct DraftsTests {
  let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
  let window = UUID()
  let other = UUID()

  private func session(_ pairing: UUID? = nil) -> HarnessSessionRef {
    HarnessSessionRef(pairingID: pairing ?? window, session: "s-\(UUID().uuidString.prefix(6))")
  }

  @Test func eachSessionKeepsItsOwnDraft() {
    let drafts = Drafts(defaults: defaults)
    let one = session(), another = session()
    drafts[one] = "half a thought"
    #expect(drafts[one] == "half a thought")
    #expect(drafts[another] == "", "another session's composer is empty")
  }

  @Test func sendingEmptiesItAndDropsIt() {
    let drafts = Drafts(defaults: defaults)
    let ref = session()
    drafts[ref] = "sent"
    drafts[ref] = ""
    #expect(drafts[ref] == "")
    #expect((defaults.dictionary(forKey: Drafts.defaultsKey) ?? [:]).isEmpty, "nothing left saved")
  }

  @Test func draftsSurviveARelaunch() {
    let ref = session()
    Drafts(defaults: defaults)[ref] = "still here"
    #expect(Drafts(defaults: defaults)[ref] == "still here")
  }

  @Test func theDemoKeepsThemOnlyWhileTheAppRuns() {
    let ref = session()
    let drafts = Drafts(defaults: nil)
    drafts[ref] = "demo text"
    #expect(drafts[ref] == "demo text")
    #expect(Drafts(defaults: nil)[ref] == "")
    let state = AppState(defaults: defaults, tokens: MemoryTokens(), demo: .standard)
    state.drafts[ref] = "demo text"
    for harness in state.harnesses { harness.suspend() }
    #expect(defaults.dictionary(forKey: Drafts.defaultsKey) == nil, "the demo saves nothing")
  }

  // MARK: By conversation

  @Test func aConversationsDraftFollowsItToAnotherSession() {
    let drafts = Drafts(defaults: defaults)
    let before = session(), after = session()
    drafts[before, conversation: "2026-11-10-215841+1100"] = "half a thought"
    #expect(drafts[after, conversation: "2026-11-10-215841+1100"] == "half a thought")
    #expect(drafts[after, conversation: "2026-11-10-200000+1100"] == "", "another conversation's is empty")
    #expect(drafts[after] == "", "the new id has none of its own")
  }

  @Test func keepingItByConversationLetsGoOfTheSessionsOwn() {
    let drafts = Drafts(defaults: defaults)
    let ref = session()
    drafts[ref] = "typed before the conversation was known"
    drafts[ref, conversation: "2026-11-10-215841+1100"] = drafts[ref]
    #expect(drafts[ref] == "")
    #expect(drafts[ref, conversation: "2026-11-10-215841+1100"] == "typed before the conversation was known")
    #expect((defaults.dictionary(forKey: Drafts.defaultsKey) ?? [:]).count == 1)
  }

  @Test func forgettingAPairingDropsOnlyItsDrafts() {
    let drafts = Drafts(defaults: defaults)
    let mine = session(window), theirs = session(other)
    drafts[mine] = "mine"
    drafts[theirs] = "theirs"
    drafts[mine, conversation: "2026-11-10-215841+1100"] = "mine too"
    drafts.forget(pairing: window)
    #expect(drafts[mine] == "")
    #expect(drafts[mine, conversation: "2026-11-10-215841+1100"] == "")
    #expect(drafts[theirs] == "theirs")
    #expect(Drafts(defaults: defaults)[mine] == "", "forgotten in the defaults too")
  }

  @Test func forgettingAWindowInTheAppDropsItsDrafts() throws {
    let state = AppState(
      defaults: defaults, tokens: MemoryTokens(), harnessSession: FakeHarness().session,
      demo: nil)
    let harness = state.pairHarness(try #require(PairingLink(string: "http://mac.local:8123/?t=x")))
    let ref = HarnessSessionRef(pairingID: harness.id, session: "s-1")
    state.drafts[ref] = "unsent"
    state.forget(harness)
    #expect(state.drafts[ref] == "")
  }
}
