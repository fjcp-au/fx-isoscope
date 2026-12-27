import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// The phone's own agents' shared state (`NanoAgents`): providers and the default, keys
/// kept apart from the settings, the model list, and the conversations on disk.
@MainActor
struct NanoAgentsTests {
  let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-nano-tests-\(UUID().uuidString)", isDirectory: true)

  func makeAgents(keys: MemoryNanoKeys = MemoryNanoKeys()) -> NanoAgents {
    NanoAgents(
      store: NanoStore(directory: directory), keys: keys, defaults: defaults,
      transport: FixtureNanoTransport(), notifier: SilentNanoNotifier())
  }

  func anthropic(_ id: String = "p1", model: String? = "claude-demo-large") -> NanoProvider {
    NanoProvider(id: id, name: "Anthropic", kind: .anthropic, defaultModel: model)
  }

  // MARK: Providers

  @Test func theFirstProviderBecomesTheDefault() {
    let agents = makeAgents()
    #expect(agents.defaultProvider == nil)
    #expect(!agents.canStartConversation)
    agents.save(provider: anthropic("a"))
    agents.save(provider: anthropic("b"))
    #expect(agents.defaultProvider?.id == "a")
    agents.setDefaultProvider("b")
    #expect(agents.defaultProvider?.id == "b")
    #expect(agents.canStartConversation)
  }

  @Test func providersAndTheDefaultSurviveARelaunch() {
    let agents = makeAgents()
    agents.save(provider: anthropic("a"))
    agents.save(provider: anthropic("b"))
    agents.setDefaultProvider("b")
    let again = makeAgents()
    #expect(again.providers.map(\.id) == ["a", "b"])
    #expect(again.defaultProvider?.id == "b")
  }

  @Test func theKeyIsNeverInTheSettings() throws {
    let keys = MemoryNanoKeys()
    let agents = makeAgents(keys: keys)
    agents.save(provider: anthropic(), key: "sk-secret-123")
    #expect(keys.key(for: "p1") == "sk-secret-123")
    for key in defaults.dictionaryRepresentation().keys {
      if let data = defaults.data(forKey: key) {
        #expect(!String(decoding: data, as: UTF8.self).contains("sk-secret-123"))
      }
    }
  }

  @Test func aBlankKeyChangesNothing() {
    let keys = MemoryNanoKeys()
    let agents = makeAgents(keys: keys)
    agents.save(provider: anthropic(), key: "sk-one")
    agents.save(provider: anthropic(), key: "   ")
    #expect(keys.key(for: "p1") == "sk-one")
    agents.save(provider: anthropic(), key: "sk-two")
    #expect(keys.key(for: "p1") == "sk-two")
    agents.deleteKey(for: "p1")
    #expect(!agents.hasKey(for: "p1"))
  }

  @Test func removingAProviderTakesItsKeyAndMovesTheDefault() {
    let keys = MemoryNanoKeys()
    let agents = makeAgents(keys: keys)
    agents.save(provider: anthropic("a"), key: "k")
    agents.save(provider: anthropic("b"), key: "k2")
    agents.remove(providerID: "a")
    #expect(agents.providers.map(\.id) == ["b"])
    #expect(agents.defaultProvider?.id == "b")
    #expect(keys.key(for: "a") == nil)
    #expect(keys.key(for: "b") == "k2")
  }

  // MARK: Models

  @Test func theModelListComesFromTheProviderNewestFirstAndIsKept() async {
    let agents = makeAgents()
    agents.save(provider: anthropic(), key: "k")
    await agents.refreshModels(for: "p1")
    #expect(agents.models(for: "p1").map(\.id) == ["claude-demo-large", "claude-demo-small"])
    #expect(agents.modelFailures["p1"] == nil)
    #expect(makeAgents().models(for: "p1").count == 2)
  }

  @Test func modelsAreFetchedOnlyWhenTheProviderCanGiveThem() async {
    let agents = makeAgents()
    #expect(!agents.canFetchModels(for: "p1"))  // not saved
    agents.save(provider: anthropic())
    #expect(!agents.canFetchModels(for: "p1"))  // no key
    await agents.fetchModelsIfAble(for: "p1")
    #expect(agents.models(for: "p1").isEmpty)
    #expect(agents.modelFailures["p1"] == nil)
    agents.save(provider: anthropic(), key: "k")
    #expect(agents.canFetchModels(for: "p1"))
    await agents.fetchModelsIfAble(for: "p1")
    #expect(agents.models(for: "p1").count == 2)
  }

