import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// `settings.toml` (isos-3 step 2): reading and writing the TOML the file holds, the keys, the
/// document the app writes and applies, and the nanoagent's `phone-setting` tool.
@MainActor
struct PhoneSettingsTests {
  let defaults = UserDefaults(suiteName: "fx-tests-\(UUID().uuidString)")!

  private func makeState() -> AppState {
    AppState(defaults: defaults, tokens: MemoryTokens(), harnessSession: FakeHarness().session, demo: nil)
  }

  private func provider(_ name: String = "Anthropic", model: String? = nil) -> NanoProvider {
    NanoProvider(
      id: UUID().uuidString, name: name, kind: .anthropic, baseURL: NanoProvider.anthropicBaseURL,
      defaultModel: model)
  }

  // MARK: The TOML

  @Test func theTOMLReadsTablesQuotedKeysAndComments() throws {
    let document = try SettingsTOML.parse(
      """
      # a comment
      [live_activity]
      on = true   # trailing
      stop_sends = false

      [notifications]
      "fx-agents · arch" = false

      [nanoagents.providers."Open Router"]
      kind = "openai-compatible"
      """)
    #expect(document[["live_activity", "on"]] == .bool(true))
    #expect(document[["notifications", "fx-agents · arch"]] == .bool(false))
    #expect(document.keys(in: ["live_activity"]) == ["on", "stop_sends"])
    #expect(document.subtables(of: ["nanoagents", "providers"]) == ["Open Router"])
    #expect(document[["nanoagents", "providers", "Open Router", "kind"]] == .string("openai-compatible"))
  }

  @Test func aBrokenLineIsRefusedWithItsNumber() {
    #expect(throws: SettingsTOML.Failure.self) { try SettingsTOML.parse("[a]\nb = true\nthis is not toml") }
    do {
      _ = try SettingsTOML.parse("[a]\nb = true\nthis is not toml")
    } catch {
      #expect(error.line == 3)
      #expect(error.description.hasPrefix("Line 3"))
    }
  }

  @Test func settingAValueKeepsTheRestOfTheText() throws {
    let text = "# mine\n[live_activity]\n# what on means\non = true\n"
    let changed = SettingsTOML.setting(["live_activity", "on"], to: .bool(false), in: text)
    #expect(changed.contains("# mine"))
    #expect(changed.contains("# what on means"))
    #expect(try SettingsTOML.parse(changed)[["live_activity", "on"]] == .bool(false))
    let added = SettingsTOML.setting(["carplay", "voice"], to: .string("Karen"), in: changed)
    #expect(try SettingsTOML.parse(added)[["carplay", "voice"]] == .string("Karen"))
    #expect(try SettingsTOML.parse(added)[["live_activity", "on"]] == .bool(false))
  }

  @Test func aTableIsRenamedWithItsKeys() throws {
    let text = "[nanoagents.providers.Old]\nkind = \"anthropic\"\n"
    let renamed = SettingsTOML.renamingTable(
      ["nanoagents", "providers", "Old"], to: ["nanoagents", "providers", "New one"], in: text)
    let document = try SettingsTOML.parse(renamed)
    #expect(document.subtables(of: ["nanoagents", "providers"]) == ["New one"])
    #expect(document[["nanoagents", "providers", "New one", "kind"]] == .string("anthropic"))
  }

  /// 112411: the old `[nanoagents]` table becomes `[phone_agents]`, headers, the tables under
  /// it and dotted keys at the top alike, comments and values kept; a file with the new table
  /// already is left alone.
  @Test func theOldNanoagentsTableBecomesPhoneAgents() throws {
    let text = """
      [nanoagents]
      default_provider = "A"

      [nanoagents.providers."Open Router"]
      kind = "anthropic"

      [carplay]
      voice = "automatic"

      """
    let moved = PhoneSettingKey.movingOldTable(in: text)
    let document = try SettingsTOML.parse(moved)
    #expect(document[PhoneSettingKey.nanoDefaultProvider.path] == .string("A"))
    #expect(document[PhoneSettingKey.provider(name: "Open Router", field: .kind).path] == .string("anthropic"))
    #expect(document[PhoneSettingKey.carVoice.path] == .string("automatic"))
    #expect(!moved.contains("nanoagents"))
    let dotted = "nanoagents.notify = \"off\" # quiet\nnanoagents.providers.X.model = \"m\"\n"
    let movedDotted = PhoneSettingKey.movingOldTable(in: dotted)
    #expect(movedDotted == "phone_agents.notify = \"off\" # quiet\nphone_agents.providers.X.model = \"m\"\n")
    #expect(try SettingsTOML.parse(movedDotted)[PhoneSettingKey.nanoNotify.path] == .string("off"))
    let both = "[phone_agents]\nnotify = \"all\"\n\n[nanoagents]\nnotify = \"off\"\n"
    #expect(PhoneSettingKey.movingOldTable(in: both) == both)
    #expect(PhoneSettingKey.movingOldTable(in: "[nanoagents\n") == "[nanoagents\n", "a file that doesn't parse")
  }

