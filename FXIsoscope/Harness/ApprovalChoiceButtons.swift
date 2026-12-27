import Foundation
import MacsSharedCore
import MicroProtocol

/// The approval card's buttons for a gate that offers choices instead of yes and no
/// (fx-microprotocol 6.6.0; arch's `docs/2026-11-26-limits-and-cold-resume-design.md`, Part 6:
/// the cold-resume gate's Send, Compact first, Clear context, Cancel). Each button answers
/// with its choice's id (`HarnessAgentWatch.decide`, as `y` is answered). Nil for a plain
/// approval, which keeps Approve and Deny.
///
/// The order: the default first (prominent, in the approve tint), then the others in the
/// wire's order, then the cancel choice last (bordered, in the cancel role), so the thumb's
/// first target is the default and Cancel sits apart, as Deny does on a plain card.
struct ApprovalChoiceButtons: Equatable {
  struct Button: Equatable, Identifiable {
    /// The choice's id: the answer sent.
    var id: String
    var label: String
    var isDefault: Bool
    var isCancel: Bool
  }

  let buttons: [Button]

  init?(_ choices: MicaChoices?) {
    guard let choices else { return nil }
    let defaultID = choices.defaultChoice.id
    let cancelID = choices.cancelChoice?.id
    func button(_ choice: MicaChoice) -> Button {
      Button(
        id: choice.id, label: choice.label, isDefault: choice.id == defaultID,
        isCancel: choice.id == cancelID && choice.id != defaultID)
    }
    let all = choices.items.map(button)
    buttons =
      all.filter(\.isDefault) + all.filter { !$0.isDefault && !$0.isCancel } + all.filter(\.isCancel)
  }

  /// The card's heading and text, and whether the text is plain (body font) or a command
  /// (monospace): scopekit's `ApprovalChoices.card`, so this card reads as the Mac's does.
  /// "Approve?" without choices, "Question" for the yes/no/cancel question (175825), else
  /// "Choose".
  static func card(command: String, choices: MicaChoices?)
    -> (heading: String, text: String, plain: Bool)
  {
    ApprovalChoices.card(command: command, choices: choices)
  }

  /// A button's accessibility identifier, for the UI tests: `approval-choice-<id>`.
  static func identifier(_ id: String) -> String { "approval-choice-\(id)" }
}
