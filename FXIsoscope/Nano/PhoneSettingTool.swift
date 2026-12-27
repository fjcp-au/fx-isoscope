import Foundation
import NanoChat

/// The phone agent's `phone-setting` tool (isos-3 step 2; hyphened as MICA's tools are, 112411): reads or sets one key of the phone's
/// `settings.toml`, which `AppState` applies as the file changes. Keys, pairing and the OS's
/// permissions are never in the file, so never in reach of the tool.
@MainActor
enum PhoneSettingTool {
  static let name = "phone-setting"

  static let spec = NanoToolSpec(
    name: name,
    description:
      "Read or change one of FXIsoscope's settings on this iPhone (its settings.toml). Give the key as a dotted path, "
      + "quoting a part with spaces, e.g. notifications.\"fx-agents · arch\"; give a value to set it, none to read it. "
      + "A window or provider key must already be in the file (read the key's table first: a key naming a table, "
      + "e.g. notifications, lists its keys). The keys:\n" + PhoneSettingKey.catalogue,
    schema: [
      "type": "object",
      "properties": [
        "key": ["type": "string", "description": "The setting's dotted path, e.g. live_activity.on."],
        "value": [
          "type": "string",
          "description": "The new value: true or false, or the text the key takes. Leave out to read the setting.",
        ],
      ],
      "required": ["key"],
    ])

  /// The call's answer: the value read or set, or why not (an error).
  static func run(_ input: [String: Any], settings: PhoneSettings, agents: NanoAgents) -> (
    text: String, isError: Bool
  ) {
    guard let raw = input["key"] as? String, let path = try? SettingsTOML.parseKey(raw), !path.isEmpty else {
      return ("The key isn't a dotted path, e.g. live_activity.on.", true)
    }
    if let problem = settings.problem {
      return ("settings.toml doesn't read (\(problem)): it needs fixing in Settings first.", true)
    }
    let document = settings.document
    let value = (input["value"] as? String) ?? (input["value"] as? Bool).map { $0 ? "true" : "false" }
    guard let value else {
      if let current = document[path] { return ("\(SettingsTOML.keyText(path)) = \(SettingsTOML.valueText(current))", false) }
      let keys = document.keys(in: path) + document.subtables(of: path).map { "[\($0)]" }
      if !keys.isEmpty { return ("\(SettingsTOML.keyText(path)) holds: " + keys.joined(separator: ", "), false) }
      return ("\(SettingsTOML.keyText(path)) isn't set.", PhoneSettingKey(path: path) == nil)
    }
    guard let key = PhoneSettingKey(path: path) else {
      return ("There is no setting \(SettingsTOML.keyText(path)). The keys:\n" + PhoneSettingKey.catalogue, true)
    }
    switch key {
    case .notifications(let window) where !document.keys(in: PhoneSettingKey.notificationsTable).contains(window):
      return ("There is no shared window named \(window) in settings.toml.", true)
    case .provider(let name, _) where !document.subtables(of: PhoneSettingKey.providersTable).contains(name):
      return ("There is no provider named \(name) in settings.toml: providers are added in Settings.", true)
    default: break
    }
    switch key.value(from: value) {
    case .failure(let problem):
      return (problem.reason, true)
    case .success(let parsed):
      if key == .nanoDefaultProvider, let name = parsed.string, !agents.providers.contains(where: { $0.name == name }) {
        return ("There is no provider named \(name).", true)
      }
      if key == .carVoice, let name = parsed.string, name.lowercased() != PhoneSettingKey.automaticVoice,
        AppState.voiceID(named: name) == nil
      {
        return ("This iPhone has no voice named \(name).", true)
      }
      settings.set(path, to: parsed)
      var answer = "Set \(SettingsTOML.keyText(path)) = \(SettingsTOML.valueText(parsed))."
      if case .provider(let name, .model) = key, let provider = agents.providers.first(where: { $0.name == name }),
        let id = parsed.string, !agents.models(for: provider.id).isEmpty,
        !agents.models(for: provider.id).contains(where: { $0.id == id })
      {
        answer += " (\(id) isn't in the provider's model list as last fetched.)"
      }
      return (answer, false)
    }
  }
}
