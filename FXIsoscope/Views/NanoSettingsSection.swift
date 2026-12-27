import NanoChat
import SwiftUI

/// Settings → Nanoagents: the providers the phone's own agents talk to. Each opens its
/// editor; the first added becomes the default. Keys are shown only as saved or not: there
/// is no reveal (arch's `docs/nanoagents-design.md`).
struct NanoSettingsSection: View {
  @Environment(AppState.self) private var state

  var body: some View {
    Section {
      ForEach(state.nano.providers) { provider in
        NavigationLink {
          NanoProviderEditor(providerID: provider.id)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(provider.name).font(.body.weight(.medium))
              if provider.id == state.nano.defaultProvider?.id {
                Text("Default")
                  .font(.caption2.weight(.semibold))
                  .padding(.horizontal, 6)
                  .padding(.vertical, 1)
                  .background(.tint.opacity(0.15), in: Capsule())
                  .foregroundStyle(.tint)
              }
            }
            Text(summary(provider))
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityIdentifier("nano-provider-row")
        .swipeActions {
          Button("Delete", role: .destructive) { state.nano.remove(providerID: provider.id) }
        }
      }
      NavigationLink {
        NanoProviderEditor(providerID: nil)
      } label: {
        Label("Add a Provider", systemImage: "plus.circle")
      }
      .accessibilityIdentifier("nano-add-provider")
      NavigationLink {
        NanoCarSettingsView()
      } label: {
        Label("CarPlay", systemImage: "car")
      }
      .accessibilityIdentifier("nano-carplay-settings")
      NavigationLink {
        WorkingCopySettingsView()
      } label: {
        LabeledContent {
          Text(state.nano.hasWorkingCopyKey ? "key saved" : "no key")
        } label: {
          Label("Working Copy", systemImage: "arrow.triangle.branch")
        }
      }
      .accessibilityIdentifier("nano-working-copy-settings")
    } header: {
      Text("Agents on This iPhone")
    } footer: {
      Text(
        "Agents on this iPhone chat with a provider directly, with no Mac. With a repo attached "
          + "(a Working Copy clone, from the conversation's menu) they read and edit its files, "
          + "and commit, pull and push it through Working Copy. A key is kept in this iPhone's Keychain only: never synced, never shown again. "
          + "Each paired Mac's audit trail gets what they did: the sizes of prompts and answers (never their words), the tools they ran and the push questions.")
    }
  }

  private func summary(_ provider: NanoProvider) -> String {
    let key = !provider.requiresKey ? "no key needed" : state.nano.hasKey(for: provider.id) ? "key saved" : "no key"
    let model = provider.defaultModel.flatMap { $0.isEmpty ? nil : $0 }
    return [provider.kind.title, model, key].compactMap(\.self).joined(separator: " · ")
  }
}

