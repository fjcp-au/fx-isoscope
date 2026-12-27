import Testing

@testable import FXIsoscope

/// The provider's display name: MICA's when it sends one, else the label's guess from the
/// table (isos-5, item 184507; isos-10, item 163713). The same cases as the Mac's.
struct ProviderDisplayNameTests {
  @Test func theKnownFamiliesReadAsTheirNames() {
    #expect(ProviderDisplayName.of("claude-code") == "Claude Code")
    #expect(ProviderDisplayName.of("claude-code-opus") == "Claude Code")
    #expect(ProviderDisplayName.of("anthropic") == "Anthropic API")
    #expect(ProviderDisplayName.of("anthropic-opus") == "Anthropic API")
    #expect(ProviderDisplayName.of("openai") == "OpenAI API")
    #expect(ProviderDisplayName.of("openai-gpt5") == "OpenAI API")
    #expect(ProviderDisplayName.of("openaicompat") == "OpenAI API", "openai* takes any suffix")
    #expect(ProviderDisplayName.of("Anthropic-Opus") == "Anthropic API", "in any case")
  }

  @Test func anyOtherLabelShowsAsItIs() {
    #expect(ProviderDisplayName.of("local-llm") == "local-llm")
    #expect(ProviderDisplayName.of("anthropicish") == "anthropicish", "only anthropic or anthropic-*")
    #expect(ProviderDisplayName.of("claude-codex") == "claude-codex")
    #expect(ProviderDisplayName.of("Claude Code") == "Claude Code", "a display name as it is")
    #expect(ProviderDisplayName.of("") == "")
  }

  /// 163713: the name MICA sends wins; an empty one doesn't count.
  @Test func theDisplayNameMICASendsComesFirst() {
    #expect(ProviderDisplayName.of("fireworks", displayName: "Fireworks") == "Fireworks")
    #expect(ProviderDisplayName.of("claude-code-opus", displayName: "Z.ai") == "Z.ai")
    #expect(ProviderDisplayName.of("claude-code-opus", displayName: "") == "Claude Code")
    #expect(ProviderDisplayName.of("z-ai", displayName: nil) == "z-ai", "no name, no family")
  }

  /// 051920: Claude Code's family by the label alone, the `/` form and any case included.
  @Test func aClaudeCodeLabelIsKnownByItsFamily() {
    #expect(ProviderDisplayName.isClaudeCode("claude-code"))
    #expect(ProviderDisplayName.isClaudeCode("claude-code-opus"))
    #expect(ProviderDisplayName.isClaudeCode("Claude-Code/opus"))
    #expect(ProviderDisplayName.isClaudeCode("Claude Code"), "the name itself as the label")
    #expect(!ProviderDisplayName.isClaudeCode("claude-codex"))
    #expect(!ProviderDisplayName.isClaudeCode("anthropic-opus"))
    #expect(!ProviderDisplayName.isClaudeCode("z-ai"))
    #expect(!ProviderDisplayName.isClaudeCode(""))
  }

  /// A tier-run agent's label, `claude-code/opus`, matches on the part before the `/`.
  @Test func theSlashFormMatchesItsFamily() {
    #expect(ProviderDisplayName.of("claude-code/opus") == "Claude Code")
    #expect(ProviderDisplayName.of("anthropic/opus") == "Anthropic API")
    #expect(ProviderDisplayName.of("Claude-Code/opus") == "Claude Code", "in any case")
    #expect(ProviderDisplayName.of("local/llm") == "local/llm", "any other label as it is")
  }
}
