import SwiftUI

/// Settings → Settings File: `settings.toml` as text (isos-3 step 2), edited and saved here. A
/// save that doesn't parse is refused with the line and the reason, so a slip never reaches
/// the file; a change made meanwhile (a nanoagent's `phone-setting`, Files) is taken in when
/// nothing is being edited, and said, with a way to take it, when something is.
struct PhoneSettingsEditorScreen: View {
  let settings: PhoneSettings
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""
  /// The file's text the draft began from.
  @State private var base = ""
  @State private var problem: String?
  @State private var loaded = false
  private var controller: SpeakActivityController { .shared }

  private var edited: Bool { draft != settings.text }
  /// The file changed under an edited draft: Save would replace that change.
  private var changedMeanwhile: Bool { edited && draft != base && base != settings.text }

  var body: some View {
    VStack(spacing: 0) {
      TextEditor(text: $draft)
        .font(.footnote.monospaced())
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityIdentifier("settings-file-text")
      if let message = problem ?? settings.problem.map({ "settings.toml doesn't read: \($0)" }) {
        // One text (the icon inline), so it is one static text to VoiceOver and the UI tests.
        Text("\(Image(systemName: "exclamationmark.triangle")) \(message)")
          .font(.footnote)
          .foregroundStyle(.red)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
          .accessibilityIdentifier("settings-file-problem")
      } else if changedMeanwhile {
        HStack {
          Text("\(Image(systemName: "arrow.triangle.2.circlepath")) Changed meanwhile: Save replaces that change.")
            .font(.footnote)
            .foregroundStyle(.orange)
            .accessibilityIdentifier("settings-file-changed")
          Spacer()
          Button("Take It") { take(settings.text) }
            .font(.footnote)
            .accessibilityIdentifier("settings-file-take")
        }
        .padding()
      } else if let failure = controller.failure {
        // The Live Activity is on in the file, but iOS has them off.
        Label(failure, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
      }
    }
    .navigationTitle("settings.toml")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { save() }
          .disabled(!edited)
          .accessibilityIdentifier("settings-file-save")
      }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      take(settings.text)
    }
    .onChange(of: settings.text) { old, new in
      // Changed elsewhere: taken in, unless the user is editing.
      if draft == old { take(new) }
    }
    .onChange(of: draft) { _, _ in problem = nil }
  }

  private func take(_ text: String) {
    draft = text
    base = text
  }

  private func save() {
    do {
      try settings.save(draft)
      problem = nil
      base = draft
      dismiss()
    } catch {
      problem = error.description
    }
  }
}