  @Test func anOldSettingsFileIsMovedAtLaunch() {
    let state = makeState()
    state.phoneSettings.write("[nanoagents]\nnotify = \"off\"\n")
    state.preparePhoneSettings()
    #expect(state.phoneSettings.document[PhoneSettingKey.nanoNotify.path] == .string("off"))
    #expect(!state.phoneSettings.text.contains("[nanoagents]"))
  }

  @Test func aDottedKeyIsSetWhereItIs() throws {
    let text = "notifications.\"Mac Studio\" = true\n\n[nanoagents]\nproviders.X.model = \"a\"\n"
    let once = SettingsTOML.setting(["notifications", "Mac Studio"], to: .bool(false), in: text)
    let twice = SettingsTOML.setting(["nanoagents", "providers", "X", "model"], to: .string("b"), in: once)
    let added = SettingsTOML.setting(["notifications", "fx-home"], to: .bool(true), in: twice)
    let document = try SettingsTOML.parse(added)
    #expect(document[["notifications", "Mac Studio"]] == .bool(false))
    #expect(document[["nanoagents", "providers", "X", "model"]] == .string("b"))
    #expect(document[["notifications", "fx-home"]] == .bool(true))
    #expect(!added.contains("[notifications]"), "the dotted keys' table gains no header")
  }

  @Test func aHeaderForADottedKeysTableIsRefused() {
    #expect(throws: SettingsTOML.Failure.self) { try SettingsTOML.parse("a.b = 1\n[a]\nc = 2\n") }
    #expect(throws: SettingsTOML.Failure.self) { try SettingsTOML.parse("[a.b]\nc = 1\n[a]\nb.d = 2\n") }
  }

  @Test func aFloatMayHaveAnExponent() throws {
    #expect(try SettingsTOML.parse("x = 1e3\ny = 2.5E-1\n")[["x"]] == .double(1000))
    #expect(throws: SettingsTOML.Failure.self) { try SettingsTOML.parse("x = inf\n") }
  }

  @Test func aTableIsRemovedWithTheTablesUnderIt() throws {
    let text = "[a]\nx = 1\n\n# the old one\n[p.Old]\nkind = \"k\"\n[p.Old.more]\ny = 2\n\n[b]\nz = 3\n"
    let removed = SettingsTOML.removingTable(["p", "Old"], in: text)
    let document = try SettingsTOML.parse(removed)
    #expect(document.subtables(of: ["p"]).isEmpty)
    #expect(document[["a", "x"]] == .int(1))
    #expect(document[["b", "z"]] == .int(3))
    #expect(!removed.contains("the old one"))
  }

  @Test func aRenameOntoAStaleTableReplacesIt() throws {
    let settings = PhoneSettings(url: nil)
    settings.write("[p.Stale]\nkind = \"old\"\n\n[p.Mine]\nkind = \"new\"\n")
    settings.renameTable(["p", "Mine"], to: ["p", "Stale"])
    #expect(settings.problem == nil)
    #expect(settings.document[["p", "Stale", "kind"]] == .string("new"))
  }

  @Test func aBrokenSaveIsRefusedAndLeavesTheText() throws {
    let settings = PhoneSettings(url: nil)
    settings.write("[a]\nb = true\n")
    let before = settings.text
    #expect(throws: SettingsTOML.Failure.self) { try settings.save(before + "this is not toml\n") }
    #expect(settings.text == before)
    #expect(settings.document[["a", "b"]] == .bool(true))
  }

  @Test func aKeyPathIsReadAsTyped() throws {
    #expect(try SettingsTOML.parseKey("notifications.\"fx-agents · arch\"") == ["notifications", "fx-agents · arch"])
    #expect(SettingsTOML.keyText(["notifications", "fx-agents · arch"]) == "notifications.\"fx-agents · arch\"")
  }

  // MARK: The keys

