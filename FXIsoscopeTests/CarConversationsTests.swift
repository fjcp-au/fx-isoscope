import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// Conversations held in the car: the driving system prompt, the car mark the list shows, and
/// carrying a phone conversation on in the car.
@MainActor
struct CarConversationsTests {
  let defaults = UserDefaults(suiteName: "fx-car-tests-\(UUID().uuidString)")!
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-car-tests-\(UUID().uuidString)", isDirectory: true)

  func makeAgents(withProvider: Bool = true) -> NanoAgents {
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: MemoryNanoKeys(), defaults: defaults,
      transport: FixtureNanoTransport(), notifier: SilentNanoNotifier())
    if withProvider {
      agents.save(
        provider: NanoProvider(id: "p1", name: "Anthropic", kind: .anthropic, defaultModel: "claude-demo-large"),
        key: "fixture-key")
    }
    return agents
  }

  @Test func aCarConversationHasTheCarMarkAndNoStoredPrompt() throws {
    let agents = makeAgents()
    let session = try #require(agents.newCarSession())
    #expect(session.conversation.system == nil)
    #expect(agents.isCar(session.id))
    #expect(session.conversation.providerID == "p1")
    #expect(session.conversation.model == "claude-demo-large")
  }

  @Test func theDrivingPromptAsksForShortSpokenAnswers() {
    let prompt = NanoAgents.carSystemPrompt
    #expect(prompt.contains("driving and listening"))
    #expect(prompt.contains("no markdown"))
  }

  @Test func theDrivingPromptNamesTheAgentMicah() {
    #expect(NanoAgents.carSystemPrompt.contains("Your name is Micah (a pun on MICA, the harness)."))
    #expect(NanoAgents.carSystemPrompt.hasSuffix(NanoAgents.drivingRules))
  }

  @Test func aPhoneConversationHasNoCarMark() throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(!agents.isCar(session.id))
    #expect(session.conversation.system == nil)
  }

  @Test func carryingAPhoneConversationOnInTheCarMarksItAndStoresNoPrompt() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    for _ in 0..<250 where session.isStreaming { try? await Task.sleep(for: .milliseconds(20)) }
    let again = try #require(agents.carSession(id: session.id))
    #expect(again === session)
    #expect(agents.isCar(session.id))
    #expect(try NanoStore(directory: directory).load(id: session.id).system == nil)
  }

  @Test func theCarAndThePhoneShareOneSessionPerConversation() throws {
    let agents = makeAgents()
    let session = try #require(agents.newCarSession())
    #expect(agents.session(id: session.id) === session)
    #expect(agents.carSession(id: session.id) === session)
  }

  @Test func aDrivingPromptStoredByAnEarlierVersionIsClearedAndAnyOtherKept() throws {
    let store = NanoStore(directory: directory)
    try store.save(
      NanoConversation(
        id: "old", providerID: "p1", model: "claude-demo-large", system: NanoAgents.drivingRules,
        messages: [.user("Hi")]))
    try store.save(
      NanoConversation(
        id: "older", providerID: "p1", model: "claude-demo-large", system: NanoAgents.carSystemPrompt,
        messages: [.user("Hi")]))
    try store.save(
      NanoConversation(
        id: "own", providerID: "p1", model: "claude-demo-large", system: "Be a pirate.",
        messages: [.user("Hi")]))
    let agents = makeAgents()
    #expect(agents.session(id: "old")?.conversation.system == nil)
    #expect(try store.load(id: "old").system == nil)
    #expect(agents.session(id: "older")?.conversation.system == nil)
    #expect(agents.carSession(id: "own")?.conversation.system == "Be a pirate.")
  }

  @Test func theCarMarkSurvivesARelaunchAndGoesWithADeletedConversation() throws {
    let agents = makeAgents()
    let session = try #require(agents.newCarSession())
    #expect(makeAgents().isCar(session.id))
    agents.delete(id: session.id)
    #expect(!agents.isCar(session.id))
    #expect(!makeAgents().isCar(session.id))
  }

  @Test func withoutAProviderThereIsNoCarConversation() {
    let agents = makeAgents(withProvider: false)
    #expect(agents.newCarSession() == nil)
    #expect(agents.carSession(id: "missing") == nil)
  }
}
