import Foundation
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The usage strip on the macrospace screen (022955, arch design
/// `2026-12-11-022955-isos-provider-spend-strip-design.md`): its words and tint follow the
/// figures: none, weekly only, both, a tie, an expired window, spent, extra usage low, the
/// emergency provider.
@MainActor
struct UsageStripTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private static let utc = TimeZone(identifier: "UTC")!
  private static let source = MicaUsageLimits.claudeSubscription

  private static func limits(
    five: Double? = nil, week: Double? = nil, fiveExpired: Bool = false, weekExpired: Bool = false
  ) -> MicaUsageLimits {
    var windows: [MicaUsageLimits.Window] = []
    if let five {
      windows.append(
        .init(
          name: "five_hour", utilization: five,
          resetsAt: now.addingTimeInterval(fiveExpired ? -60 : 3600)))
    }
    if let week {
      windows.append(
        .init(
          name: "seven_day", utilization: week,
          resetsAt: now.addingTimeInterval(weekExpired ? -60 : 2 * 86400)))
    }
    return MicaUsageLimits(source: source, observedAt: now, windows: windows)
  }

  private static func strip(
    _ limits: [MicaUsageLimits], spends: [String: UsageSpend] = [:], providerReports: Bool? = true,
    accounts: ClaudeAccounts? = nil, emergency: EmergencyStatus = EmergencyStatus()
  ) -> UsageStrip {
    UsageStrip.make(
      limits: limits, spends: spends, providerReports: providerReports, accounts: accounts,
      emergency: emergency, now: now, timeZone: utc)
  }

  private static func spend(used: Int, limit: Int = 2000) -> UsageSpend {
    UsageSpend(
      source: source, fetchedAt: now.addingTimeInterval(-60), enabled: true,
      used: Money(amountMinor: used, currency: "USD", exponent: 2), capped: true,
      limit: Money(amountMinor: limit, currency: "USD", exponent: 2))
  }

  @Test func withNoFiguresItIsTheGreyPlaceholder() {
    let strip = Self.strip([])
    #expect(strip.look == .placeholder)
    #expect(strip.label == UsageGaugeView.placeholder)
    #expect(strip.percent == nil)
  }

  @Test func anApiKeyProviderSaysItReportsNone() {
    let strip = Self.strip([], providerReports: false)
    #expect(strip.look == .placeholder)
    #expect(strip.label == UsageGaugeView.noFiguresFromProvider)
  }

  @Test func anAccountWithNoFiguresYetIsNamed() {
    let accounts = ClaudeAccounts(accounts: [.init(name: "anthropic2", active: true)])
    let strip = Self.strip([], accounts: accounts)
    #expect(strip.label == "No figures yet for anthropic2")
  }

  @Test func aWeeklyOnlyAccountShowsItsOneBar() {
    let strip = Self.strip([Self.limits(week: 0.3)])
    #expect(strip.look == .figures)
    #expect(strip.label == "Weekly")
    #expect(strip.percent == 30)
    #expect(strip.level == .normal)
  }

  @Test func withBothWindowsTheOneUsedMostShows() {
    #expect(Self.strip([Self.limits(five: 0.42, week: 0.3)]).label == "5-hour")
    #expect(Self.strip([Self.limits(five: 0.42, week: 0.3)]).percent == 42)
    #expect(Self.strip([Self.limits(five: 0.2, week: 0.55)]).label == "Weekly")
  }

  @Test func aTieGoesToTheWeeklyWindow() {
    let strip = Self.strip([Self.limits(five: 0.5, week: 0.5)])
    #expect(strip.label == "Weekly")
  }

  @Test func anExpiredWindowIsIgnored() {
    let strip = Self.strip([Self.limits(five: 0.9, week: 0.3, fiveExpired: true)])
    #expect(strip.label == "Weekly")
    #expect(strip.percent == 30)
  }

  @Test func withBothExpiredItIsThePlaceholder() {
    let strip = Self.strip([Self.limits(five: 0.9, week: 0.3, fiveExpired: true, weekExpired: true)])
    #expect(strip.look == .placeholder)
  }

  @Test func theTintFollowsTheGaugesThresholds() {
    #expect(Self.strip([Self.limits(five: 0.5)]).level == .normal)
    #expect(Self.strip([Self.limits(five: 0.85)]).level == .warning)
  }

  @Test func theSubscriptionFiguresWinOverAnotherSource() {
    let other = MicaUsageLimits(
      source: "other", observedAt: Self.now,
      windows: [.init(name: "five_hour", utilization: 0.9, resetsAt: Self.now.addingTimeInterval(3600))])
    #expect(Self.strip([other, Self.limits(five: 0.1)]).percent == 10)
  }

  @Test func extraUsageShowsOnlyWhenLow() {
    let limits = [Self.limits(five: 0.2)]
    #expect(Self.strip(limits, spends: [Self.source: Self.spend(used: 541)]).extra == nil)
    let low = Self.strip(limits, spends: [Self.source: Self.spend(used: 1700)])
    #expect(low.extra == "Extra 85%")
    #expect(low.extraLevel == .warning)
    let spent = Self.strip(limits, spends: [Self.source: Self.spend(used: 2000)])
    #expect(spent.extra == "Extra 100%")
    #expect(spent.extraLevel == .error)
  }

  @Test func extraUsageIsAbsentWithNoSpendOrForAProviderWithNoFigures() {
    #expect(Self.strip([Self.limits(five: 0.2)]).extra == nil)
    let strip = Self.strip(
      [Self.limits(five: 0.2)], spends: [Self.source: Self.spend(used: 2000)], providerReports: false)
    #expect(strip.extra == nil)
  }

  @Test func agentsOnTheEmergencyProviderShowTheirCountInRed() {
    let emergency = EmergencyStatus(providers: ["fireworks"], switched: 3)
    let strip = Self.strip([Self.limits(five: 0.2)], emergency: emergency)
    #expect(strip.look == .emergency)
    #expect(strip.label == "3 on fireworks")
    #expect(strip.level == .error)
  }

  @Test func itIsReadAsUsageLimitsThenTheWindowInFull() {
    let strip = Self.strip([Self.limits(five: 0.42)])
    #expect(UsageStrip.accessibilityLabel == "Usage limits")
    #expect(strip.spoken.hasPrefix("5-hour 42%"))
    #expect(strip.spoken.contains("Resets"))
  }
}
