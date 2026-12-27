import GameController
import SwiftUI

/// Whether Replace is on offer in the find bar: the writer's, on a wide screen or with a
/// hardware keyboard (the phone's keyboard has the room for neither the second row nor the
/// typing it takes).
enum EditorReplaceOffer {
  static func isOffered(canWrite: Bool, wide: Bool, hardwareKeyboard: Bool) -> Bool {
    canWrite && (wide || hardwareKeyboard)
  }

  /// A hardware keyboard is connected now.
  static var hasHardwareKeyboard: Bool { GCKeyboard.coalesced != nil }
}

/// What the editor on screen can do from a hardware keyboard: published by the screen as a
/// focused scene value, read by the iPad's menu bar (`EditorCommands`). The items are greyed
/// out while their action isn't open to the editor (no text, a reader, a merge waiting).
struct EditorActions {
  /// The file has a text on screen (find, go to line).
  var hasText = false
  /// The text takes the writer's edits now (Tab, ⇧Tab, Save).
  var canWrite = false

  var find: () -> Void = {}
  var findAndReplace: () -> Void = {}
  var findNext: () -> Void = {}
  var findPrevious: () -> Void = {}
  var goToLine: () -> Void = {}
  var indent: () -> Void = {}
  var outdent: () -> Void = {}
  var save: () -> Void = {}
}

extension FocusedValues {
  @Entry var editorActions: EditorActions?
}

/// The Editor menu of the iPad's menu bar (and the shortcuts a hardware keyboard has): Indent and
/// Outdent (their keys, Tab and ⇧Tab, are the text view's own key commands, not menu shortcuts:
/// a menu shortcut applies across the whole app and would take Tab from the find field),
/// ⌘F finds (⌥⌘F with replace), ⌘G and ⇧⌘G go to the next and previous
/// match, ⌘J goes to a line, ⌘S saves now. Undo and redo (⌘Z) are the system's Edit menu, for the text view's own
/// undo manager.
///
/// The menu is there on every screen; with no editor on screen its items are disabled, so the
/// keys are left to whatever else has them.
struct EditorCommands: Commands {
  @FocusedValue(\.editorActions) private var actions

  var body: some Commands {
    CommandMenu("Editor") {
      Button("Find…") { actions?.find() }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(actions?.hasText != true)
      Button("Find and Replace…") { actions?.findAndReplace() }
        .keyboardShortcut("f", modifiers: [.command, .option])
        .disabled(actions?.canWrite != true)
      Button("Find Next") { actions?.findNext() }
        .keyboardShortcut("g", modifiers: .command)
        .disabled(actions?.hasText != true)
      Button("Find Previous") { actions?.findPrevious() }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(actions?.hasText != true)
      Button("Go to Line…") { actions?.goToLine() }
        .keyboardShortcut("j", modifiers: .command)
        .disabled(actions?.hasText != true)
      Divider()
      Button("Indent") { actions?.indent() }
        .disabled(actions?.canWrite != true)
      Button("Outdent") { actions?.outdent() }
        .disabled(actions?.canWrite != true)
      Divider()
      Button("Save") { actions?.save() }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(actions?.canWrite != true)
    }
  }
}
