import Foundation
import MacsSharedCore
import NanoChat
import Observation

/// The phone's own agents ("On this iPhone"): plain LLM chats that call an API provider
/// directly, with no harness behind them (arch's `docs/nanoagents-design.md`). This holds
/// what they share: the providers and which is the default, each provider's cached model
/// list, the keys (in the Keychain, through `NanoKeyStoring`), the conversations on disk
/// (`NanoStore`), and the live `NanoChatSession` of each one opened.
@MainActor
@Observable
final class NanoAgents {
  /// The window "On this iPhone" in the app's one list of windows: a fixed id, kept in
  /// `AppState.chosenWindow` when it's the one on screen. No pairing has it.
  nonisolated static let windowID = UUID(uuidString: "4E414E4F-0000-4000-8000-000000000001")!

  private(set) var providers: [NanoProvider]
  private(set) var defaultProviderID: String?
  /// Each provider's models, as last fetched (by its id).
  private(set) var modelLists: [String: [NanoModel]]
  /// The conversations, newest first.
  private(set) var summaries: [NanoConversationSummary] = []
  /// The names the user gave conversations (by id), in place of the first message's line.
  private(set) var names: [String: String]
  /// The providers whose model list is being fetched.
  private(set) var refreshing: Set<String> = []
  /// Why a provider's last model fetch failed (by its id), in plain words.
  private(set) var modelFailures: [String: String] = [:]

  let keys: any NanoKeyStoring
  let notifier: any NanoNotifying
  private let store: NanoStore
  /// The conversations' record in the one format of every agent (201157), written beside
  /// `store`; nil in tests and the demo.
  let recording: NanoRecording?
  /// Nil keeps the settings in memory only (tests, the demo).
  private let defaults: UserDefaults?
  /// The network, for the clients and the tool loop.
  let transport: any NanoTransport
  /// The repo each conversation has attached (Working Copy's folders).
  let repos: NanoRepos
  /// The audit record's queue; nil records nothing (the demo, the tests). There is no switch:
  /// the audit is always recorded (the GUI audit, item 20261124061358), and the old one's
  /// `nano.recordAudit` default is no longer read.
  let audit: NanoAuditRecorder?
  /// The phone's `settings.toml` (isos-3 step 2): `AppState` applies it, and a nanoagent's
  /// `phone-setting` tool writes it. In memory unless given a file.
  let settings: PhoneSettings
  @ObservationIgnored private var sessions: [String: NanoChatSession] = [:]
  /// The phone's place for a message's `[place: …]` line (`PlaceReporter.current`): nil while
  /// the switch is off, there is no fix, or the last is over an hour old. The live agents read
  /// the shared reporter, so the car has it with no phone screen; the tests and the demo set
  /// their own.
  @ObservationIgnored var place: @MainActor () -> Place? = { nil }
  /// Why a place the context carried is gone: `off` with the switch off, else `stale`.
  @ObservationIgnored var placeGone: @MainActor () -> PlaceGone = { .stale }
  /// The place each conversation's context last carried, in this run of the app: a new line
  /// goes when it moved past the 100 m rule (`Place.differs`) or was withdrawn.
  @ObservationIgnored var placesShown: [String: Place] = [:]

  static let providersKey = "nano.providers"
  static let defaultProviderKey = "nano.defaultProvider"
  static let modelsKey = "nano.models"
  static let carConversationsKey = "nano.carConversations"
  static let namesKey = "nano.names"

  /// What the car's conversations are told (arch's `docs/nanoagents-carplay-design.md`): sent
  /// after the conversation's own system prompt while the voice loop talks (`drivingSystem`),
  /// never stored in the conversation.
  static let carSystemPrompt = nameLine + " " + drivingRules

  /// What every nanoagent is told about itself: the name its "Micah:" label gives it, where it
  /// finds the date and time (each message's `<turn-context>`, scki 6.31.0), and its usage there
  /// (1.146.0).
  static let nameLine =
    "Your name is Micah (a pun on MICA, the harness). " + NanoMessage.contextExplanation + " " + usageExplanation
    + " " + placeExplanation

