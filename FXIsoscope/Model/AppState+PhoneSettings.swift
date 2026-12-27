import AVFAudio
import Foundation
import NanoChat

/// `settings.toml` and the app (isos-3 step 2): the document is written from the values in
/// force the first time, gains a key for each window and provider it doesn't name yet, and its
/// values are carried to where the app has always read them (the defaults, the pairings'
/// notifications, the nanoagents' providers), so the rest of the app is unchanged. A key the
/// document leaves out leaves its setting as it is.
extension AppState {
  /// The settings document: the nanoagents' store, shared with the car scene and the tool.
  var phoneSettings: PhoneSettings { nano.settings }

  /// At launch and on each return to the front: the document made if there is none, read
  /// again, completed, applied, and watched from then on.
  func preparePhoneSettings() {
    let settings = phoneSettings
    settings.onChange = { [weak self] in self?.applyPhoneSettings() }
    if !settings.exists {
      settings.write(phoneSettingsDocument())
    } else {
      settings.reload()
      settings.write(PhoneSettingKey.movingOldTable(in: settings.text))
      addMissingPhoneSettings()
    }
    applyPhoneSettings()
    settings.startWatching()
  }

  /// Adds a key for each shared window and each provider the document doesn't name yet, at
  /// the value in force (a window paired, a provider added, since it was written). Nothing
  /// before the document is first written (`preparePhoneSettings` writes it whole).
  func addMissingPhoneSettings() {
    let settings = phoneSettings
    guard settings.exists, settings.problem == nil else { return }
    let document = settings.document
    var text = settings.text
    let windows = Set(document.keys(in: PhoneSettingKey.notificationsTable))
    for harness in harnesses where !windows.contains(harness.name) {
      text = SettingsTOML.setting(
        PhoneSettingKey.notifications(window: harness.name).path, to: .bool(notificationsOn(harness)), in: text)
    }
    let named = Set(document.subtables(of: PhoneSettingKey.providersTable))
    for provider in nano.providers where !named.contains(provider.name) {
      for (path, value) in Self.providerValues(provider) {
        text = SettingsTOML.setting(path, to: value, in: text)
      }
    }
    if document[PhoneSettingKey.nanoDefaultProvider.path] == nil, let provider = nano.defaultProvider {
      text = SettingsTOML.setting(PhoneSettingKey.nanoDefaultProvider.path, to: .string(provider.name), in: text)
    }
    settings.write(text)
  }

  /// Carries the document's values to the app.
  func applyPhoneSettings() {
    let document = phoneSettings.document
    applyLiveActivity(document)
    if let raw = document[PhoneSettingKey.nanoNotify.path]?.string,
      let setting = NanoNotificationSetting(rawValue: raw),
      defaults.string(forKey: NanoNotificationSetting.key) != setting.rawValue
    {
      defaults.set(setting.rawValue, forKey: NanoNotificationSetting.key)
    }
    // The demo's windows are pretend: their switches are never sent anywhere.
    if !isDemo {
      for harness in harnesses {
        if let on = document[PhoneSettingKey.notifications(window: harness.name).path]?.bool,
          on != notificationsOn(harness)
        {
          setNotifications(on, for: harness)
        }
      }
    }
    applyProviders(document)
    if let voice = document[PhoneSettingKey.carVoice.path]?.string {
      var car = CarSpeechSettings.load(defaults)
      let id = Self.voiceID(named: voice)
      if id != car.voiceID, id != nil || voice.lowercased() == PhoneSettingKey.automaticVoice {
        car.voiceID = id
        car.save(to: defaults)
      }
    }
  }

  private func applyLiveActivity(_ document: SettingsTOML.Document) {
    func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    let wasOn = bool(SpeakActivitySettings.onKey, true)
    let showedName = bool(SpeakActivitySettings.showNameKey, true)
    let pairs: [(PhoneSettingKey, String)] = [
      (.liveActivityOn, SpeakActivitySettings.onKey), (.liveActivityShowName, SpeakActivitySettings.showNameKey),
    ]
    for (key, defaultsKey) in pairs {
      if let value = document[key.path]?.bool, defaults.object(forKey: defaultsKey) as? Bool != value {
        defaults.set(value, forKey: defaultsKey)
      }
    }
    // As the switches did: off ends the activity at once, on starts it; the name redraws it.
    let isOn = bool(SpeakActivitySettings.onKey, true)
    if isOn != wasOn {
      Task { if isOn { await SpeakActivityController.shared.cameToFront(self) } else { await SpeakActivityController.shared.turnedOff() } }
    } else if bool(SpeakActivitySettings.showNameKey, true) != showedName {
      Task { await SpeakActivityController.shared.refresh() }
    }
  }

