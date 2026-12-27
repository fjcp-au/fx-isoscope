import Foundation
import Observation

/// The phone's own preferences as one document, `settings.toml` in the app's container (isos-3
/// step 2, the GUI audit of item 20261124061358): what Settings' switches and pickers held, so
/// an agent can set them (the nanoagent's `phone-setting` tool) and the user can edit them (the
/// Settings File row), as ⌘, opens the Mac's config. Read at launch, and again whenever the
/// file changes (`startWatching`) or the app comes to the front; `AppState.applyPhoneSettings`
/// carries the values to where the app reads them. Pairing, OS permissions, keys, the logs and
/// About stay in Settings.
@MainActor
@Observable
final class PhoneSettings {
  /// Where the document lives; nil keeps it in memory only (unit tests).
  let url: URL?
  /// The document's text as last read or written.
  private(set) var text: String = ""
  /// Why the text couldn't be read, when it couldn't; the values last read stay in force.
  private(set) var problem: String?
  /// The values last read.
  private(set) var document = SettingsTOML.Document()
  /// Called after the text changes (a write here, or the file changed on disk).
  @ObservationIgnored var onChange: (@MainActor () -> Void)?
  @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?

  init(url: URL?) {
    self.url = url
    reload()
  }

  /// The app's: `settings.toml` in Application Support.
  static var containerURL: URL {
    let base =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("settings.toml")
  }

  /// The demo's: a fresh file in the temporary directory, so the editor has something to open.
  static func demo() -> PhoneSettings {
    PhoneSettings(
      url: FileManager.default.temporaryDirectory
        .appendingPathComponent("fx-isoscope-settings-demo-\(UUID().uuidString).toml"))
  }

  var exists: Bool {
    guard let url else { return !text.isEmpty }
    return FileManager.default.fileExists(atPath: url.path)
  }

  /// Reads the file again. True when its text changed.
  @discardableResult
  func reload() -> Bool {
    guard let url else { return false }
    let read = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    guard read != text else { return false }
    take(read)
    return true
  }

  /// Replaces the whole document (the editor's Save): refused, with the reason, when it
  /// doesn't parse, so a typing slip never reaches the file.
  func save(_ newText: String) throws(SettingsTOML.Failure) {
    _ = try SettingsTOML.parse(newText)
    write(newText)
  }

  /// Sets one value, keeping the rest of the text as it is.
  func set(_ path: [String], to value: SettingsTOML.Value) {
    write(SettingsTOML.setting(path, to: value, in: text))
  }

  /// Renames a table (a provider renamed in Settings). A table already at `new` (a deleted
  /// provider's, left by a hand edit) goes first, so the header is never there twice.
  func renameTable(_ old: [String], to new: [String]) {
    guard old != new else { return }
    let cleared = SettingsTOML.removingTable(new, in: text)
    write(SettingsTOML.renamingTable(old, to: new, in: cleared))
  }

  /// Removes a table and the tables under it (a provider deleted in Settings).
  func removeTable(_ path: [String]) {
    write(SettingsTOML.removingTable(path, in: text))
  }

  /// Writes `newText` (when it differs) and tells `onChange`.
  func write(_ newText: String) {
    guard newText != text || !exists else { return }
    if let url {
      try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? newText.write(to: url, atomically: true, encoding: .utf8)
    }
    take(newText)
    onChange?()
  }

  private func take(_ newText: String) {
    text = newText
    do {
      document = try SettingsTOML.parse(newText)
      problem = nil
    } catch {
      problem = error.description
    }
  }

  // MARK: Watching

  /// Watches the file's folder (a save replaces the file, so its own descriptor would go
  /// stale), and reads the file again on each change; `onChange` hears of a real change.
  func startWatching() {
    guard watcher == nil, let url else { return }
    let folder = url.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let descriptor = open(folder.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.reload() else { return }
        self.onChange?()
      }
    }
    source.setCancelHandler { close(descriptor) }
    source.resume()
    watcher = source
  }

  func stopWatching() {
    watcher?.cancel()
    watcher = nil
  }
}

/// The keys `settings.toml` holds: each one's path, type, meaning and default, for the
/// document's comments, the `phone-setting` tool's description and its checks.
enum PhoneSettingKey: Equatable {
  case liveActivityOn
  case liveActivityShowName
  case nanoNotify
  case nanoDefaultProvider
  case carVoice
  /// A shared window's notifications, by the window's name.
  case notifications(window: String)
  /// A nanoagent provider's field, by the provider's name.
  case provider(name: String, field: ProviderField)

  enum ProviderField: String, CaseIterable {
    case kind
    case needsKey = "needs_key"
    case model
  }

  static let liveActivityTable = ["live_activity"]
  static let notificationsTable = ["notifications"]
  static let nanoTable = ["phone_agents"]
  static let providersTable = ["phone_agents", "providers"]
  /// The agents' table before 112411 (phone agents as microagents): read for one release,
  /// by `movingOldTable`, then dropped.
  static let oldNanoTable = ["nanoagents"]
  static let carTable = ["carplay"]

  /// The voice's "no choice": the phone's own voice for its language.
  static let automaticVoice = "automatic"

