import MacsSharedSwiftUI
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The Claude account beside the provider in an agent's info line (acct-isos-1, arch's item
/// 022548): the name only, nothing when MICA leaves it out. Since item 051920 the line is
/// provider, account, tier, model, then the context; since item 142724 a chain, the model in
/// brackets as the config names it; since item 085024 the provider's label in lower case with
/// the account in brackets: `claude-code (work)  ›  large (opus-5-5) · 62% of context`, the
/// account only for Claude Code.
@MainActor
struct AccountInfoLineTests {
  private func line(_ provider: String?, _ account: String?, _ percent: Int? = 62) -> String? {
    HarnessAgentScreen.statusLine(provider: provider, account: account, contextPercent: percent)
  }

  @Test func theAccountFollowsTheProviderInBrackets() {
    #expect(line("claude-code", "work") == "claude-code (work) · 62% of context")
    #expect(line("claude-code", "work", nil) == "claude-code (work)")
  }

  /// Item 085024: the label, lower case, never the display name (the agent row keeps that).
  @Test func theProviderReadsAsItsLabel() {
    #expect(line("claude-code-opus", "work") == "claude-code-opus (work) · 62% of context")
    #expect(line("anthropic", nil, nil) == "anthropic")
    #expect(line("Fireworks", nil, nil) == "fireworks", "lower case")
    #expect(line("Claude Code", "work", nil) == "claude-code (work)", "an older MICA's name")
  }

  @Test func noAccountShowsTheProviderAlone() {
    #expect(line("claude-code", nil) == "claude-code · 62% of context")
    #expect(line("claude-code", "") == "claude-code · 62% of context", "an empty account: none")
    #expect(line(nil, "work") == "62% of context", "never an account without its provider")
    #expect(line(nil, nil, nil) == nil)
  }

