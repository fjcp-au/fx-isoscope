import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// Reminders (scheduled prompts, scopekit 20.3.0 and 20.4.0, arch's sidebar design): the
/// window keeps them by the owning agent's stamp, a reminder lists its agent in every level
/// but Selected (an idle or asleep one only while idle agents are shown, 000132), a row each
/// under the agent, and Cancel when the hub offers it.
@MainActor
struct ReminderTests {
  private func harness() -> HarnessConnection {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  private static let sydney = TimeZone(identifier: "Australia/Sydney")!

  private static func prompt(
    _ id: String, stamp: String = "20261202-090000", label: String = "", prompt: String = "Do it",
    lastRan: String? = nil, queued: Bool = false, nextDue: String = "2026-12-02T18:00:00+11:00"
  ) -> ScheduledPrompt {
    ScheduledPrompt(
      id: id, stamp: stamp, name: "rust-port", prompt: prompt, label: label,
      schedule: PromptSchedule(every: "2h"), nextDue: nextDue,
      lastRan: lastRan, queued: queued)
  }

  @Test func theWindowKeepsRemindersByTheirAgentsStamp() {
    let harness = harness()
    #expect(!harness.hasReminders(stamp: "20261202-090000"), "nothing until a list comes")
    harness.handle(
      .message(.scheduledPrompts(microspace: "tools/a", prompts: [Self.prompt("1"), Self.prompt("2")])))
    harness.handle(
      .message(.scheduledPrompts(microspace: "tools/b", prompts: [Self.prompt("3", stamp: "other")])))
    #expect(harness.reminders(forStamp: "20261202-090000").map(\.id) == ["1", "2"])
    #expect(harness.reminders(forStamp: "other").map(\.id) == ["3"], "each agent its own")
    #expect(harness.hasReminders(stamp: "other"))
    #expect(harness.reminders(forStamp: nil).isEmpty, "no stamp, no reminders")
    #expect(!harness.hasReminders(stamp: ""))
  }

  @Test func anEmptyListClearsTheAgentsReminders() {
    let harness = harness()
    harness.handle(.message(.scheduledPrompts(microspace: "tools/a", prompts: [Self.prompt("1")])))
    harness.handle(.message(.scheduledPrompts(microspace: "tools/a", prompts: [])))
    #expect(!harness.hasReminders(stamp: "20261202-090000"))
  }

  @Test func aNewClientClearsTheBoardAndAResumedOneKeepsIt() {
    let harness = harness()
    harness.handle(.message(.scheduledPrompts(microspace: "tools/a", prompts: [Self.prompt("1")])))
    harness.handle(.stream(.opened(client: 6, resumed: true)))
    #expect(harness.hasReminders(stamp: "20261202-090000"), "a resumed stream missed nothing")
    harness.handle(.stream(.opened(client: 7, resumed: false)))
    #expect(!harness.hasReminders(stamp: "20261202-090000"), "another harness, maybe: it resends")
  }

  private static func listed(_ reminders: Set<String>, view: AgentFilter = .active) -> [String] {
    HarnessScreen.listing(
      sessions: [], mail: [:],
      inactive: [HarnessConversation(location: "tools/a", id: "rust-port", stamp: "20261202-090000")],
      folders: [
        HarnessMicrospace(location: ".", name: "fx-agents"), HarnessMicrospace(location: "tools/a", name: "a"),
      ],
      anonymous: false, view: view, reminders: reminders
    ).groups.filter { !$0.inactive.isEmpty }.map(\.location)
  }

  @Test func aReminderListsItsInactiveAgentInActive() {
    #expect(Self.listed([]).isEmpty, "not running, no reminder: not listed")
    #expect(Self.listed(["20261202-090000"]) == ["tools/a"], "its reminder lists it")
    #expect(Self.listed(["someone-else"]).isEmpty, "another agent's reminder doesn't")
  }

  @Test func selectedDoesNotListAnAgentForItsReminderAlone() {
    #expect(Self.listed(["20261202-090000"], view: .selected).isEmpty)
  }

  private static func listedAsleep(
    _ reminders: Set<String>, view: AgentFilter = .active, selected: HarnessSessionID? = nil,
    showsIdle: Bool = false
  ) -> [HarnessSessionID] {
    let asleep = HarnessSessionInfo(
      session: "s1", kind: HarnessKinds.agent, location: "tools/a", watchers: 0,
      summary: HarnessSessionSummary(state: "paused", conversation: "20261202-090000"))
    return HarnessScreen.listing(
      sessions: [asleep], mail: [:], inactive: [],
      folders: [HarnessMicrospace(location: "tools/a", name: "a")],
      anonymous: false, view: view, reminders: reminders, selected: selected, showsIdle: showsIdle
    ).groups.flatMap(\.sessions).map(\.session)
  }

  /// Scopekit 30.x (000130): a reminder alone no longer keeps an asleep agent listed in Active.
  @Test func aReminderAloneDoesNotListAnAsleepRunningAgentInActive() {
    #expect(Self.listedAsleep([]).isEmpty, "asleep, no reminder: not listed")
    #expect(Self.listedAsleep(["20261202-090000"]).isEmpty, "its reminder alone doesn't list it")
  }

  @Test func selectedDoesNotListAnAsleepAgentForItsReminder() {
    #expect(Self.listedAsleep(["20261202-090000"], view: .selected, selected: "s2").isEmpty)
  }

  private static func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

  /// The reminder countdown design (isos-5): the row's own words, and a countdown's clock time.
  @Test func theRowSaysItsLabelAndCountdown() {
    let now = Self.at("2026-12-02T09:00:00+11:00")
    func said(_ prompt: ScheduledPrompt, at now: Date = now) -> String {
      ReminderLook.rowText(prompt, now: now, timeZone: Self.sydney)
    }
    #expect(said(Self.prompt("1", label: "Check")) == "Check · in 9h, at 18:00")
    #expect(
      said(Self.prompt("1", label: "Check"), at: Self.at("2026-12-02T17:47:30+11:00"))
        == "Check · in 13m, at 18:00", "rounded up")
    #expect(
      said(Self.prompt("1", label: "Check"), at: Self.at("2026-12-01T09:00:00+11:00"))
        == "Check · in 1d 9h, at Wed 18:00", "beyond today")
    #expect(
      said(Self.prompt("1", label: "Check", queued: true)) == "Check · due 18:00",
      "fired, its turn not started: no clock time added")
    #expect(
      said(
        Self.prompt("1", label: "Check", lastRan: "2026-12-02T09:00:00+11:00"),
        at: Self.at("2026-12-02T09:00:05+11:00")) == "Check · due 09:00",
      "just ran: the row's words, the time it ran")
    #expect(
      said(Self.prompt("1", prompt: "Read the mail")) == "Read the mail · in 9h, at 18:00",
      "no label: the prompt's words")
    #expect(said(Self.prompt("1", label: "Check", nextDue: "soon")) == "Check", "no time to say")
    #expect(ReminderLook.rowID(stamp: "s", id: "1") == "reminder-row:s:1")
  }

  @Test func theDetailSaysWhenItLastRan() {
    #expect(ReminderLook.lastRanText(Self.prompt("1"), timeZone: Self.sydney) == "Not yet")
    #expect(
      ReminderLook.lastRanText(
        Self.prompt("1", lastRan: "2026-12-02T09:00:00+11:00"), timeZone: Self.sydney)
        == "Wed 2 Dec 09:00")
    #expect(
      ReminderLook.lastRanText(
        Self.prompt("1", lastRan: "2026-12-01T22:00:00.250Z"), timeZone: Self.sydney)
        == "Wed 2 Dec 09:00", "fractional seconds, UTC")
  }

  @Test func cancelWaitsForTheHubToOfferIt() {
    let harness = harness()
    #expect(!harness.canCancelReminders, "nothing offered before the hello")
    #expect(harness.cancelReminder(Self.prompt("1"), location: "tools/a") == EmergencyStatus.notSent)
  }

  @Test func theDemoSendsItsRemindersAsTheWireCarriesThem() {
    let prompts = DemoWindows.scheduledPrompts().compactMap { ScheduledPrompt(object: $0) }
    #expect(prompts.count == 2, "every demo reminder decodes")
    #expect(prompts.allSatisfy { !$0.stamp.isEmpty && !$0.rowTime().isEmpty }, "under an agent, with a time")
  }

  @Test func theDemoCancelsAReminder() {
    let harness = DemoHarness(
      mac: DemoHarness.Mac(id: "demo-test", name: "Test Mac"), host: "test.local", port: 8899,
      root: "/Users/me/Development/test", token: "demo-test", schedule: { _, _ in })
    harness.scheduled = [("tools/a", [["id": "1", "stamp": "s"], ["id": "2", "stamp": "s"]])]
    let (status, _) = harness.answer(
      #"{"type":"reminder-cancel","microspace":"tools/a","stamp":"s","id":"1"}"#, client: nil)
    #expect(status == 204)
    #expect(harness.scheduled.first?.prompts.compactMap { $0["id"] as? String } == ["2"])
  }
}
