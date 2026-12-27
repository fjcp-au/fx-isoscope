import Foundation
import MacroHarness
import MacsSharedCore
import MacsSharedSwiftUI
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The prompt cache's countdown on an agent session's status line (fx-agents-arch backlog
/// `20261113125347-cache-countdown`; fx-microprotocol 1.92.0's `cache_expires_at` on the
/// `prompt` line, read by FXMacroscope 1.102.0's MicroProtocol). The watch's transcript
/// keeps the expiry from each prompt; scopekit's `ComposerStatusView` draws it as the cache
/// disc and its time beside the context bar (scopekit 22.0.0, item 140512), and
/// `CacheCountdown`'s and `CacheRing`'s own tests (MacsSharedCore) cover the words and the disc.
@MainActor
struct CacheCountdownLineTests {
  private func watch() -> HarnessAgentWatch {
    let watch = HarnessAgentWatch(session: "s1", sendInput: { _, _ in })
    watch.attached()
    return watch
  }

  private func prompt(_ watch: HarnessAgentWatch, cache: String?) {
    let field = cache.map { #","cache_expires_at":\#($0)"# } ?? ""
    let line =
      #"{"type":"prompt","percent":42,"marker":"","time":"t","provider":"claude-code","conversation":"101010"\#(field)}"#
    watch.receive(.event(session: "s1", payload: line))
  }

  /// 175634: a prompt line with `estimate: true` marks the percent as miha's estimate; the
  /// first real prompt clears it.
  @Test func anEstimateIsMarkedUntilTheFirstRealCall() {
    let watch = watch()
    let est =
      #"{"type":"prompt","percent":38,"estimate":true,"marker":"","time":"t","provider":"claude-code","conversation":"101010"}"#
    watch.receive(.event(session: "s1", payload: est))
    #expect(watch.transcript.contextPercent == 38)
    #expect(watch.transcript.contextIsEstimate)
    prompt(watch, cache: nil)
    #expect(watch.transcript.contextPercent == 42)
    #expect(!watch.transcript.contextIsEstimate)
  }

  private static let expiry = ISO8601DateFormatter().date(from: "2026-11-13T13:20:00Z")!

  @Test func aPromptWithAnExpiryCarriesIt() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    #expect(watch.transcript.contextPercent == 42)
    #expect(watch.transcript.cacheExpiresAt == Self.expiry)
    let shown = CacheCountdown(
      expiresAt: watch.transcript.cacheExpiresAt, now: Self.expiry.addingTimeInterval(-252))
    #expect(shown?.text == "cache 4:12")
    #expect(CacheRing.discText(left: 252) == "5 min", "the disc's time, rounded up")
  }

  /// isos-8 (item 142724): the block reads as one VoiceOver label in today's words, which
  /// `AgentUITests.testTheStatusLineCountsDownTheCache` looks for.
  @Test func theBlockReadsAsOneLabel() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    let transcript = watch.transcript
    let chain = HarnessAgentScreen.trail(
      provider: transcript.provider, account: transcript.account, tier: transcript.tier,
      model: transcript.model)
    let cache = CacheCountdown(
      expiresAt: transcript.cacheExpiresAt, now: Self.expiry.addingTimeInterval(-252))
    #expect(
      ComposerStatusView.spoken(
        chain: chain, contextPercent: transcript.contextPercent, cache: cache)
        == "claude-code, 42% of context, cache 4:12")
  }

  @Test func aPromptWithNullClearsIt() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    prompt(watch, cache: "null")
    #expect(watch.transcript.cacheExpiresAt == nil, "no lifetime known: nothing shown")
    #expect(CacheCountdown(expiresAt: watch.transcript.cacheExpiresAt, now: .now) == nil)
  }

  @Test func aPromptFromAnOlderHarnessHasNone() {
    let watch = watch()
    prompt(watch, cache: nil)
    #expect(watch.transcript.contextPercent == 42, "the rest of the line as before")
    #expect(watch.transcript.cacheExpiresAt == nil)
  }

  // MARK: Mid-turn (`context-status`, fx-microprotocol 1.103.0)

  private func status(_ watch: HarnessAgentWatch, _ fields: String) {
    watch.receive(.event(session: "s1", payload: #"{"type":"context-status"\#(fields)}"#))
  }

  @Test func aContextStatusMovesBothMidTurn() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    status(watch, #","percent":57,"cache_expires_at":"2026-11-13T14:20:00Z""#)
    #expect(watch.transcript.contextPercent == 57)
    #expect(
      watch.transcript.cacheExpiresAt == ISO8601DateFormatter().date(from: "2026-11-13T14:20:00Z"))
  }

  @Test func aMissingFieldKeepsTheLastValue() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    status(watch, #","percent":61"#)
    #expect(watch.transcript.contextPercent == 61)
    #expect(watch.transcript.cacheExpiresAt == Self.expiry, "no expiry in the event: kept")
    status(watch, #","cache_expires_at":"2026-11-13T15:00:00Z""#)
    #expect(watch.transcript.contextPercent == 61, "no percent in the event: kept")
    #expect(watch.transcript.cacheExpiresAt != Self.expiry)
  }

  @Test func theNextPromptOverridesBoth() {
    let watch = watch()
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    status(watch, #","percent":80,"cache_expires_at":"2026-11-13T16:00:00Z""#)
    prompt(watch, cache: #""2026-11-13T13:20:00Z""#)
    #expect(watch.transcript.contextPercent == 42)
    #expect(watch.transcript.cacheExpiresAt == Self.expiry)
  }

  @Test func theDemosPromptCarriesAnHoursCache() {
    let watch = watch()
    for line in DemoSession.promptLines(title: "Release notes") {
      watch.receive(.event(session: "s1", payload: line))
    }
    let left = watch.transcript.cacheExpiresAt.map { $0.timeIntervalSinceNow } ?? 0
    #expect(left > 3500 && left <= 3600)
  }
}
