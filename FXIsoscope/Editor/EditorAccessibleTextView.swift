import MicroProtocol
import STTextView
import UIKit

/// What the editor's text says to VoiceOver and to the UI tests: pure, so the unit tests cover
/// it.
enum EditorAccessibility {
  /// A writer's text is an editable field (no static-text trait), a reader's is static text,
  /// dimmed when it can be neither edited nor selected.
  static func traits(editable: Bool, selectable: Bool) -> UIAccessibilityTraits {
    if editable { return [] }
    return selectable ? [.staticText] : [.staticText, .notEnabled]
  }

  /// The label: what the element is.
  static func label(editable: Bool) -> String { editable ? "Text editor" : "Text, read only" }

  /// The hint: what a double tap does.
  static func hint(editable: Bool) -> String? { editable ? "Double tap to edit" : nil }

  /// The most of the text the value gives (the whole text of a big file would be read out).
  static let valueLimit = 200_000

  /// The value: the text (a prefix of a very long one).
  static func value(_ text: String?) -> String? {
    guard let text else { return nil }
    return text.count > valueLimit ? String(text.prefix(valueLimit)) : text
  }
}

/// The phone's text view with the accessibility of a text field for the writer, and the hardware
/// keyboard's Tab and ⇧Tab.
///
/// Tab and ⇧Tab are key commands of this view, so they act only while it is the first responder
/// (a Tab in the find or replace field still moves focus), and with priority over the system's
/// own use of Tab (focus movement). They are not menu shortcuts: those apply across the whole
/// app. The Editor menu shows the two items without a shortcut.
///
/// STTextView's own is static text for everyone (`.staticText`, label "Text Editor", the text
/// as value), so a writer's text read as a label and the UI tests' `typeText` found no keyboard
/// focus on it. This drops the static-text trait while the view is editable, keeps its value (the
/// text), and says what it is. UIKit has no public text-entry trait: the keyboard focus the
/// tests need is the first responder, which an editable view is.
final class EditorSTTextView: STTextView {
  /// What Tab does (the controller sets it).
  var onTab: (() -> Void)?
  /// What ⇧Tab does.
  var onBacktab: (() -> Void)?

  /// Tab and ⇧Tab, ahead of the system's focus movement.
  static func makeKeyCommands() -> [UIKeyCommand] {
    let tab = UIKeyCommand(
      input: "\t", modifierFlags: [], action: #selector(EditorSTTextView.tabPressed))
    let backtab = UIKeyCommand(
      input: "\t", modifierFlags: .shift, action: #selector(EditorSTTextView.backtabPressed))
    for command in [tab, backtab] { command.wantsPriorityOverSystemBehavior = true }
    return [tab, backtab]
  }

  override var keyCommands: [UIKeyCommand]? {
    (super.keyCommands ?? []) + Self.makeKeyCommands()
  }

  /// Only a writer's text takes the keys; for a reader the command is off, so the key goes on.
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(tabPressed) || action == #selector(backtabPressed) {
      return isEditable
    }
    return super.canPerformAction(action, withSender: sender)
  }

  @objc func tabPressed() { onTab?() }
  @objc func backtabPressed() { onBacktab?() }

  override var accessibilityTraits: UIAccessibilityTraits {
    get { EditorAccessibility.traits(editable: isEditable, selectable: isSelectable) }
    set {}
  }

  override var accessibilityLabel: String? {
    get { EditorAccessibility.label(editable: isEditable) }
    set {}
  }

  override var accessibilityHint: String? {
    get { EditorAccessibility.hint(editable: isEditable) }
    set {}
  }

  override var accessibilityValue: String? {
    get { EditorAccessibility.value(text) }
    set {}
  }
}