/// A provider's editor: name, base URL, the key (masked; Replace and Delete, no reveal), and
/// Delete. Its kind, whether it needs a key, its model and which provider is the default are in
/// the settings file (`phone_agents.providers` in `settings.toml`, isos-3 step 2): a new one is
/// added as Anthropic's API, with a key, and gets its table there; a rename renames the table.
/// Its model list is fetched as a saved one opens and when it's saved, for the chat's menu.
struct NanoProviderEditor: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss

  /// Nil adds a provider.
  let providerID: String?

  @State private var id = UUID().uuidString
  @State private var name = ""
  @State private var kind = NanoProviderKind.anthropic
  @State private var baseURL = NanoProvider.anthropicBaseURL.absoluteString
  @State private var defaultModel: String?
  @State private var requiresKey = true
  @State private var newKey = ""
  /// The name it was saved under, for renaming its table in the settings file.
  @State private var savedName: String?
  @State private var loaded = false
  /// The Keychain isn't observable: bumped after a change to it, to redraw.
  @State private var keyVersion = 0
  @State private var confirmingDelete = false
  @State private var keyFailed = false

  private var isNew: Bool { providerID == nil }
  private var url: URL? {
    guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil
    else { return nil }
    return url
  }
  private var canSave: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && url != nil
  }
  private var hasKey: Bool {
    _ = keyVersion
    return state.nano.hasKey(for: id)
  }
  private var saved: Bool { state.nano.provider(id) != nil }

  var body: some View {
    Form {
      Section {
        TextField("Name", text: $name)
          .accessibilityIdentifier("nano-provider-name")
        TextField("Base URL", text: $baseURL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .accessibilityIdentifier("nano-provider-url")
      } header: {
        Text("Provider")
      } footer: {
        Text("Its kind, model, and whether it needs a key are in the settings file.")
      }
      if requiresKey {
        Section {
          SecureField(hasKey ? "Type a new key to replace it" : "API key", text: $newKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("nano-provider-key")
          if hasKey {
            Button("Delete Key", role: .destructive) {
              state.nano.deleteKey(for: id)
              keyVersion += 1
            }
            .accessibilityIdentifier("nano-delete-key")
          }
        } header: {
          Text("API Key").textCase(nil)
        } footer: {
          Text(hasKey ? "A key is saved on this iPhone. It is never shown again." : "No key is saved.")
        }
      }
      if state.nano.refreshing.contains(id) || state.nano.modelFailures[id] != nil {
        Section("Models") {
          if state.nano.refreshing.contains(id) {
          HStack {
            Text("Fetching the models…").foregroundStyle(.secondary)
            ProgressView()
          }
          .accessibilityIdentifier("nano-fetching-models")
          }
          if let failure = state.nano.modelFailures[id] {
            Text(failure).font(.footnote).foregroundStyle(.red)
          }
        }
      }
      if saved {
        Section {
          Button("Delete Provider", role: .destructive) { confirmingDelete = true }
            .accessibilityIdentifier("nano-delete-provider")
        } footer: {
          Text("Its conversations stay on this iPhone, but can't be continued.")
        }
      }
    }
    .navigationTitle(isNew ? "Add a Provider" : name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { save() }
          .disabled(!canSave)
          .accessibilityIdentifier("nano-provider-save")
      }
    }
    .confirmationDialog(
      "Delete this provider?", isPresented: $confirmingDelete, titleVisibility: .visible
    ) {
      Button("Delete Provider", role: .destructive) {
        state.nano.remove(providerID: id)
        // Its table goes too, so a provider added later under the name starts clean.
        if let savedName { state.phoneSettings.removeTable(PhoneSettingKey.providersTable + [savedName]) }
        dismiss()
      }
    } message: {
      Text("Its key goes too.")
    }
    .alert("Couldn't Save the Key", isPresented: $keyFailed) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("The provider is saved, but the Keychain refused the key. Type it again to retry.")
    }
    .onAppear(perform: load)
    .task {
      // The list, fresh each time a saved provider's editor opens.
      if let providerID { await state.nano.fetchModelsIfAble(for: providerID) }
    }
  }

  private func load() {
    guard !loaded else { return }
    loaded = true
    guard let providerID, let provider = state.nano.provider(providerID) else { return }
    id = provider.id
    name = provider.name
    savedName = provider.name
    kind = provider.kind
    baseURL = provider.baseURL.absoluteString
    defaultModel = provider.defaultModel
    requiresKey = provider.requiresKey
  }

  private func save() {
    guard let url else { return }
    // The kind, key and model as they are (the settings file's): only the name and address here.
    let current = state.nano.provider(id)
    let provider = NanoProvider(
      id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: current?.kind ?? kind,
      baseURL: url, defaultModel: current?.defaultModel ?? defaultModel,
      requiresKey: current?.requiresKey ?? requiresKey)
    let keyKept = state.nano.save(provider: provider, key: provider.requiresKey ? newKey : nil)
    // Its table in the settings file: renamed with it, or added for a new one.
    if let savedName, savedName != provider.name {
      state.phoneSettings.renameTable(
        PhoneSettingKey.providersTable + [savedName], to: PhoneSettingKey.providersTable + [provider.name])
      let defaultPath = PhoneSettingKey.nanoDefaultProvider.path
      if state.phoneSettings.document[defaultPath]?.string == savedName {
        state.phoneSettings.set(defaultPath, to: .string(provider.name))
      }
    }
    savedName = provider.name
    state.addMissingPhoneSettings()
    keyVersion += 1
    // Its models, with the key just saved: kept by the model, whatever this screen does next.
    let nano = state.nano
    Task { await nano.fetchModelsIfAble(for: provider.id) }
    if keyKept {
      newKey = ""
      dismiss()
    } else {
      keyFailed = true
    }
  }
}

/// Settings → Nanoagents → Working Copy: its URL key, which lets a nanoagent ask Working Copy to
/// commit, pull and push an attached repo. Kept in the Keychain; shown only as saved or not.
struct WorkingCopySettingsView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @State private var key = ""
  @State private var saved = false
  @State private var refused = false

  var body: some View {
    Form {
      Section {
        SecureField(saved ? "Key saved: type to replace it" : "Working Copy's URL key", text: $key)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("working-copy-key")
        Button("Save") {
          refused = !state.nano.setWorkingCopyKey(key)
          if !refused { dismiss() }
        }
        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if saved {
          Button("Remove the Key", role: .destructive) {
            state.nano.setWorkingCopyKey("")
            saved = false
          }
        }
      } footer: {
        Text(
          refused
            ? "The Keychain refused the key: try again."
            : "In Working Copy: Settings → App Integrations → URL Key (x-callback-url). "
              + "With it, an agent on this iPhone with a repo attached can commit, pull and push it: FXIsoscope "
              + "switches to Working Copy and back.")
      }
    }
    .navigationTitle("Working Copy")
    .onAppear { saved = state.nano.workingCopyKey != nil }
  }
}
