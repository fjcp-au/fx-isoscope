import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// Unpause from the phone (fx-scopekit 6.32.0's `unpause`): a paused agent's row and screen
/// offer it in Pause's place, enabled only when the hub offers it (`hello.features`) and the
/// summary says its MICA takes it (`can_unpause`); a refusal comes back in the harness's
/// words. And a dismissed notification's mark on the row (`dismissed`).
@MainActor
struct HarnessUnpauseTests {
  private static let helloWithFeatures =
    #"{"type":"hello","protocol":1,"version":"6.32.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1,"features":["unpause","dismiss"]}"#

  /// A harness online (its hello offering `unpause` when `offers`), answering `unpause`
  /// (refused for `refusing`).
  private func online(
    _ fake: FakeHarness, offers: Bool = true, refusing: Set<String> = []
  ) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(3, resumed: false), offers ? Self.helloWithFeatures : FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "unpause" where refusing.contains(session):
        return .init(
          status: 200,
          lines: [#"{"type":"error","req":"\#(req)","session":"\#(session)","message":"MICA is restarting"}"#])
      case "unpause":
        return .init(status: 200, lines: [#"{"type":"unpaused","req":"\#(req)","session":"\#(session)"}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    try? await Task.sleep(for: .milliseconds(100))  // the first list is in
    return harness
  }

  private func say(_ harness: HarnessConnection, _ line: String) {
    guard let message = HarnessMessage(line: line) else {
      Issue.record("not a message: \(line)")
      return
    }
    harness.handle(.message(message))
  }

  private func start(_ harness: HarnessConnection, _ session: String, kind: String = "agent", summary: String) {
    say(
      harness,
      #"{"type":"session-started","session":"\#(session)","kind":"\#(kind)","location":"ms","summary":\#(summary)}"#
    )
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func aPausedAgentUnpausesWithOneRequest() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(harness, "s1", summary: #"{"state":"paused","can_unpause":true}"#)
    #expect(harness.isPausedAgent("s1"))
    #expect(harness.canUnpause("s1"))
    #expect(await harness.unpause("s1") == nil)
    #expect(requests(fake, "unpause").map { $0["session"] as? String } == ["s1"])
    #expect(harness.canUnpause("s1"), "nothing asked any more: the summary says when it's back")
    harness.suspend()
  }

  @Test func unpauseIsOffOnlyGreyedWhenItCantBeDone() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    start(harness, "s1", summary: #"{"state":"paused"}"#)
    #expect(harness.isPausedAgent("s1"), "still in Pause's place")
    #expect(!harness.canUnpause("s1"), "an older MICA: greyed")
    start(harness, "s2", summary: #"{"state":"idle","can_unpause":true}"#)
    #expect(!harness.isPausedAgent("s2"), "not paused: Pause shows")
    start(harness, "s3", kind: "terminal", summary: #"{"paused":true,"running":false}"#)
    #expect(!harness.isPausedAgent("s3"), "a terminal resumes by its label")
    #expect(await harness.unpause("s1") == "It can’t be woken now.")
    #expect(requests(fake, "unpause").isEmpty)
    harness.suspend()
  }

  @Test func aHubThatDoesntOfferItKeepsItGreyed() async {
    let fake = FakeHarness()
    let harness = await online(fake, offers: false)
    start(harness, "s1", summary: #"{"state":"paused","can_unpause":true}"#)
    #expect(harness.isPausedAgent("s1"))
    #expect(!harness.canUnpause("s1"))
    harness.suspend()
  }

  @Test func aRefusedUnpauseSaysWhy() async {
    let fake = FakeHarness()
    let harness = await online(fake, refusing: ["s1"])
    start(harness, "s1", summary: #"{"state":"paused","can_unpause":true}"#)
    #expect(await harness.unpause("s1") == "MICA is restarting")
    #expect(HarnessRowText.couldNot("wake it", "MICA is restarting")
      == "The harness wouldn’t wake it: MICA is restarting.")
    #expect(harness.canUnpause("s1"), "free to ask again")
    harness.suspend()
  }

  @Test func theHelloSFeaturesAreKeptForTheBackground() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    #expect(harness.pairing.features == ["dismiss", "unpause"])
    #expect(harness.pairing.offers("dismiss"))
    harness.suspend()
  }

  // MARK: The dismissed mark

  @Test func aRowIsMarkedOnlyWhileTheDismissedAskIsOpen() {
    func summary(_ object: [String: Any]) -> HarnessSessionSummary { HarnessSessionSummary(object: object) }
    let approval: [String: Any] = ["state": "approval", "pending": ["command": "git push", "ask": "a1"]]
    #expect(!HarnessRowText.isDismissed(summary(approval)), "not dismissed")
    #expect(HarnessRowText.isDismissed(summary(approval.merging(["dismissed": "a1"]) { $1 })))
    #expect(
      !HarnessRowText.isDismissed(summary(approval.merging(["dismissed": "a0"]) { $1 })),
      "an earlier ask's dismissal")
    #expect(HarnessRowText.isDismissed(summary(["state": "waiting", "dismissed": "q1"])), "a question")
    #expect(!HarnessRowText.isDismissed(summary(["state": "idle", "dismissed": "q1"])), "answered since")
    #expect(!HarnessRowText.isDismissed(nil))
  }

  @Test func theMarkIsSaidAloud() {
    #expect(
      HarnessSidebarRow.label("Rust port", recipientMark: nil, dismissed: true)
        .contains("notification dismissed"))
    #expect(
      !HarnessSidebarRow.label("Rust port", recipientMark: nil)
        .contains("dismissed"))
  }
}
