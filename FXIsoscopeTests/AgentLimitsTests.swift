import Foundation
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The usage limits in a conversation's status line (175623, arch design
/// `2026-12-07-104154-isos-limits-in-conversation-design.md`): which figures an agent's line
/// shows, from the provider and account its chain names, and the sheet's entry.
@MainActor
struct AgentLimitsTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private static func limits(_ source: String, week: Double) -> MicaUsageLimits {
    MicaUsageLimits(
      source: source, observedAt: now,
      windows: [.init(name: "seven_day", utilization: week, resetsAt: now.addingTimeInterval(86_400))])
  }

  private static let accounts = ClaudeAccounts(accounts: [
    .init(name: "anthropic1", active: true, usage: limits("x", week: 0.2)),
    .init(name: "anthropic2", usage: limits("x", week: 0.6)),
  ])

  private static func weekly(_ limits: ComposerLimits) -> [String] {
    limits.compact(2, now: now).map(\.compactText)
  }

  @Test func theChainsAccountWinsOverTheActiveOne() {
    let shown = HarnessAgentScreen.limits(
      provider: "claude-code", account: "anthropic2", accounts: Self.accounts, board: [])
    #expect(Self.weekly(shown) == ["wk 60%"])
  }

  @Test func noAccountInTheChainShowsTheActiveAccounts() {
    let shown = HarnessAgentScreen.limits(
      provider: "claude-code", account: nil, accounts: Self.accounts, board: [])
    #expect(Self.weekly(shown) == ["wk 20%"])
  }

  @Test func anOlderMicasProviderNameIsClaudeCode() {
    for name in ["Claude Code", "claude-code/opus", nil] {
      let shown = HarnessAgentScreen.limits(
        provider: name, account: "anthropic2", accounts: Self.accounts, board: [])
      #expect(Self.weekly(shown) == ["wk 60%"], "\(name ?? "nil")")
    }
  }

  @Test func anotherProviderShowsItsBoardEntryOrNotReported() {
    let board = [Self.limits("fireworks", week: 0.4)]
    let with = HarnessAgentScreen.limits(
      provider: "Fireworks", account: nil, accounts: Self.accounts, board: board)
    #expect(Self.weekly(with) == ["wk 40%"])
    let without = HarnessAgentScreen.limits(
      provider: "openai", account: nil, accounts: Self.accounts, board: board)
    #expect(without == .notReported)
  }

  @Test func theSheetDrawsAClaudeAccountsEntryAsTheSubscription() {
    let entries = AgentLimitsSheet.entries(
      .figures(Self.limits("x", week: 0.6)), isClaude: true)
    #expect(entries.map(\.source) == [MicaUsageLimits.claudeSubscription])
    #expect(AgentLimitsSheet.entries(.notReported, isClaude: true).isEmpty)
  }

  /// A stopped agent's pick is made from its start-with provider and account, as the line's.
  @Test func aStartAccountGivesItsFiguresAndTitle() {
    let pick = HarnessAgentScreen.limitsPick(
      provider: "claude-code", account: "anthropic2", accounts: Self.accounts, board: [])
    #expect(Self.weekly(pick.limits) == ["wk 60%"])
    #expect(pick.account == "anthropic2")
    #expect(pick.isClaude)
  }

  @Test func aClaudeChainWithNoAccountTitlesTheActiveAccount() {
    let pick = HarnessAgentScreen.limitsPick(
      provider: "claude-code", account: nil, accounts: Self.accounts, board: [])
    #expect(pick.account == "anthropic1")
    #expect(pick.isClaude)
    let other = HarnessAgentScreen.limitsPick(
      provider: "fireworks", account: nil, accounts: Self.accounts, board: [])
    #expect(other.account == nil)
    #expect(!other.isClaude)
  }

  @Test func theDemosClaudeIsClaudeCode() {
    let pick = HarnessAgentScreen.limitsPick(
      provider: "claude", account: nil, accounts: nil,
      board: [Self.limits(MicaUsageLimits.claudeSubscription, week: 0.83)])
    #expect(Self.weekly(pick.limits) == ["wk 83%"])
  }

  @Test func theSheetsTitleIsTheAccountsName() {
    #expect(AgentLimitsSheet.title(account: "anthropic2") == "anthropic2")
    #expect(AgentLimitsSheet.title(account: nil) == "Usage limits")
  }
}