  /// What the `[place: …]` line of a message's turn context is (`NanoChatSession.context`), in
  /// the words of MICA's system prompt.
  static let placeExplanation =
    "A `[place: …]` line there is where the user is, from his iPhone, when he shares it: use it for times and places in the work; it stands until a new line or a withdrawal (`no longer known`, `no longer shared`), however old its time; never write it anywhere he hasn't asked for."

  /// What the `[usage: …]` line of a message's turn context is (`NanoChatSession.context`).
  static let usageExplanation =
    "A `[usage: …]` line there gives the tokens your previous answer took: in, out, and prompt-cache reads and writes (cache reads mean prompt caching is working)."

  /// The system prompt of a request made from the phone: the conversation's own, if it has one
  /// (a prompt the user wrote or edited is sent untouched), else just the name line. Never stored
  /// in the conversation.
  static func phoneSystem(over system: String?) -> String {
    if let system, !system.isEmpty { return system }
    return nameLine
  }

  /// The driving rules alone, as the first versions sent them (and stored them, see
  /// `dropStoredDrivingPrompt`).
  static let drivingRules =
    "The user is driving and listening: answer briefly, in plain spoken sentences, no markdown, "
    + "lists, code or tables; offer more only if asked."

  /// The system prompt of a request made while driving: the conversation's own, if it has one,
  /// then the driving rules.
  static func drivingSystem(over system: String?) -> String {
    guard let system, !system.isEmpty else { return carSystemPrompt }
    return system + "\n\n" + carSystemPrompt
  }

  /// The ids of the conversations held in the car, so the list can mark them.
  private(set) var carConversationIDs: Set<String>

  init(
    store: NanoStore, keys: any NanoKeyStoring, defaults: UserDefaults? = nil,
    transport: any NanoTransport = URLSessionNanoTransport(),
    notifier: any NanoNotifying = SilentNanoNotifier(),
    audit: NanoAuditRecorder? = nil,
    settings: PhoneSettings = PhoneSettings(url: nil),
    recording: NanoRecording? = nil
  ) {
    self.store = store
    self.recording = recording
    self.settings = settings
    self.audit = audit
    self.keys = keys
    self.defaults = defaults
    self.transport = transport
    self.notifier = notifier
    repos = NanoRepos(defaults: defaults)
    let decoder = JSONDecoder()
    providers =
      defaults?.data(forKey: Self.providersKey).flatMap { try? decoder.decode([NanoProvider].self, from: $0) }
      ?? []
    defaultProviderID = defaults?.string(forKey: Self.defaultProviderKey)
    carConversationIDs = Set(defaults?.stringArray(forKey: Self.carConversationsKey) ?? [])
    names = (defaults?.dictionary(forKey: Self.namesKey) as? [String: String]) ?? [:]
    modelLists =
      defaults?.data(forKey: Self.modelsKey).flatMap {
        try? decoder.decode([String: [NanoModel]].self, from: $0)
      } ?? [:]
    reload()
  }

