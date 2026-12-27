import Foundation
import MacroHarness

/// Rename… on a folder agent's row, live or inactive (fx-macroharness `rename-conversation`,
/// scopekit 6.29.0; fx-agents-arch's `docs/plans/2026-11-22-rename-agent-design.md`): the
/// conversation it renames, what the alert's field starts with, and its warning. A rename
/// changes the directory name and keeps the stamp, so the stamp is what is sent and what the
/// row is keyed by.
struct RenameTarget: Equatable, Identifiable {
  /// The conversation's stamp: what the request names; a rename leaves it alone.
  let stamp: String
  let location: String
  /// Its name now, for the alert's title.
  let name: String
  /// What the field starts with: the conversation's slug when it has one, else nothing.
  /// (`meta.json`'s typed name isn't in the list the harness sends.)
  let prefill: String
  /// Set when other agents mail it by name (it has a role or a starter): the alert says so.
  let warning: String?
  /// The harness's refusal of the last try, shown when the alert comes back.
  var refusal: String? = nil

  var id: String { location + "\n" + stamp }

  /// The alert's message: the refusal, then the warning.
  var message: String {
    [refusal, warning].compactMap { $0 }.joined(separator: "\n\n")
  }

  /// Whether `text` makes a name: MICA slugs it (lower case, letters and digits, the rest
  /// `-`), and a name with neither letters nor digits slugs to nothing.
  static func canName(_ text: String) -> Bool {
    text.contains { $0.isLetter || $0.isNumber }
  }

  /// The warning for an agent other agents mail as `CODE/OLD`; with the code unknown (no
  /// mover report yet), its name alone; with no name known, no address (never a stamp).
  static func warning(code: String?, old: String?) -> String {
    guard let old, !old.isEmpty else {
      return "Other agents mail this one by name; after the rename that address stops working."
    }
    let address = code.map { "\($0)/\(old)" } ?? old
    return "Other agents mail this one as \(address); after the rename that address stops working."
  }

  /// The alert's title: "Rename “engineer”", or "Rename Agent" with no name known.
  var title: String { name.isEmpty ? "Rename Agent" : "Rename “\(name)”" }

  /// A live agent's row: the conversation its summary names (nil before MICA says it), called
  /// by its list entry when the list has it; warned when it has a role or a starter.
  static func forSession(
    _ info: HarnessSessionInfo, summary: HarnessSessionSummary?,
    among conversations: [HarnessConversation]?, code: String?
  ) -> RenameTarget? {
    guard let summary, let stamp = summary.conversation, !stamp.isEmpty else { return nil }
    let known = HarnessRowText.listed(stamp, at: info.location, among: conversations)
    // The display name, never the stamp: empty when neither the list nor the summary has one.
    let name = known.map(HarnessRowText.displayName) ?? HarnessRowText.name(summary) ?? ""
    let addressed = summary.role != nil || !(summary.starter ?? "").isEmpty
    return RenameTarget(
      stamp: stamp, location: info.location, name: name, prefill: known?.slug ?? "",
      warning: addressed ? warning(code: code, old: known?.slug ?? name) : nil)
  }

  /// An inactive conversation's row. The list carries no role or starter, so no warning.
  static func forInactive(_ conversation: HarnessConversation) -> RenameTarget {
    RenameTarget(
      stamp: conversation.stamp, location: conversation.location, name: conversation.short,
      prefill: conversation.slug ?? "", warning: nil)
  }
}

/// How a rename went.
enum RenameOutcome: Equatable {
  /// Renamed: the row shows its new name (an inactive one from the list asked for again).
  case renamed
  /// A running agent renames itself at its next prompt.
  case pending
  /// The harness's refusal, in its words.
  case refused(String)

  /// The note shown under the list for a pending rename.
  static let pendingNote = "Renames at its next prompt"
}