  @Test func eachKeyIsFoundByItsPath() {
    let keys: [PhoneSettingKey] = [
      .liveActivityOn, .liveActivityShowName, .nanoNotify, .nanoDefaultProvider, .carVoice,
      .notifications(window: "fx-home"), .provider(name: "Open Router", field: .needsKey),
    ]
    for key in keys { #expect(PhoneSettingKey(path: key.path) == key) }
    #expect(PhoneSettingKey(path: ["live_activity", "colour"]) == nil)
    // Gone with the Live Activity's own listening (arch backlog 20261127100936): an old
    // file's line is left alone.
    #expect(PhoneSettingKey(path: ["live_activity", "stop_sends"]) == nil)
    #expect(PhoneSettingKey.liveActivityOn.value(from: "off") == .success(.bool(false)))
    #expect((try? PhoneSettingKey.liveActivityOn.value(from: "maybe").get()) == nil)
  }

  // MARK: The app's document

  @Test func theFirstDocumentHoldsTheValuesInForce() throws {
    defaults.set(false, forKey: SpeakActivitySettings.showNameKey)
    defaults.set(NanoNotificationSetting.off.rawValue, forKey: NanoNotificationSetting.key)
    let state = makeState()
    state.nano.save(provider: provider(model: "claude-demo-large"))
    state.preparePhoneSettings()
    let document = state.phoneSettings.document
    #expect(state.phoneSettings.problem == nil)
    #expect(document[PhoneSettingKey.liveActivityShowName.path] == .bool(false))
    #expect(document[PhoneSettingKey.liveActivityOn.path] == .bool(true))
    #expect(document[PhoneSettingKey.nanoNotify.path] == .string("off"))
    #expect(document[PhoneSettingKey.nanoDefaultProvider.path] == .string("Anthropic"))
    #expect(document[PhoneSettingKey.provider(name: "Anthropic", field: .model).path] == .string("claude-demo-large"))
    #expect(document[PhoneSettingKey.carVoice.path] == .string(PhoneSettingKey.automaticVoice))
    #expect(state.phoneSettings.text.contains("# "), "each key says what it means")
  }

  @Test func anEditedDocumentIsApplied() throws {
    let state = makeState()
    let anthropic = provider()
    state.nano.save(provider: anthropic)
    state.nano.save(provider: provider("Local"))
    state.preparePhoneSettings()
    let settings = state.phoneSettings
    settings.set(PhoneSettingKey.liveActivityShowName.path, to: .bool(false))
    settings.set(PhoneSettingKey.nanoNotify.path, to: .string("background"))
    settings.set(PhoneSettingKey.provider(name: "Local", field: .kind).path, to: .string("openai-compatible"))
    settings.set(PhoneSettingKey.provider(name: "Local", field: .needsKey).path, to: .bool(false))
    settings.set(PhoneSettingKey.provider(name: "Anthropic", field: .model).path, to: .string("claude-x"))
    settings.set(PhoneSettingKey.nanoDefaultProvider.path, to: .string("Local"))
    #expect(defaults.object(forKey: SpeakActivitySettings.showNameKey) as? Bool == false)
    #expect(defaults.string(forKey: NanoNotificationSetting.key) == "background")
    let local = try #require(state.nano.providers.first { $0.name == "Local" })
    #expect(local.kind == .openAICompatible)
    #expect(local.baseURL == NanoProvider.defaultBaseURL(for: .openAICompatible), "the address follows the kind")
    #expect(!local.requiresKey)
    #expect(state.nano.provider(anthropic.id)?.defaultModel == "claude-x")
    #expect(state.nano.defaultProvider?.id == local.id)
  }

  @Test func aProviderAddedLaterGetsItsTable() {
    let state = makeState()
    state.preparePhoneSettings()
    state.nano.save(provider: provider("Later"))
    state.addMissingPhoneSettings()
    #expect(state.phoneSettings.document.subtables(of: PhoneSettingKey.providersTable) == ["Later"])
  }

  // MARK: The tool

  @Test func theToolReadsSetsAndRefuses() {
    let state = makeState()
    state.nano.save(provider: provider())
    state.preparePhoneSettings()
    let settings = state.phoneSettings
    func run(_ input: [String: Any]) -> (text: String, isError: Bool) {
      PhoneSettingTool.run(input, settings: settings, agents: state.nano)
    }
    let read = run(["key": "live_activity.show_name"])
    #expect(read.text == "live_activity.show_name = true")
    #expect(!read.isError)
    #expect(run(["key": "live_activity.show_name", "value": "false"]).isError == false)
    #expect(
      defaults.object(forKey: SpeakActivitySettings.showNameKey) as? Bool == false, "applied as the file changed")
    #expect(run(["key": "live_activity"]).text.contains("show_name"))
    #expect(run(["key": "live_activity.stop_sends", "value": "true"]).isError, "gone")
    #expect(run(["key": "live_activity.colour", "value": "red"]).isError)
    #expect(run(["key": "phone_agents.notify", "value": "sometimes"]).isError)
    #expect(run(["key": "notifications.\"no such window\"", "value": "false"]).isError)
    #expect(run(["key": "phone_agents.providers.Nobody.model", "value": "x"]).isError)
    #expect(run(["key": "phone_agents.default_provider", "value": "Nobody"]).isError)
    #expect(run(["key": "nanoagents.providers.Anthropic.model", "value": "claude-y"]).isError, "the old name")
    #expect(run(["key": "phone_agents.providers.Anthropic.model", "value": "claude-y"]).isError == false)
    #expect(state.nano.defaultProvider?.defaultModel == "claude-y")
  }

  @Test func theToolIsOfferedToARepoChat() {
    #expect(PhoneSettingTool.spec.name == "phone-setting")
    #expect(PhoneSettingTool.spec.description.contains("live_activity.on"))
  }
}
