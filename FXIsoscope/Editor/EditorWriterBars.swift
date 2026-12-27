import EditorCore
import MicroProtocol
import SwiftUI

/// What the phone says about the file's saving, in the header's quiet status.
///
/// The document's own status (`EditorPresentation.status`: Edited and Saved with autosave's
/// marks, Not saved after a failed save, Merging, Read only) with one more case: the phone
/// writes through a link that can drop. With the connection down and steps waiting for the
/// Mac, the edit is not on the Mac, so it says "Not saved", never a "Saved" the phone can't know.
enum PhoneEditorStatus {
  /// The status words for `document`, given whether the connection to the Mac is `online`.
  @MainActor
  static func text(_ document: EditorDocument, online: Bool) -> String {
    if document.isWriter, document.hasText, !online, !document.unconfirmed.isEmpty {
      return "Not saved"
    }
    return EditorPresentation.status(document)
  }

  /// The quiet line after the Mac takes the writer's place.
  static let tookOver = "The Mac took over"
  /// What the strip says after a lost edit.
  static let lostEdits = "Your last edit wasn't kept"
}

/// A strip saying the last edit was dropped (the process refused it and the text was read
/// again), until the writer has seen it.
struct EditorLostEditsStrip: View {
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "exclamationmark.triangle")
        .foregroundStyle(.orange)
      Text(PhoneEditorStatus.lostEdits)
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("OK", action: dismiss)
        .font(.footnote.weight(.semibold))
        .buttonStyle(.bordered)
        .accessibilityIdentifier("editor-lost-edits-ok")
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-lost-edits")
  }
}

/// A quiet line, for a moment, after the Mac took the writer's place.
struct EditorQuietNote: View {
  let text: String

  var body: some View {
    Text(text)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal)
      .padding(.vertical, 6)
      .background(.bar)
      .accessibilityIdentifier("editor-quiet-note")
  }
}

/// Whether a message carries the editor's context (the file the cursor was last in, as the
/// Mac sends). Off until switched on in Settings, as on the Mac.
enum EditorContextSetting {
  static let key = "editorContext.send"
}

/// The chip over the composer: the file and lines the next message will carry, with a ✕ to
/// leave them off (until the cursor is somewhere else).
struct EditorContextChip: View {
  let label: String
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "doc.text")
      Text(label)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityIdentifier("editor-context-label")
      Button(action: dismiss) {
        Image(systemName: "xmark.circle.fill")
      }
      .accessibilityLabel("Leave the File Out")
      .accessibilityIdentifier("editor-context-dismiss")
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Color.composerFill, in: Capsule())
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-context-chip")
  }
}