  var path: [String] {
    switch self {
    case .liveActivityOn: Self.liveActivityTable + ["on"]
    case .liveActivityShowName: Self.liveActivityTable + ["show_name"]
    case .nanoNotify: Self.nanoTable + ["notify"]
    case .nanoDefaultProvider: Self.nanoTable + ["default_provider"]
    case .carVoice: Self.carTable + ["voice"]
    case .notifications(let window): Self.notificationsTable + [window]
    case .provider(let name, let field): Self.providersTable + [name, field.rawValue]
    }
  }

  /// The key a path names, if any.
  init?(path: [String]) {
    let fixed: [PhoneSettingKey] = [
      .liveActivityOn, .liveActivityShowName, .nanoNotify, .nanoDefaultProvider, .carVoice,
    ]
    if let key = fixed.first(where: { $0.path == path }) {
      self = key
    } else if path.count == 2, path[0] == Self.notificationsTable[0] {
      self = .notifications(window: path[1])
    } else if path.count == 4, Array(path.prefix(2)) == Self.providersTable,
      let field = ProviderField(rawValue: path[3])
    {
      self = .provider(name: path[2], field: field)
    } else {
      return nil
    }
  }

  var isBool: Bool {
    switch self {
    case .liveActivityOn, .liveActivityShowName, .notifications: true
    case .provider(_, let field): field == .needsKey
    default: false
    }
  }

  /// The values a string key takes, when it has a fixed set.
  var choices: [String]? {
    switch self {
    case .nanoNotify: NanoNotificationSetting.allCases.map(\.rawValue)
    case .provider(_, .kind): ["anthropic", "openai-compatible"]
    default: nil
    }
  }

  /// What the key means, for the document's comments and the tool's description.
  var meaning: String {
    switch self {
    case .liveActivityOn:
      "the \"Speak to …\" Live Activity on the Lock Screen and in the Dynamic Island (iPhone only); true by default"
    case .liveActivityShowName: "the Live Activity shows the conversation's name when locked; true by default"
    case .nanoNotify:
      "which finished answers from agents on this iPhone notify: all (as soon as one finishes while FXIsoscope isn't in front), "
        + "background (only once FXIsoscope has been away a few seconds, so a trip to Working Copy doesn't), or off; all by default"
    case .nanoDefaultProvider: "the provider a new agent on this iPhone starts with, by its name"
    case .carVoice:
      "the voice the car reads answers in, by its name (e.g. Karen), or automatic for the phone's own voice"
    case .notifications: "whether this shared window's agents notify the phone (approvals and questions); true by default"
    case .provider(_, .kind): "the provider's API: anthropic or openai-compatible"
    case .provider(_, .needsKey): "whether the provider needs an API key (typed in Settings, never here)"
    case .provider(_, .model): "the model a new conversation with this provider starts with (any model id)"
    }
  }

  /// The tool's description of every key, one per line.
  static var catalogue: String {
    let lines: [(String, String)] = [
      ("live_activity.on", PhoneSettingKey.liveActivityOn.meaning),
      ("live_activity.show_name", PhoneSettingKey.liveActivityShowName.meaning),
      ("notifications.\"<window name>\"", PhoneSettingKey.notifications(window: "").meaning),
      ("phone_agents.notify", PhoneSettingKey.nanoNotify.meaning),
      ("phone_agents.default_provider", PhoneSettingKey.nanoDefaultProvider.meaning),
      ("phone_agents.providers.\"<provider name>\".kind", PhoneSettingKey.provider(name: "", field: .kind).meaning),
      (
        "phone_agents.providers.\"<provider name>\".needs_key",
        PhoneSettingKey.provider(name: "", field: .needsKey).meaning
      ),
      ("phone_agents.providers.\"<provider name>\".model", PhoneSettingKey.provider(name: "", field: .model).meaning),
      ("carplay.voice", PhoneSettingKey.carVoice.meaning),
    ]
    return lines.map { "- \($0.0): \($0.1)" }.joined(separator: "\n")
  }

  /// `text` with the old `[nanoagents]` table (and its dotted keys) renamed `[phone_agents]`,
  /// when it has the old one and not the new; else `text` as it is (it doesn't parse, say).
  static func movingOldTable(in text: String) -> String {
    guard let document = try? SettingsTOML.parse(text) else { return text }
    func has(_ table: [String]) -> Bool {
      document.tables.contains { $0.starts(with: table) } || document.order.contains { $0.starts(with: table) }
    }
    guard has(oldNanoTable), !has(nanoTable) else { return text }
    return SettingsTOML.renamingTable(oldNanoTable, to: nanoTable, in: text)
  }

  /// `raw` (as the tool or a person gives it) as this key's value, or why not.
  func value(from raw: String) -> Result<SettingsTOML.Value, PhoneSettingProblem> {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if isBool {
      switch trimmed.lowercased() {
      case "true", "on", "yes": return .success(.bool(true))
      case "false", "off", "no": return .success(.bool(false))
      default: return .failure(PhoneSettingProblem("\(SettingsTOML.keyText(path)) is true or false"))
      }
    }
    if let choices, !choices.contains(trimmed.lowercased()) {
      return .failure(
        PhoneSettingProblem("\(SettingsTOML.keyText(path)) is one of: \(choices.joined(separator: ", "))"))
    }
    guard !trimmed.isEmpty else { return .failure(PhoneSettingProblem("a value is needed")) }
    return .success(.string(choices == nil ? trimmed : trimmed.lowercased()))
  }
}

/// Why a setting was refused, in words for the model or the screen.
struct PhoneSettingProblem: Error, Equatable {
  var reason: String
  init(_ reason: String) { self.reason = reason }
}