  /// The app's: the Keychain, the real network, notifications, and the conversations under
  /// Application Support `nano/`; the audit record (`nano-audit/`) only on the standard
  /// defaults and outside the demo and the UI tests (`hasRecorder(defaults:environment:)`),
  /// so no test records.
  static func live(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> NanoAgents {
    NanoAgents(
      store: NanoStore(directory: defaultDirectory), keys: NanoKeychain(), defaults: defaults,
      notifier: NanoNotifier(),
      audit: hasRecorder(defaults: defaults, environment: environment)
        ? NanoAuditRecorder(directory: NanoAuditRecorder.defaultDirectory) : nil,
      settings: PhoneSettings(url: defaults === UserDefaults.standard ? PhoneSettings.containerURL : nil),
      recording: hasRecorder(defaults: defaults, environment: environment)
        ? NanoRecording(directory: NanoRecording.defaultDirectory) : nil)
  }

  /// Whether `live` makes a recorder: the standard defaults (a unit test's own defaults have
  /// none), and neither the demo (`FX_DEMO`) nor a UI test's launch (`FX_UI_TEST`).
  static func hasRecorder(defaults: UserDefaults, environment: [String: String]) -> Bool {
    defaults === UserDefaults.standard && environment["FX_UI_TEST"] == nil
      && environment["FX_DEMO"] == nil
  }

  // MARK: The audit record

  /// The number an answer about to start is recorded under; nil when nothing is recorded (no
  /// recorder).
  func auditAnswerNumber(for id: String) -> Int? {
    guard let audit else { return nil }
    return audit.nextAnswer(in: id)
  }

  /// Queues an entry. `title` for an entry is `auditTitle(id)`: the name the user gave the
  /// conversation, never its first message's line.
  func recordAudit(_ entry: @autoclosure () -> NanoAuditEntry) {
    guard let audit else { return }
    audit.record(entry())
  }

  /// The conversation's name for the record: only one the user gave it.
  func auditTitle(_ id: String) -> String? { names[id] }

  /// The one the phone's screens and the CarPlay scene share (the car scene can launch with
  /// no phone screen at all), on the standard defaults.
  static let shared: NanoAgents = {
    let agents = NanoAgents.live()
    agents.place = { PlaceReporter.shared.current() }
    agents.placeGone = { PlaceReporter.shared.gone }
    return agents
  }()

  static var defaultDirectory: URL {
    let base =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("nano", isDirectory: true)
  }

  // MARK: Providers

  func provider(_ id: String) -> NanoProvider? {
    providers.first { $0.id == id }
  }

  /// The provider a new conversation starts with: the chosen default, else the first.
  var defaultProvider: NanoProvider? {
    defaultProviderID.flatMap { self.provider($0) } ?? providers.first
  }

  /// Adds a provider (the first one becomes the default), or replaces the one with its id.
  /// False when a key was given and the store refused it (the provider is still saved).
  @discardableResult
  func save(provider: NanoProvider, key: String? = nil) -> Bool {
    var keyKept = true
    if let index = providers.firstIndex(where: { $0.id == provider.id }) {
      providers[index] = provider
    } else {
      providers.append(provider)
    }
    if defaultProviderID == nil || self.provider(defaultProviderID ?? "") == nil {
      defaultProviderID = provider.id
    }
    if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      keyKept = keys.setKey(key, for: provider.id)
    }
    persistSettings()
    return keyKept
  }

  func setDefaultProvider(_ id: String) {
    guard provider(id) != nil else { return }
    defaultProviderID = id
    persistSettings()
  }

  /// Removes a provider, its key and its model list. Its conversations stay on the phone,
  /// readable, but can't be continued.
  func remove(providerID: String) {
    providers.removeAll { $0.id == providerID }
    keys.deleteKey(for: providerID)
    modelLists[providerID] = nil
    modelFailures[providerID] = nil
    if defaultProviderID == providerID { defaultProviderID = providers.first?.id }
    persistSettings()
  }

  @discardableResult
  func setKey(_ key: String, for providerID: String) -> Bool { keys.setKey(key, for: providerID) }

  func deleteKey(for providerID: String) { keys.deleteKey(for: providerID) }

  func hasKey(for providerID: String) -> Bool { keys.hasKey(for: providerID) }

  /// Working Copy's URL key (its Settings → App Integrations), kept in the Keychain beside the
  /// providers' keys, for the nanoagents' git commands.
  var workingCopyKey: String? { keys.key(for: WorkingCopyURL.keyID) }

  /// Bumped on every change of the Working Copy key, so a view showing `hasWorkingCopyKey`
  /// redraws (the Keychain itself isn't observed).
  private var workingCopyKeyChanges = 0

  /// Whether a Working Copy key is saved: observed, for Settings' label.
  var hasWorkingCopyKey: Bool {
    _ = workingCopyKeyChanges
    return workingCopyKey != nil
  }

