import Foundation
import MicroProtocol

/// The file the phone's editor last had its cursor in, for the editor chip on a message
/// (fx-scopekit's `EditorContext`, the same object the Mac sends): the file, its selection,
/// and the microspace it belongs to (a message to an agent of another microspace carries
/// none).
///
/// It outlives the editor's screen on purpose: on the phone an editor and an agent screen are
/// never visible together, so the context a message carries is the one the editor left behind.
struct HarnessEditorFocus: Equatable {
  /// The location of the microspace holding the file.
  let microspace: String
  let context: EditorContext
  /// Which focus this is; the chip's ✕ hides the one it dismissed, and a later focus brings
  /// the chip back.
  let generation: Int

  /// The context to send to an agent whose working location is `location`: only the file's
  /// own microspace's agents (a file of one project says nothing to another's).
  func context(forAgentAt location: String?) -> EditorContext? {
    guard let location, location == microspace else { return nil }
    return context
  }

  /// The focus for `document`'s file and `selection` (UTF-16, in the document's text), after
  /// `previous`; nil when the selection doesn't fall in the text.
  @MainActor
  static func make(
    document: EditorDocument, path: String, microspace: String, selection: NSRange,
    after previous: HarnessEditorFocus?
  ) -> HarnessEditorFocus? {
    guard
      let context = EditorContext.editor(
        path: path, text: document.storage, selected: selection, rev: document.rev)
    else { return nil }
    if let previous, previous.microspace == microspace, previous.context == context {
      return previous
    }
    return HarnessEditorFocus(
      microspace: microspace, context: context, generation: (previous?.generation ?? 0) + 1)
  }
}