  // MARK: Conversations

  @Test func noProviderNoConversation() {
    #expect(makeAgents().newSession() == nil)
  }

  @Test func aNewConversationStartsWithTheDefaultModelAndLeavesNothingUntilUsed() {
    let agents = makeAgents()
    agents.save(provider: anthropic(model: "claude-demo-small"))
    let session = agents.newSession()
    #expect(session?.conversation.model == "claude-demo-small")
    #expect(session?.conversation.providerID == "p1")
    #expect(agents.summaries.isEmpty)
    #expect(agents.session(id: session?.id ?? "") === session)
  }

  @Test func conversationsListNewestFirstAndDeleteGoes() {
    let agents = makeAgents()
    agents.save(provider: anthropic())
    let old = NanoConversation(
      providerID: "p1", model: "m", created: .now.addingTimeInterval(-100),
      messages: [.user("old one", created: .now.addingTimeInterval(-100))])
    let new = NanoConversation(
      providerID: "p1", model: "m", created: .now, messages: [.user("new one", created: .now)])
    agents.save(old)
    agents.save(new)
    #expect(agents.summaries.map(\.id) == [new.id, old.id])
    #expect(agents.session(id: old.id)?.conversation.title == "old one")
    agents.delete(id: old.id)
    #expect(agents.summaries.map(\.id) == [new.id])
    #expect(agents.session(id: old.id) == nil)
    #expect(makeAgents().summaries.map(\.id) == [new.id])
  }

  @Test func aRenameShowsInTheListAndTitleAndSurvivesARelaunch() {
    let agents = makeAgents()
    agents.save(provider: anthropic())
    let conversation = NanoConversation(providerID: "p1", model: "m", messages: [.user("first line")])
    agents.save(conversation)
    agents.rename(conversation.id, to: "  Packing list  ")
    #expect(agents.summaries.first?.title == "Packing list")
    #expect(agents.title(of: conversation) == "Packing list")
    agents.save(conversation)  // a new answer keeps the name
    #expect(agents.summaries.first?.title == "Packing list")
    let again = makeAgents()
    #expect(again.summaries.first?.title == "Packing list")
    #expect(again.names[conversation.id] == "Packing list")
  }

  @Test func aBlankNameGoesBackToTheFirstLineAndDeleteForgetsIt() {
    let agents = makeAgents()
    agents.save(provider: anthropic())
    let conversation = NanoConversation(providerID: "p1", model: "m", messages: [.user("first line")])
    agents.save(conversation)
    agents.rename(conversation.id, to: String(repeating: "x", count: 100))
    #expect(agents.names[conversation.id]?.count == NanoAgents.nameLimit)
    agents.rename(conversation.id, to: "   ")
    #expect(agents.summaries.first?.title == "first line")
    agents.rename(conversation.id, to: "Kept")
    agents.delete(id: conversation.id)
    #expect(makeAgents().names[conversation.id] == nil)
  }

  @Test func anUnknownConversationIsNil() {
    #expect(makeAgents().session(id: "nothing-here") == nil)
  }

  // MARK: Words

  @Test func errorsComeInPlainWords() {
    #expect(NanoAgents.words(for: .contextTooLong).localizedCaseInsensitiveContains("new conversation"))
    #expect(NanoAgents.words(for: .noKey).contains("Settings"))
    #expect(NanoAgents.words(for: .keyRefused).contains("key"))
    #expect(!NanoAgents.words(for: .rateLimited(retryAfter: nil)).isEmpty)
  }

  @Test func theDemoWithoutAProviderHasNone() {
    let agents = NanoAgents.demo(configured: false)
    #expect(agents.providers.isEmpty)
    #expect(NanoAgents.demo().summaries.count >= 1)
  }

  @Test func theNanoWindowIsNoPairing() {
    let state = AppState(demo: .standard)
    state.chosenWindow = NanoAgents.windowID
    #expect(state.showsNano)
    #expect(state.currentWindowID == NanoAgents.windowID)
    #expect(state.currentWindow == nil)
  }
}
