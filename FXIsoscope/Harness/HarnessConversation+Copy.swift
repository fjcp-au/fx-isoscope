import MacroHarness

/// A copied package shares its original's stamp (scopekit 7.16.0's `copy`; fx-agents-arch
/// `docs/2026-11-27-agent-packages-design.md`): the original is the agent, and the copy is
/// reached by its `id` alone. So a row is keyed by `rowKey`, and a stamp is matched with
/// `isAgent(stamp:)`, never a bare `stamp ==`.
extension HarnessConversation {
  /// A row's identity in a list: the stamp, which a rename keeps, so the row holds across
  /// one; a copy's own `id`, so it never shares the original's.
  var rowKey: String { copy ? "copy:" + id : stamp }

  /// Whether this is the agent the stamp names: its stamp, and not a copy of it.
  func isAgent(stamp: String) -> Bool { !copy && self.stamp == stamp }
}