  /// fa-isos-1, then item 051920: the tier, as sent, after the provider and account.
  @Test func theTierFollowsTheAccount() {
    func line(_ tier: String?, _ percent: Int? = 62) -> String? {
      HarnessAgentScreen.statusLine(
        provider: "claude-code", account: "work", tier: tier, contextPercent: percent)
    }
    #expect(line("large") == "claude-code (work)  ›  large · 62% of context")
    #expect(line("claude-code-opus", nil) == "claude-code (work)  ›  claude-code-opus")
    #expect(line(nil) == "claude-code (work) · 62% of context")
    #expect(line("") == "claude-code (work) · 62% of context")
    #expect(
      HarnessAgentScreen.statusLine(provider: nil, account: nil, tier: "small", contextPercent: nil)
        == "small")
  }

  /// 175634: an estimated percent (before the first real call) reads "about N% of context".
  @Test func anEstimateReadsAsAbout() {
    #expect(
      HarnessAgentScreen.statusLine(
        provider: "claude-code", account: nil, contextPercent: 38, contextEstimate: true)
        == "claude-code · about 38% of context")
    #expect(ComposerStatusView.percentText(38, estimate: true) == "~38%")
  }

  /// The user's example (item 085024), and the model as the config names it, lowercase.
  @Test func theLineIsLabelAccountThenTierModel() {
    #expect(
      HarnessAgentScreen.trail(
        provider: "claude-code", account: "anthropic2", tier: "large", model: "claude-opus-5-5")
        == "claude-code (anthropic2)  ›  large (opus-5-5)")
    #expect(
      HarnessAgentScreen.statusLine(
        provider: "fireworks", model: "accounts/fireworks/models/glm-5p3-flash", account: nil,
        tier: "small", contextPercent: 12)
        == "fireworks  ›  small (glm-5p3-flash) · 12% of context")
    #expect(
      HarnessAgentScreen.trail(provider: "z-ai", account: nil, tier: nil, model: "glm-5")
        == "z-ai  ›  glm-5", "no tier, no brackets")
    #expect(
      HarnessAgentScreen.trail(
        provider: "claude-code-opus", account: nil, tier: nil, model: "Claude-Sonnet-5")
        == "claude-code-opus  ›  sonnet-5", "lowercase, `claude-` dropped")
    #expect(
      HarnessAgentScreen.trail(provider: nil, account: "work", tier: nil) == nil,
      "an account with no provider: nothing")
  }

  /// Item 051920: the account is Claude Code's alone; any other provider shows none, even
  /// when MICA sends one.
  @Test func onlyClaudeCodeShowsTheAccount() {
    #expect(
      HarnessAgentScreen.trail(
        provider: "anthropic", account: "anthropic2", tier: "large", model: "claude-opus-5-5")
        == "anthropic  ›  large (opus-5-5)")
    #expect(
      HarnessAgentScreen.trail(provider: "fireworks", account: "work", tier: "small")
        == "fireworks  ›  small")
    #expect(
      HarnessAgentScreen.trail(provider: "anthropic-opus", account: "work", tier: nil)
        == "anthropic-opus", "an older MICA's label, not Claude Code's")
    #expect(HarnessAgentScreen.trail(provider: "z-ai", account: "work", tier: nil) == "z-ai")
    #expect(
      HarnessAgentScreen.trail(provider: "claude-code/opus", account: "work", tier: nil)
        == "claude-code (work)  ›  opus", "a tier-run agent's label")
  }

  /// Items 051920, 142724: the block's two rows, the chain, then the context (the bar draws
  /// it; the ring sits beside both).
  @Test func theContextIsTheSecondLine() {
    let lines = HarnessAgentScreen.statusLines(
      provider: "claude-code", model: "claude-opus-5-5", account: "anthropic2", tier: "large",
      contextPercent: 42)
    #expect(lines.runsOn == "claude-code (anthropic2)  ›  large (opus-5-5)")
    #expect(lines.context == "42% of context")
    let none = HarnessAgentScreen.statusLines(provider: nil, account: nil, contextPercent: nil)
    #expect(none.runsOn == nil && none.context == nil)
  }

  /// Item 104006, then 051920, 142724 and 085024: the wire's `claude-code/opus` reads
  /// `claude-code (account)`, then the tier with the model in brackets.
  @Test func theModelInTheProviderLabelComesLast() {
    #expect(
      HarnessAgentScreen.statusLine(
        provider: "claude-code/opus", account: "anthropic2", tier: "large", contextPercent: nil)
        == "claude-code (anthropic2)  ›  large (opus)")
    #expect(
      HarnessAgentScreen.statusLine(
        provider: "claude-code/opus", account: "anthropic2", tier: "large", contextPercent: 62)
        == "claude-code (anthropic2)  ›  large (opus) · 62% of context")
    #expect(line("claude-code/opus", nil, nil) == "claude-code  ›  opus", "no tier: the model alone")
    #expect(line("claude-code/", "work", nil) == "claude-code (work)", "an empty model: none")
    #expect(
      HarnessAgentScreen.trail(
        provider: "claude-code/opus", account: nil, tier: "large", model: "sonnet")
        == "claude-code  ›  large (sonnet)", "a model given wins over the label's")
    #expect(line("claude-code-opus", "work", nil) == "claude-code-opus (work)", "no `/`: as is")
    #expect(line("/opus", "work", nil) == "opus", "no provider: no account, the model alone")
  }

  @Test func theScreenGetsTheNameCleanedAndCut() throws {
    let sent = "w\\u202e" + String(repeating: "a", count: 40)
    let message = try #require(
      MicaMessage(line: #"{"type":"provider-changed","name":"claude-code","account":"\#(sent)"}"#))
    let transcript = MicaTranscript()
    transcript.started()
    transcript.apply(.message(message))
    let account = "w" + String(repeating: "a", count: 31)
    #expect(transcript.account == account, "the override dropped, cut to 32")
    #expect(
      line(transcript.provider, transcript.account) == "claude-code (\(account)) · 62% of context")
    transcript.apply(.message(.providerChanged(name: "claude-code")))
    #expect(transcript.account == nil, "a later event without it clears it")
  }

  /// 163713, then 085024: the label and model from the wire through the transcript to the
  /// line; MICA's display name is the row's, not this line's.
  @Test func theLabelAndModelComeFromTheWire() throws {
    let transcript = MicaTranscript()
    transcript.started()
    let full =
      #"{"type":"provider-changed","name":"fireworks","display_name":"Fireworks","#
      + #""model":"accounts/fireworks/models/glm-5p3-flash","tier":"small"}"#
    transcript.apply(.message(try #require(MicaMessage(line: full))))
    #expect(status(transcript) == "fireworks  ›  small (glm-5p3-flash)")

    let older = #"{"type":"provider-changed","name":"claude-code/opus","account":"work"}"#
    transcript.apply(.message(try #require(MicaMessage(line: older))))
    #expect(status(transcript) == "claude-code (work)  ›  opus", "a tier-run agent's label")
  }

  /// The screen's line for `transcript`, as `HarnessAgentScreen.status` builds it.
  private func status(_ transcript: MicaTranscript) -> String? {
    HarnessAgentScreen.statusLine(
      provider: transcript.provider, model: transcript.model, account: transcript.account,
      tier: transcript.tier, contextPercent: nil)
  }
}
