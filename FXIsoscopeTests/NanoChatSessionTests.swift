import Foundation
import MacsShared
import MacsSharedCore
import NanoChat
import Testing

@testable import FXIsoscope

/// One nano conversation's session (`NanoChatSession`), run against the fixture transport
/// (no network, no real key): sending, the answer kept, Stop, errors with Retry, the model.
@MainActor
struct NanoChatSessionTests {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-nano-session-tests-\(UUID().uuidString)", isDirectory: true)
  let notifier = SilentNanoNotifier()
  let keys = MemoryNanoKeys()

  func makeAgents() -> NanoAgents {
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: keys, defaults: nil,
      transport: FixtureNanoTransport(), notifier: notifier)
    agents.save(
      provider: NanoProvider(id: "p1", name: "Anthropic", kind: .anthropic, defaultModel: "claude-demo-large"),
      key: "fixture-key")
    return agents
  }

  func settle(_ session: NanoChatSession) async {
    for _ in 0..<250 where session.isStreaming { try? await Task.sleep(for: .milliseconds(20)) }
  }

  func waitForText(_ session: NanoChatSession) async {
    for _ in 0..<250 where session.streamingText?.isEmpty != false {
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  // MARK: The record

  @Test func aSentMessageIsRecordedAfterTheSessionEntryAndDeleteRemovesTheRecord() async throws {
    let recordDirectory = directory.appendingPathComponent("records", isDirectory: true)
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: keys, defaults: nil,
      transport: FixtureNanoTransport(), notifier: notifier,
      recording: NanoRecording(directory: recordDirectory))
    agents.save(
      provider: NanoProvider(id: "p1", name: "Anthropic", kind: .anthropic, defaultModel: "claude-demo-large"),
      key: "fixture-key")
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    let kinds = try NanoRecordStore(directory: recordDirectory).current(id: session.id).entries.map(\.kind)
    #expect(Array(kinds.prefix(2)) == ["session", "user"])
    agents.delete(id: session.id)
    #expect(!FileManager.default.fileExists(atPath: recordDirectory.appendingPathComponent(session.id).path))
  }

  // MARK: An answer

  @Test func anAnswerIsKeptSavedAndAnnounced() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("  Hello there  "))
    #expect(session.isStreaming)
    await settle(session)
    #expect(session.failure == nil)
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages[0].text == "Hello there")
    #expect(session.conversation.messages[1].text == "Hello from the fixture.")
    #expect(!session.conversation.messages[1].cutOff)
    // The answer's usage under it, as a `usage:` line (1.146.0; a line since 1.153.0).
    #expect(
      session.rows.map(\.kind) == [
        .human("Hello there", context: nil), .answer("Hello from the fixture."),
        .line(TranscriptLine(label: "usage", detail: "10 in, 15 out")),
      ])
    #expect(session.rows.map(\.id) == ["0", "2", "3"])
    #expect(session.rows.map(\.entry) == [0, 2, 3])
    #expect(session.canRetry == false)
    #expect(notifier.finished == [session.id])
    // On disk, and in the list.
    #expect(try NanoStore(directory: directory).load(id: session.id).messages.count == 2)
    #expect(agents.summaries.first?.title == "Hello there")
  }

  @Test func blankTextAndASecondSendWhileStreamingAreRefused() async throws {
    let agents = makeAgents()  // a session holds its agents weakly: keep them
    let session = try #require(agents.newSession())
    #expect(!session.send("   \n"))
    #expect(session.conversation.messages.isEmpty)
    #expect(session.send("slow please"))
    #expect(!session.send("another"))
    session.stop()
    await settle(session)
    #expect(session.conversation.messages.filter { $0.role == .user }.count == 1)
  }

  // MARK: Stop

  @Test func stopKeepsWhatCameMarkedCutOffAndRetryReplacesIt() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("slow answer"))
    await waitForText(session)
    session.stop()
    await settle(session)
    #expect(session.failure == nil)
    #expect(session.lastAnswerCutOff)
    #expect(session.conversation.messages.last?.text.isEmpty == false)
    #expect(session.canRetry)
    #expect(session.failureWords == nil)
    session.retry()
    #expect(session.isStreaming)
    session.stop()
    await settle(session)
    // Still one question; the cut-off answer was replaced, not stacked.
    #expect(session.conversation.messages.filter { $0.role == .user }.count == 1)
    #expect(session.conversation.messages.filter { $0.role == .assistant }.count <= 1)
  }

  // MARK: Errors

  @Test func aBusyProviderIsAnInlineErrorAndRetrySendsAgain() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("flaky one"))
    await settle(session)
    #expect(session.failure != nil)
    #expect(session.failureWords?.isEmpty == false)
    #expect(session.canRetry)
    // The question stays; nothing was announced.
    #expect(session.conversation.messages.map(\.role) == [.user])
    #expect(notifier.finished.isEmpty)
    session.retry()
    await settle(session)
    #expect(session.failure == nil)
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(notifier.finished == [session.id])
  }

  @Test func aTooLongConversationSaysSoAndSuggestsANewOne() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("toolong"))
    await settle(session)
    #expect(session.failure == .contextTooLong)
    #expect(session.failureWords?.localizedCaseInsensitiveContains("new conversation") == true)
  }

  @Test func noKeyIsSaidInWords() async throws {
    let agents = makeAgents()
    agents.deleteKey(for: "p1")
    let session = try #require(agents.newSession())
    #expect(session.send("hello"))
    await settle(session)
    #expect(session.failure == .noKey)
    #expect(session.failureWords?.contains("Settings") == true)
  }

  @Test func aRemovedProviderCannotBeContinued() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    agents.remove(providerID: "p1")
    #expect(!session.send("hello"))
    #expect(session.notice != nil)
    #expect(session.failureWords == session.notice)
    #expect(session.conversation.messages.isEmpty)
  }

  // MARK: The model

  @Test func theModelChangesFromTheNextMessageAndIsRemembered() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.conversation.model == "claude-demo-large")
    #expect(session.send("first"))
    await settle(session)
    session.setModel("  claude-demo-small ")
    #expect(session.conversation.model == "claude-demo-small")
    session.setModel("   ")
    #expect(session.conversation.model == "claude-demo-small")
    #expect(try NanoStore(directory: directory).load(id: session.id).model == "claude-demo-small")
    #expect(agents.summaries.first?.model == "claude-demo-small")
  }

  @Test func withoutAModelItSaysSoAndKeepsTheText() throws {
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: keys, defaults: nil,
      transport: FixtureNanoTransport(), notifier: notifier)
    agents.save(provider: NanoProvider(id: "p2", name: "Local", kind: .openAICompatible, requiresKey: false))
    let session = try #require(agents.newSession())
    #expect(session.conversation.model.isEmpty)
    #expect(!session.send("hello"))
    #expect(session.notice?.contains("model") == true)
  }

  // MARK: The driving rules

  /// The `system` of the last chat request the transport saw (nil when it had none).
  func systemSent(_ transport: FixtureNanoTransport) async -> String? {
    let requests = await transport.requests.filter { $0.url?.path.hasSuffix("/models") != true }
    guard let body = requests.last?.httpBody,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return nil }
    return object["system"] as? String
  }

  func makeAgents(transport: FixtureNanoTransport) -> NanoAgents {
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: keys, defaults: nil,
      transport: transport, notifier: notifier)
    agents.save(
      provider: NanoProvider(id: "p1", name: "Anthropic", kind: .anthropic, defaultModel: "claude-demo-large"),
      key: "fixture-key")
    return agents
  }

  @Test func theDrivingRulesGoWithTheRequestAndAreNeverSaved() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    session.driving = true
    #expect(session.driving)
    #expect(session.send("Hello"))
    await settle(session)
    #expect(await systemSent(transport) == NanoAgents.carSystemPrompt)
    #expect(session.conversation.system == nil)
    #expect(try NanoStore(directory: directory).load(id: session.id).system == nil)

    // Let go: the next send from the phone carries the conversation's own prompt (none here, so the name line alone).
    session.driving = false
    #expect(!session.driving)
    #expect(session.send("And again"))
    await settle(session)
    #expect(await systemSent(transport) == NanoAgents.nameLine)
  }

  @Test func aPhoneConversationIsToldItsNameAndNothingMoreAndItIsNeverSaved() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    #expect(
      await systemSent(transport)
        == "Your name is Micah (a pun on MICA, the harness). " + NanoMessage.contextExplanation + " "
        + NanoAgents.usageExplanation + " " + NanoAgents.placeExplanation)
    #expect(session.conversation.system == nil)
    #expect(try NanoStore(directory: directory).load(id: session.id).system == nil)
  }

  // MARK: The date and time (scki 6.31.0)

  /// The `messages` of the last chat request the transport saw.
  func messagesSent(_ transport: FixtureNanoTransport) async -> [[String: Any]] {
    let requests = await transport.requests.filter { $0.url?.path.hasSuffix("/models") != true }
    guard let body = requests.last?.httpBody,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return [] }
    return object["messages"] as? [[String: Any]] ?? []
  }

  @Test func aSentMessageCarriesTheTimeItWasSentInItsTurnContext() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    let stored = try #require(session.conversation.messages.first)
    let context = try #require(stored.context)
    #expect(context.hasPrefix("[now: "))
    #expect(stored.text == "Hello")
    // Stored, so it survives a reload as it was.
    #expect(try NanoStore(directory: directory).load(id: session.id).messages.first?.context == context)
    // Sent after the text, in a block of its own.
    let sent = try #require(await messagesSent(transport).first)
    let blocks = try #require(sent["content"] as? [[String: Any]])
    #expect(blocks.map { $0["text"] as? String } == stored.modelContent.blocks)
    #expect((blocks.last?["text"] as? String)?.contains(context) == true)
  }

  // MARK: Usage (1.146.0)

  @Test func theNextMessageCarriesTheLastAnswersUsage() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    #expect(session.conversation.messages[0].context?.contains("[usage:") == false)
    #expect(session.send("Again"))
    await settle(session)
    let context = try #require(session.conversation.messages[2].context)
    #expect(context.hasPrefix("[now: "))
    #expect(context.hasSuffix("\n[usage: your last answer: 10 in, 15 out]"))
    let sent = await messagesSent(transport)
    let blocks = try #require(sent[2]["content"] as? [[String: Any]])
    #expect((blocks.last?["text"] as? String)?.contains("[usage: your last answer: 10 in, 15 out]") == true)
  }

  @Test func usageInWords() throws {
    let usage = NanoUsage(inputTokens: 1234, outputTokens: 56, cacheReadTokens: 10000, cacheWriteTokens: 200)
    #expect(NanoChatSession.usageWords(usage) == "1,234 in, 56 out, 10,000 cache read, 200 cache write")
    #expect(NanoChatSession.usageWords(NanoUsage()) == nil)
    let date = Date(timeIntervalSince1970: 0)
    let utc = try #require(TimeZone(identifier: "UTC"))
    #expect(NanoChatSession.context(now: date, previous: nil, in: utc) == NanoMessage.nowLine(date, in: utc))
    #expect(NanoChatSession.context(now: date, previous: NanoUsage(), in: utc) == NanoMessage.nowLine(date, in: utc))
    #expect(
      NanoChatSession.context(now: date, previous: NanoUsage(outputTokens: 5), in: utc)
        == NanoMessage.nowLine(date, in: utc) + "\n[usage: your last answer: 5 out]")
  }

  @Test func theTranscriptShowsTheTextAlone() async throws {
    let agents = makeAgents(transport: FixtureNanoTransport())
    let session = try #require(agents.newSession())
    #expect(session.send("Hello"))
    await settle(session)
    #expect(session.rows.first?.kind == .human("Hello", context: nil))
  }

  @Test func theCarsPromptSaysWhereTheTimeIsAndDiffersFromTheEarlierOne() {
    #expect(NanoAgents.earlierCarSystemPrompts.allSatisfy { $0 != NanoAgents.carSystemPrompt })
    #expect(NanoAgents.carSystemPrompt.contains(NanoMessage.contextExplanation))
  }

  @Test func aPromptTheUserWroteIsSentUntouchedFromThePhone() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    session.setSystem("Be a pirate.")
    #expect(session.send("Hello"))
    await settle(session)
    #expect(await systemSent(transport) == "Be a pirate.")
  }

  @Test func theNameLineIsTheFirstOfTheCarsPromptToo() {
    #expect(NanoAgents.phoneSystem(over: nil) == NanoAgents.nameLine)
    #expect(NanoAgents.phoneSystem(over: "") == NanoAgents.nameLine)
    #expect(NanoAgents.phoneSystem(over: "Mine") == "Mine")
    #expect(NanoAgents.carSystemPrompt.hasPrefix(NanoAgents.nameLine))
  }

  @Test func theDrivingRulesFollowTheConversationsOwnPrompt() async throws {
    let transport = FixtureNanoTransport()
    let agents = makeAgents(transport: transport)
    let session = try #require(agents.newSession())
    session.setSystem("Be a pirate.")
    session.driving = true
    #expect(session.send("Hello"))
    await settle(session)
    #expect(await systemSent(transport) == "Be a pirate.\n\n" + NanoAgents.carSystemPrompt)
    #expect(session.conversation.system == "Be a pirate.")
    session.driving = false
    #expect(session.send("Again"))
    await settle(session)
    #expect(await systemSent(transport) == "Be a pirate.")
  }

  @Test func drivingSystemJoinsTheOwnPromptAndTheRules() {
    #expect(NanoAgents.drivingSystem(over: nil) == NanoAgents.carSystemPrompt)
    #expect(NanoAgents.drivingSystem(over: "") == NanoAgents.carSystemPrompt)
    #expect(NanoAgents.drivingSystem(over: "Mine") == "Mine\n\n" + NanoAgents.carSystemPrompt)
  }

  // MARK: Deletion

  @Test func deletingWhileAnAnswerComesLeavesNothingBehind() async throws {
    let agents = makeAgents()
    let session = try #require(agents.newSession())
    #expect(session.send("slow answer"))
    agents.delete(id: session.id)
    await settle(session)
    #expect(!session.isStreaming)
    #expect(agents.summaries.isEmpty)
    #expect(agents.session(id: session.id) == nil)
  }
}