  private func applyProviders(_ document: SettingsTOML.Document) {
    for provider in nano.providers {
      var changed = provider
      func value(_ field: PhoneSettingKey.ProviderField) -> SettingsTOML.Value? {
        document[PhoneSettingKey.provider(name: provider.name, field: field).path]
      }
      if let raw = value(.kind)?.string, let kind = NanoProviderKind(rawValue: raw), kind != provider.kind {
        changed.kind = kind
        // The address follows the kind, unless it was set by hand (as the editor did).
        if provider.baseURL == NanoProvider.defaultBaseURL(for: provider.kind) {
          changed.baseURL = NanoProvider.defaultBaseURL(for: kind)
        }
      }
      if let needsKey = value(.needsKey)?.bool { changed.requiresKey = needsKey }
      if let model = value(.model)?.string {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.defaultModel = trimmed.isEmpty ? nil : trimmed
      }
      if changed != provider { nano.save(provider: changed) }
    }
    if let name = document[PhoneSettingKey.nanoDefaultProvider.path]?.string,
      let provider = nano.providers.first(where: { $0.name == name }), provider.id != nano.defaultProvider?.id
    {
      nano.setDefaultProvider(provider.id)
    }
  }

  // MARK: The first document

  /// The document as first written: every key at the value in force, each with what it means.
  func phoneSettingsDocument() -> String {
    var lines = [
      "# FXIsoscope's settings on this iPhone. Edit and save: the app reads them at once.",
      "# An agent on this iPhone can set them too (its phone-setting tool). Keys, pairing and permissions",
      "# stay in Settings. A key left out leaves its setting as it is.",
    ]
    func section(_ table: [String], _ entries: [(PhoneSettingKey, SettingsTOML.Value)]) {
      lines += ["", "[\(SettingsTOML.keyText(table))]"]
      for (key, value) in entries {
        lines.append("# \(key.meaning)")
        lines.append("\(SettingsTOML.keyText([key.path.last!])) = \(SettingsTOML.valueText(value))")
      }
    }
    func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    section(
      PhoneSettingKey.liveActivityTable,
      [
        (.liveActivityOn, .bool(bool(SpeakActivitySettings.onKey, true))),
        (.liveActivityShowName, .bool(bool(SpeakActivitySettings.showNameKey, true))),
      ])
    lines += [
      "", "[\(SettingsTOML.keyText(PhoneSettingKey.notificationsTable))]",
      "# Each shared window, by its name: \(PhoneSettingKey.notifications(window: "").meaning)",
    ]
    for harness in harnesses {
      lines.append("\(SettingsTOML.keyText([harness.name])) = \(SettingsTOML.valueText(.bool(notificationsOn(harness))))")
    }
    let notify =
      defaults.string(forKey: NanoNotificationSetting.key).flatMap(NanoNotificationSetting.init(rawValue:))
      ?? NanoNotificationSetting.fallback
    var nanoEntries: [(PhoneSettingKey, SettingsTOML.Value)] = [(.nanoNotify, .string(notify.rawValue))]
    if let provider = nano.defaultProvider { nanoEntries.append((.nanoDefaultProvider, .string(provider.name))) }
    section(PhoneSettingKey.nanoTable, nanoEntries)
    for provider in nano.providers {
      lines += ["", "[\(SettingsTOML.keyText(PhoneSettingKey.providersTable + [provider.name]))]"]
      for (path, value) in Self.providerValues(provider) {
        lines.append("\(SettingsTOML.keyText([path.last!])) = \(SettingsTOML.valueText(value))")
      }
    }
    let voice = CarSpeechSettings.load(defaults).voiceID.flatMap { AVSpeechSynthesisVoice(identifier: $0)?.name }
    section(PhoneSettingKey.carTable, [(.carVoice, .string(voice ?? PhoneSettingKey.automaticVoice))])
    return lines.joined(separator: "\n") + "\n"
  }

  /// A provider's keys and values, as the document holds them.
  static func providerValues(_ provider: NanoProvider) -> [([String], SettingsTOML.Value)] {
    var values: [([String], SettingsTOML.Value)] = [
      (PhoneSettingKey.provider(name: provider.name, field: .kind).path, .string(provider.kind.rawValue)),
      (PhoneSettingKey.provider(name: provider.name, field: .needsKey).path, .bool(provider.requiresKey)),
    ]
    if let model = provider.defaultModel {
      values.append((PhoneSettingKey.provider(name: provider.name, field: .model).path, .string(model)))
    }
    return values
  }

  /// A voice's identifier by its name or identifier (any case), the phone's language first;
  /// nil for `automatic` or a voice this phone doesn't have.
  static func voiceID(named name: String) -> String? {
    let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard wanted.lowercased() != PhoneSettingKey.automaticVoice else { return nil }
    let voices = CarSpeechSettings.availableVoices() + AVSpeechSynthesisVoice.speechVoices()
    return voices.first { $0.identifier == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?
      .identifier
  }
}
