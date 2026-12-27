import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// Restart and Stop mid-turn (hub 1.103.0, scopekit 4.1.0): offered by `hello.features`, sent
/// as `restart-agent` / `stop-agent`, the refusal in the hub's words, and the pending state
/// from the summary's `agent_ending`.
@MainActor
struct HarnessAgentEndingTests {
  nonisolated private static let stamp = "2026-11-05-100000+1100-tabs"

  /// A hello the hub of 1.103.0 sends: both features for agent sessions and file sessions.
  private static let helloWithFeatures =
    #"{"type":"hello","protocol":1,"version":"0.6.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1,"features":["restart-folder-agent","stop-folder-agent","restart-agent","stop-agent"]}"#

  /// A harness answering `restart-agent` / `stop-agent` with `agent-restarting` /
  /// `agent-stopping` (or, when `refusal` is set, an error), and `stop` with `stopped`.
  private func online(_ fake: FakeHarness, hello: String, refusal: String? = nil)
    async -> HarnessConnection
  {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), hello], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      if let refusal, type == "restart-agent" || type == "stop-agent" {
        return .init(
          status: 200,
          lines: [
            #"{"type":"error","req":"\#(req)","session":"\#(session)","message":"\#(refusal)"}"#
          ])
      }
      switch type {
      case "restart-agent":
        return .init(
          status: 200,
          lines: [
            #"{"type":"agent-restarting","req":"\#(req)","session":"\#(session)","was":"awake"}"#
          ])
      case "stop-agent":
        return .init(
          status: 200,
          lines: [
            #"{"type":"agent-stopping","req":"\#(req)","session":"\#(session)","was":"awake"}"#
          ])
      case "stop":
        return .init(
          status: 200, lines: [#"{"type":"stopped","req":"\#(req)","session":"\#(session)"}"#])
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

  private func started(_ harness: HarnessConnection, kind: String = "agent") {
    say(
      harness,
      #"{"type":"session-started","session":"s1","kind":"\#(kind)","location":"ms","summary":{"state":"working","conversation":"\#(Self.stamp)","title":"tabs"}}"#
    )
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  // MARK: The pending state

  @Test func theSummaryNamesWhatTheHubIsDoing() {
    #expect(HarnessConnection.AgentEnding(nil) == nil)
    #expect(HarnessConnection.AgentEnding(HarnessSessionSummary(state: "idle")) == nil)
    #expect(
      HarnessConnection.AgentEnding(HarnessSessionSummary(state: "working", agentEnding: "restarting"))
        == .restarting)
    #expect(
      HarnessConnection.AgentEnding(HarnessSessionSummary(state: "working", agentEnding: "stopped"))
        == .stopping)
    #expect(HarnessConnection.AgentEnding.restarting.words == "Restarting…")
    #expect(HarnessConnection.AgentEnding.stopping.words == "Stopping…")
  }

  @Test func aSessionUpdateShowsAndClearsThePendingState() async {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    started(harness)
    #expect(harness.agentEnding("s1") == nil)
    say(
      harness,
      #"{"type":"session-updated","session":"s1","summary":{"state":"working","agent_ending":"restarting"}}"#
    )
    #expect(harness.agentEnding("s1") == .restarting)
    say(
      harness,
      #"{"type":"session-updated","session":"s1","summary":{"state":"working","agent_ending":"stopped"}}"#
    )
    #expect(harness.agentEnding("s1") == .stopping)
    say(harness, #"{"type":"session-updated","session":"s1","summary":{"state":"idle"}}"#)
    #expect(harness.agentEnding("s1") == nil)
    harness.suspend()
  }

  // MARK: What the hub offers

  @Test func theFeaturesDecideWhatIsOffered() async throws {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    started(harness)
    let target = try #require(harness.restartTarget("s1"))
    #expect(harness.offersAgentRestart("s1"))
    #expect(harness.offersAgentStop("s1"))
    #expect(harness.canRestartInPlace(target))
    harness.suspend()
  }

  @Test func anOlderHubOffersNeither() async throws {
    let fake = FakeHarness()
    let harness = await online(fake, hello: FakeHarness.hello)
    started(harness)
    let target = try #require(harness.restartTarget("s1"))
    #expect(!harness.offersAgentRestart("s1"))
    #expect(!harness.offersAgentStop("s1"))
    #expect(!harness.canRestartInPlace(target))
    harness.suspend()
  }

  @Test func aSessionThatIsntListedIsntRestartedInPlace() async {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    let target = HarnessConnection.RestartTarget(
      session: "s1", kind: "agent", location: "ms", conversation: Self.stamp)
    #expect(!harness.canRestartInPlace(target), "an ended session resumes its conversation")
    #expect(await harness.restartAgent("s1") == "It isn’t active.")
    #expect(requests(fake, "restart-agent").isEmpty)
    harness.suspend()
  }

  // MARK: Sending them

  @Test func restartSendsRestartAgentAndNothingElse() async throws {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    started(harness)
    #expect(await harness.restartAgent("s1") == nil)
    #expect(requests(fake, "restart-agent").count == 1)
    #expect(requests(fake, "restart-agent").first?["session"] as? String == "s1")
    #expect(requests(fake, "stop").isEmpty)
    #expect(requests(fake, "start").isEmpty)
    harness.suspend()
  }

  @Test func theHubsRefusalIsShownInItsWords() async throws {
    let fake = FakeHarness()
    let harness = await online(
      fake, hello: Self.helloWithFeatures, refusal: "it has no conversation to resume")
    started(harness)
    #expect(await harness.restartAgent("s1") == "it has no conversation to resume")
    #expect(await harness.stop("s1") == "it has no conversation to resume")
    harness.suspend()
  }

  @Test func stopSendsStopAgentWhereOfferedElseStop() async throws {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    started(harness)
    #expect(await harness.stop("s1") == nil)
    #expect(requests(fake, "stop-agent").count == 1)
    #expect(requests(fake, "stop").isEmpty)
    harness.suspend()

    let older = FakeHarness()
    let oldHarness = await online(older, hello: FakeHarness.hello)
    started(oldHarness)
    #expect(await oldHarness.stop("s1") == nil)
    #expect(requests(older, "stop").count == 1)
    #expect(requests(older, "stop-agent").isEmpty)
    oldHarness.suspend()
  }

  /// Closing a file's row (its Close swipe, Close Viewer, Close Editor) ends the session with
  /// `stop`, even where the hub offers `stop-agent`, which would only put the file's agent
  /// to sleep and leave the file open (arch backlog 20261127122123).
  @Test(arguments: ["viewer", "editor"])
  func closeSendsStopEvenWhereStopAgentIsOffered(kind: String) async throws {
    let fake = FakeHarness()
    let harness = await online(fake, hello: Self.helloWithFeatures)
    started(harness, kind: kind)
    #expect(harness.offersAgentStop("s1"))
    #expect(await harness.close("s1") == nil)
    #expect(requests(fake, "stop").map { $0["session"] as? String } == ["s1"])
    #expect(requests(fake, "stop-agent").isEmpty)
    harness.suspend()
  }

  /// A file's agent's Move to Bin (on its own row: the file's row has none since harmonise
  /// isos-7) asks about the agent and says the file stays.
  @Test func aFilesMoveToBinSaysTheFileStays() throws {
    let file = try #require(
      HarnessScreen.deleteTarget(for: Self.stamp, at: "ms", among: nil, file: true))
    #expect(file.isFile)
    #expect(file.name == "", "never the stamp")
    #expect(file.title == "Move the agent to the Bin?")
    #expect(file.message.contains("The file stays, and closes if it’s open."))
    #expect(file.message.contains("Put Back"))
    let named = HarnessScreen.ConversationTarget(
      id: Self.stamp, location: "ms", name: "notes", isFile: true)
    #expect(named.title == "Move the agent for “notes” to the Bin?")
    let agent = try #require(HarnessScreen.deleteTarget(for: Self.stamp, at: "ms", among: nil))
    #expect(!agent.isFile)
    #expect(!agent.message.contains("The file stays"))
    #expect(agent.message.contains("with its conversation and files"))
  }
}
