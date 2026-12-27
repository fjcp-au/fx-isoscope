import Foundation

/// A provider's name as the user reads it, in the agent screen's info line and an agent row's
/// detail (isos-10, item 163713, fx-agents-arch
/// `docs/2026-12-02-provider-display-names-design.md`): the `display_name` MICA sends on
/// `provider-changed` when it has one ("Claude Code", "Fireworks", "Z.ai").
///
/// A MICA too old to send it gets the fallback, a guess from the provider's label
/// (`claude-code-opus`, `anthropic-opus`, `claude-code/opus`): "Claude Code", "Anthropic
/// API" or "OpenAI API"; any other label shows as it is. The Mac's `ProviderDisplayName` is
/// its twin.
enum ProviderDisplayName {
  /// The known families: a label that is the prefix, or starts with it and a hyphen
  /// (`openai` also matches with no hyphen, as `openai*`), reads as the name.
  private static let families: [(prefix: String, name: String, anySuffix: Bool)] = [
    ("claude-code", claudeCode, false),
    ("anthropic", "Anthropic API", false),
    ("openai", "OpenAI API", true),
  ]

  /// Claude Code's name: the fallback for its family's labels.
  static let claudeCode = "Claude Code"

  /// `displayName` when MICA sent one; else the family `label` belongs to, matched on the
  /// part before its first `/` (a tier-run agent's `claude-code/opus`); else the label
  /// itself.
  static func of(_ label: String, displayName: String? = nil) -> String {
    if let displayName, !displayName.isEmpty { return displayName }
    return family(of: label)?.name ?? label
  }

  /// Whether `label` is in Claude Code's family (`claude-code`, `claude-code-opus`,
  /// `claude-code/opus`), the one provider whose line shows the Claude account (item 051920).
  /// By the label, not the name: The user may give it a `display-name` of his own. A label that
  /// is Claude Code's name itself counts too.
  static func isClaudeCode(_ label: String) -> Bool {
    label == claudeCode || family(of: label)?.prefix == "claude-code"
  }

  /// The family `label` belongs to, matched on the part before its first `/`.
  private static func family(of label: String) -> (prefix: String, name: String, anySuffix: Bool)? {
    let key =
      label.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
      .first.map { $0.lowercased() } ?? ""
    return families.first { family in
      key == family.prefix || key.hasPrefix(family.prefix + "-")
        || (family.anySuffix && key.hasPrefix(family.prefix))
    }
  }
}