  @discardableResult
  func setWorkingCopyKey(_ key: String) -> Bool {
    defer { workingCopyKeyChanges += 1 }
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      keys.deleteKey(for: WorkingCopyURL.keyID)
      return true
    }
    return keys.setKey(trimmed, for: WorkingCopyURL.keyID)
  }

  private func persistSettings() {
    guard let defaults else { return }
    let encoder = JSONEncoder()
    defaults.set(try? encoder.encode(providers), forKey: Self.providersKey)
    defaults.set(defaultProviderID, forKey: Self.defaultProviderKey)
    defaults.set(try? encoder.encode(modelLists), forKey: Self.modelsKey)
  }

  func makeClient(for provider: NanoProvider) -> any NanoProviderClient {
    NanoClients.make(for: provider, transport: transport)
  }

  // MARK: Models

  /// The provider's models as last fetched, newest first where the provider says when.
  func models(for providerID: String) -> [NanoModel] {
    (modelLists[providerID] ?? []).sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
  }

  /// Whether the provider's models can be fetched: it is saved, and has its key if it needs one.
  func canFetchModels(for providerID: String) -> Bool {
    guard let provider = provider(providerID) else { return false }
    return !provider.requiresKey || hasKey(for: providerID)
  }

  /// Fetches the list when it can (`canFetchModels`): there is no Refresh Models; the list is
  /// fetched when the provider is saved, and when its editor or a conversation opens.
  func fetchModelsIfAble(for providerID: String) async {
    guard canFetchModels(for: providerID) else { return }
    await refreshModels(for: providerID)
  }

  /// Fetches the provider's model list and keeps it. A failure is kept, in words, in `modelFailures`.
  func refreshModels(for providerID: String) async {
    guard let provider = self.provider(providerID), !refreshing.contains(providerID) else { return }
    refreshing.insert(providerID)
    modelFailures[providerID] = nil
    defer { refreshing.remove(providerID) }
    do {
      let list = try await makeClient(for: provider).models(apiKey: keys.key(for: providerID))
      modelLists[providerID] = list
      persistSettings()
    } catch {
      modelFailures[providerID] = Self.words(for: (error as? NanoError) ?? .network(error.localizedDescription))
    }
  }

  // MARK: Conversations

  /// Re-reads the list from disk, newest first.
  func reload() {
    summaries = ((try? store.list()) ?? []).map(named).sorted { $0.lastActivity > $1.lastActivity }
  }

  // MARK: Names

  /// The longest name kept, in characters.
  static let nameLimit = 60

  /// The conversation's title: the name the user gave it, else its first message's line.
  func title(of conversation: NanoConversation) -> String {
    names[conversation.id] ?? conversation.title
  }

  /// Renames a conversation; a blank name goes back to the first message's line. Kept across
  /// launches (in the defaults, by id), shown in the list, the title, the car and notifications.
  func rename(_ id: String, to name: String) {
    let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
    names[id] = trimmed.isEmpty ? nil : trimmed
    defaults?.set(names, forKey: Self.namesKey)
    if let index = summaries.firstIndex(where: { $0.id == id }) {
      summaries[index].title = names[id] ?? sessions[id]?.conversation.title
        ?? (try? store.load(id: id))?.title ?? summaries[index].title
    }
  }

  private func named(_ summary: NanoConversationSummary) -> NanoConversationSummary {
    guard let name = names[summary.id] else { return summary }
    var named = summary
    named.title = name
    return named
  }

  /// Whether a conversation can be started: there is a provider.
  var canStartConversation: Bool { defaultProvider != nil }

  /// Whether the conversation is one held in the car (the list marks it).
  func isCar(_ id: String) -> Bool { carConversationIDs.contains(id) }

  private func markCar(_ id: String) {
    guard carConversationIDs.insert(id).inserted else { return }
    defaults?.set(carConversationIDs.sorted(), forKey: Self.carConversationsKey)
  }

  /// A new conversation for the car: the default provider and model. It is marked a car
  /// conversation from the start; the voice loop adds the driving rules to its requests.
  func newCarSession() -> NanoChatSession? {
    guard let session = newSession() else { return nil }
    markCar(session.id)
    return session
  }

  /// An existing conversation carried on in the car: the same live session the phone shows,
  /// marked a car conversation from then on.
  func carSession(id: String) -> NanoChatSession? {
    guard let session = session(id: id) else { return nil }
    markCar(id)
    return session
  }

  /// An empty conversation with the default provider and its default model. It is saved with
  /// its first message, not before, so an unused one leaves nothing behind. Nil with no provider.
  func newSession() -> NanoChatSession? {
    guard let provider = defaultProvider else { return nil }
    sessions = sessions.filter { !$0.value.conversation.messages.isEmpty || $0.value.isStreaming }
    let model = provider.defaultModel ?? models(for: provider.id).first?.id ?? ""
    let session = NanoChatSession(
      conversation: NanoConversation(providerID: provider.id, model: model), agents: self)
    sessions[session.id] = session
    return session
  }

  /// The live session of a conversation: the one open already, or loaded from disk.
  func session(id: String) -> NanoChatSession? {
    if let session = sessions[id] {
      dropStoredDrivingPrompt(session)
      return session
    }
    guard let conversation = try? store.load(id: id) else { return nil }
    recording?.open(conversation)
    let session = NanoChatSession(conversation: conversation, agents: self)
    dropStoredDrivingPrompt(session)
    sessions[id] = session
    return session
  }

  /// Earlier versions stored the driving rules as the conversation's system prompt, so a send from
  /// the phone carried them: clear them (any other prompt stays).
  private func dropStoredDrivingPrompt(_ session: NanoChatSession) {
    guard let system = session.conversation.system else { return }
    if system == Self.carSystemPrompt || system == Self.drivingRules
      || Self.earlierCarSystemPrompts.contains(system)
    {
      session.setSystem(nil)
    }
  }

  /// The car's prompt as earlier versions stored it, before the name line said where the
  /// date and time are, before it explained the usage line, and before the place line.
  static let earlierCarSystemPrompts = [
    "Your name is Micah (a pun on MICA, the harness). " + drivingRules,
    "Your name is Micah (a pun on MICA, the harness). " + NanoMessage.contextExplanation + " " + drivingRules,
    "Your name is Micah (a pun on MICA, the harness). " + NanoMessage.contextExplanation + " " + usageExplanation
      + " " + drivingRules,
  ]

  /// Writes the conversation (through a temp file and a rename) and updates the list.
  func save(_ conversation: NanoConversation) {
    try? store.save(conversation)
    let summary = named(NanoConversationSummary(conversation))
    summaries.removeAll { $0.id == summary.id }
    summaries.append(summary)
    summaries.sort { $0.lastActivity > $1.lastActivity }
  }

  /// Deletes the conversation from the phone, ending any answer still coming.
  func delete(id: String) {
    sessions[id]?.cancelForDeletion()
    sessions[id] = nil
    try? store.delete(id: id)
    recording?.delete(id: id)
    repos.detach(id)
    if carConversationIDs.remove(id) != nil {
      defaults?.set(carConversationIDs.sorted(), forKey: Self.carConversationsKey)
    }
    summaries.removeAll { $0.id == id }
    audit?.forget(id)
    if names.removeValue(forKey: id) != nil { defaults?.set(names, forKey: Self.namesKey) }
  }

  // MARK: Words

  /// An error in plain words, with what to do about it.
  static func words(for error: NanoError) -> String {
    switch error {
    case .noKey:
      return "No API key is set for this provider. Add one in Settings, under Agents on This iPhone."
    case .keyRefused:
      return "The provider refused the API key. Check it in Settings, under Agents on This iPhone."
    case .contextTooLong:
      return "This conversation is too long for the model. Start a new conversation."
    default:
      return error.userMessage
    }
  }
}
