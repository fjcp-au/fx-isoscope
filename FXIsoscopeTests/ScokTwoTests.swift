import Foundation
import MacroHarness
import MacsRemoteAPI
import MacsShared
import MacsSharedCore
import MicroProtocol
import Testing

@testable import FXIsoscope

/// What the scok 2.x move added: decide by `ask`, pause as `MicaInput.pause`, the harness's
/// own lines, and the usage gauge from connect.
@MainActor
struct ScokTwoTests {
  final class Sent: @unchecked Sendable {
    var payloads: [String] = []
    var requests: [HarnessRequest] = []
    var asks: [(String, ApprovalDecision)] = []
    /// The words the fake harness refuses a decide with; nil takes it.
    var refusal: String?
  }

  private func watch(withAsk: Bool, features: [String] = [], sent: Sent = Sent())
    -> (HarnessAgentWatch, Sent)
  {
    let decide: HarnessAgentWatch.DecideByAsk = { @Sendable ask, decision in
      sent.asks.append((ask, decision))
      return sent.refusal
    }
    let calls = HarnessSessionCalls(
      queue: { _, _ in .success("q1") },
      unqueue: { _, _ in .success(()) },
      pause: { session in
        sent.requests.append(.pause(session: session))
        return .success(())
      })
    let watch = HarnessAgentWatch(
      session: "s1", calls: calls,
      decideByAsk: withAsk ? decide : nil,
      sendInput: { payload, _ in sent.payloads.append(payload) })
    watch.attached()
    let hello =
      #"{"type":"hello","protocol":1,"version":"1.109.0","features":[\#(features.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    for line in [hello] { watch.receive(.event(session: "s1", payload: line)) }
    return (watch, sent)
  }

  private func feed(_ watch: HarnessAgentWatch, _ lines: [String]) {
    for line in lines { watch.receive(.event(session: "s1", payload: line)) }
  }

  private static let approve = #"{"type":"approve","command":"run-shell: ls","detail":"{}","ask":"a-7"}"#
  private static let question = #"{"type":"reply","request":"which?","ask":"q-1"}"#
  private static let prompt =
    #"{"type":"prompt","percent":12,"marker":"","provider":"claude","conversation":"101010"}"#

  // MARK: Decide by ask

  @Test func aPlainYesGoesByTheAsksId() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.decide("y"))
    #expect(await eventually { sent.asks.count == 1 })
    #expect(sent.asks.first?.0 == "a-7")
    #expect(sent.asks.first?.1 == .approve)
    #expect(sent.payloads.isEmpty, "no raw input as well")
  }

  @Test func aNoGoesByTheAsksIdAsADeny() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.decide("n"))
    #expect(await eventually { sent.asks.count == 1 })
    #expect(sent.asks.first?.1 == .deny)
  }

  @Test func aCommentKeepsTheOldWay() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.decide("y", comment: "carefully"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.asks.isEmpty)
  }

  @Test func anApprovalWithNoAskKeepsTheOldWay() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [#"{"type":"approve","command":"run-shell: ls","detail":"{}"}"#])
    #expect(watch.decide("y"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.asks.isEmpty)
  }

  @Test func aQuestionIsAnsweredThroughTheSessionNotDecide() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.question])
    #expect(watch.transcript.gateAsk == "q-1")
    watch.decide("y")
    try? await Task.sleep(for: .milliseconds(200))
    #expect(sent.asks.isEmpty, "maha documents decide for approvals only")
  }

  // MARK: The five-minute pass by ask (1.139.0, fx-macroharness 1.128.0)

  @Test func aFiveMinutePassGoesByTheAsksId() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.decide("5"))
    #expect(await eventually { sent.asks.count == 1 })
    #expect(sent.asks.first?.0 == "a-7")
    #expect(sent.asks.first?.1 == .fiveMinutes)
    #expect(sent.payloads.isEmpty, "no raw 5 as well: it could land on the next gate")
  }

  @Test func aFiveMinutePassWithACommentKeepsTheOldWay() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.decide("5", comment: "for the release"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.asks.isEmpty)
  }

  @Test func aFiveMinutePassIsNeverSentAtAChromeCall() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: nil)])
    #expect(!watch.decide("5"))
    try? await Task.sleep(for: .milliseconds(200))
    #expect(sent.asks.isEmpty)
    #expect(sent.payloads.isEmpty)
    #expect(watch.transcript.gate != nil, "the approval is still open")
  }

  /// An older harness knows no `five-minutes` ("unknown variant"): its words are said, and
  /// nothing is taken as a deny.
  @Test func anOlderHarnesssRefusalIsSaidNotTakenAsADeny() async {
    let refusal = "unknown variant `five-minutes`, expected one of `approve`, `deny`, `read-pass`"
    let sent = Sent()
    let watch = HarnessAgentWatch(
      session: "s1",
      calls: HarnessSessionCalls(
        queue: { _, _ in .success("q1") }, unqueue: { _, _ in .success(()) },
        pause: { _ in .success(()) }),
      decideByAsk: { @Sendable ask, decision in
        sent.asks.append((ask, decision))
        return refusal
      },
      sendInput: { payload, _ in sent.payloads.append(payload) })
    watch.attached()
    feed(watch, [#"{"type":"hello","protocol":1,"version":"1.109.0","features":[]}"#, Self.approve])
    #expect(watch.decide("5"))
    #expect(await eventually { watch.transcript.entries.contains { $0.content == .status("Not sent: \(refusal).") } })
    #expect(sent.asks.map(\.1) == [.fiveMinutes])
    #expect(sent.payloads.isEmpty, "no deny, and no raw answer sent after it")
  }

  // MARK: The Chrome read pass (scopekit 6.16.0)

  private static func chromeApprove(host: String?) -> String {
    let field = host.map { #","read_pass_host":"\#($0)""# } ?? ""
    return
      #"{"type":"approve","command":"chrome-read-unsandboxed: https://docs.rs/serde","detail":"{}","ask":"a-9"\#(field)}"#
  }

  @Test func theCardOffersTheReadPassInPlaceOfFiveMinutes() {
    let (watch, _) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: "docs.rs")])
    let offer = watch.transcript.approvalOffer
    #expect(offer?.readPassTitle == "Approve reads on docs.rs")
    #expect(offer?.offersFiveMinutes == false)
  }

  @Test func aReadPassWithNoHostToNameIsApproveReads() {
    let (watch, _) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: "")])
    #expect(watch.transcript.approvalOffer?.readPassTitle == "Approve reads")
    #expect(watch.transcript.approvalOffer?.offersFiveMinutes == false)
  }

  @Test func anApprovalWithNoReadPassOffersFiveMinutesAndNoReads() {
    let (watch, _) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(watch.transcript.approvalOffer?.readPassTitle == nil)
    #expect(watch.transcript.approvalOffer?.offersFiveMinutes == true)
  }

  /// The card's rule (scopekit 6.26.0): a `chrome-*` call with no read pass offers no
  /// five-minute pass either, as MICA opens none for it.
  @Test func aChromeCallWithNoReadPassOffersNoFiveMinutes() {
    let (watch, _) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: nil)])
    let offer = watch.transcript.approvalOffer ?? ApprovalOffer()
    #expect(offer.readPassTitle == nil)
    guard case .approve(let command, _)? = watch.transcript.gate else {
      Issue.record("expected an open approval")
      return
    }
    #expect(command.hasPrefix("chrome-"), "the gate's own command, as the card passes it")
    #expect(!offer.offersFiveMinutes(command: command))
    let (other, _) = self.watch(withAsk: true)
    feed(other, [Self.approve])
    guard case .approve(let shell, _)? = other.transcript.gate else {
      Issue.record("expected an open approval")
      return
    }
    #expect((other.transcript.approvalOffer ?? ApprovalOffer()).offersFiveMinutes(command: shell))
  }

  // MARK: The gate's own word on five minutes (110916, scopekit's `five_minutes`)

  private static func approve(command: String, fiveMinutes: Bool?) -> String {
    let field = fiveMinutes.map { #","five_minutes":\#($0)"# } ?? ""
    return #"{"type":"approve","command":"\#(command)","detail":"{}","ask":"a-5"\#(field)}"#
  }

  /// The gate says a `5` opens no pass (a tool's own y/N, say): no button, and a `5` is never sent.
  @Test func aGateThatSaysNoFiveMinutesOffersNone() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve(command: "run-shell: ls", fiveMinutes: false)])
    #expect(watch.transcript.approvalOffer?.fiveMinutes == false)
    #expect(watch.transcript.approvalOffer?.offersFiveMinutes == false)
    #expect(!watch.decide("5"))
    try? await Task.sleep(for: .milliseconds(200))
    #expect(sent.asks.isEmpty)
    #expect(watch.transcript.gate != nil, "the approval is still open")
  }

  /// The gate's word wins over the command's look: `true` offers it where the fallback would not.
  @Test func aGateThatSaysFiveMinutesOffersIt() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve(command: "remember --- /remember today", fiveMinutes: true)])
    #expect(watch.decide("5"))
    #expect(await eventually { sent.asks.count == 1 })
    #expect(sent.asks.first?.1 == .fiveMinutes)
  }

  /// An older micro harness sends no mark: a tool's own line (`tool --- /line`) offers no pass,
  /// as fx-macroharness's own rule says.
  @Test func withNoMarkAToolsOwnLineOffersNoFiveMinutes() {
    let (watch, _) = watch(withAsk: true)
    feed(watch, [Self.approve(command: "remember --- /remember today", fiveMinutes: nil)])
    let offer = watch.transcript.approvalOffer ?? ApprovalOffer()
    #expect(!offer.offersFiveMinutes(command: "remember --- /remember today"))
    #expect(offer.offersFiveMinutes(command: "run-shell: ls"))
    #expect(!offer.offersFiveMinutes(command: "set-pacing: finish"))
  }

  /// A harness that refuses the click puts the card back (6 Dec: the click was lost).
  @Test func aRefusedFiveMinutesBringsTheApprovalBack() async {
    let sent = Sent()
    sent.refusal = "the approval opens no five-minute pass"
    let (watch, _) = watch(withAsk: true, sent: sent)
    feed(watch, [Self.approve(command: "run-shell: ls", fiveMinutes: true)])
    #expect(watch.decide("5"))
    #expect(await eventually { watch.transcript.gate != nil && sent.asks.count == 1 })
    guard case .approve(let command, _)? = watch.transcript.gate else {
      Issue.record("the approval should be open again")
      return
    }
    #expect(command == "run-shell: ls")
  }

  @Test func theReadPassGoesByTheAsksIdAsAReadPass() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: "docs.rs")])
    #expect(watch.decide("r"))
    #expect(await eventually { sent.asks.count == 1 })
    #expect(sent.asks.first?.0 == "a-9")
    #expect(sent.asks.first?.1 == .readPass)
    #expect(sent.payloads.isEmpty, "no raw input as well")
    #expect(watch.transcript.gate == nil)
  }

  @Test func aReadPassIsNeverSentWhereItWasNotOffered() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.approve])
    #expect(!watch.decide("r"))
    try? await Task.sleep(for: .milliseconds(200))
    #expect(sent.asks.isEmpty)
    #expect(sent.payloads.isEmpty)
    #expect(watch.transcript.gate != nil, "the approval is still open")
  }

  @Test func aReadPassWithACommentKeepsTheOldWay() async {
    let (watch, sent) = watch(withAsk: true)
    feed(watch, [Self.chromeApprove(host: "docs.rs")])
    #expect(watch.decide("r", comment: "just reading"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.asks.isEmpty)
  }

  @Test func theReadPassDecideLineIsTheProtocols() throws {
    let line = HarnessRequest.decide(
      session: "s3", ask: "a-9", decision: ApprovalDecision.readPass.harnessDecision
    ).wireLine(req: "d")
    let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    #expect(object["decision"] == "read-pass")
  }

  // MARK: Pause

  @Test func pauseIsInputWhenTheMicaAcceptsIt() async {
    let (watch, sent) = watch(withAsk: false, features: ["pause"])
    feed(watch, [#"{"type":"title","activity":"idle"}"#, Self.prompt])
    #expect(watch.transcript.acceptsPause)
    #expect(watch.pause())
    #expect(await eventually { !sent.payloads.isEmpty })
    #expect(sent.payloads == [MicaInput.pause.wireLine])
    #expect(sent.requests.isEmpty, "not the harness's pause request")
  }

  @Test func pauseIsTheHarnessRequestWhenTheMicaLacksIt() async {
    let (watch, sent) = watch(withAsk: false)
    feed(watch, [#"{"type":"title","activity":"idle"}"#, Self.prompt])
    #expect(!watch.transcript.acceptsPause)
    #expect(watch.pause())
    #expect(await eventually { !sent.requests.isEmpty })
    #expect(sent.requests == [.pause(session: "s1")])
    #expect(sent.payloads.isEmpty)
  }

  // MARK: The harness's own lines

  @Test func aHarnessLineIsAQuietRowOfItsOwnKind() throws {
    let (watch, _) = watch(withAsk: false)
    feed(
      watch,
      [
        #"{"type":"entry","entry":{"kind":"user","seq":1,"at":"2026-11-15T00:00:00Z","text":"check macromail","origin":"mail"}}"#
      ])
    let entry = try #require(watch.transcript.entries.last)
    #expect(entry.content == .harnessLine("check macromail", origin: "mail"))
    let line = try #require(TranscriptRows.rows(of: watch.transcript).last?.line)
    #expect(line.label == "Note", "a note line, not the user's typing")
    #expect(line.detail == "check macromail")
  }

  // MARK: Usage from connect

  private static func limits(at observed: Int, used: Double) -> String {
    #"{"type":"usage-limits","source":"claude-subscription","observed_at":\#(observed),"status":"allowed","windows":[{"name":"five_hour","utilization":\#(used),"status":"allowed"}]}"#
  }

  @Test func theGaugeFillsFromTheConnectMessageBeforeAnySessionSpeaks() {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    #expect(harness.usageLimits.limits.isEmpty)
    harness.handle(.message(.usageLimits(payload: Self.limits(at: 1_794_390_060, used: 0.5))))
    harness.handle(.message(.usageLimits(payload: Self.limits(at: 1_794_390_000, used: 0.1))))
    #expect(harness.usageLimits.limits.count == 1)
    #expect(harness.usageLimits.limits["claude-subscription"]?.windows.first?.utilization == 0.5)
  }

  // MARK: Extra usage (isos-7)

  private static func spend(at fetched: Int, usedMinor: Int) -> String {
    #"{"type":"usage-spend","source":"claude-subscription","fetched_at":\#(fetched),"enabled":true,"used":{"amount_minor":\#(usedMinor),"currency":"USD","exponent":2},"capped":true,"limit":{"amount_minor":2000,"currency":"USD","exponent":2}}"#
  }

  @Test func theExtraUsageKeepsTheNewestSpendFromEitherWay() throws {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    #expect(harness.usageSpend.spends.isEmpty)
    let newer = try #require(
      MicaMessage(line: Self.spend(at: 1_795_755_600, usedMinor: 541)))
    guard case .usageSpend(let figures) = newer else {
      Issue.record("not a usage-spend")
      return
    }
    harness.handle(.message(.usageSpend(figures)))
    // An older set from a session's event never replaces it.
    harness.handle(
      .message(.event(session: "s1", payload: Self.spend(at: 1_795_752_000, usedMinor: 100))))
    #expect(harness.usageSpend.spends["claude-subscription"]?.used?.amountMinor == 541)
  }

  @Test func theExtraRowWaitsForASpendAndSaysLeftUnderTheCap() throws {
    let now = Date(timeIntervalSince1970: 1_795_755_660)
    #expect(
      UsageGaugeView.extraRow([:], source: "claude-subscription", providerReports: true, now: now)
        .state == .hidden)
    let figures = UsageSpend(
      source: "claude-subscription", fetchedAt: now.addingTimeInterval(-60), enabled: true,
      used: Money(amountMinor: 541, currency: "USD", exponent: 2), capped: true,
      limit: Money(amountMinor: 2000, currency: "USD", exponent: 2))
    let spends = ["claude-subscription": figures]
    let row = UsageGaugeView.extraRow(
      spends, source: "claude-subscription", providerReports: nil, now: now)
    #expect(row.state == .capped)
    #expect(row.text.contains("left"))
    #expect(!row.text.lowercased().contains("balance"))
    #expect(
      UsageGaugeView.extraRow(spends, source: "claude-subscription", providerReports: false, now: now)
        .state == .hidden)
  }

  @Test func aSpendWithNoLimitsYetStillHasItsRow() {
    let now = Date(timeIntervalSince1970: 1_795_755_660)
    let figures = UsageSpend(
      source: "claude-subscription", fetchedAt: now, enabled: true,
      used: Money(amountMinor: 541, currency: "USD", exponent: 2), capped: false, limit: nil)
    let spends = ["claude-subscription": figures]
    #expect(UsageGaugeView.spendOnlySources([], spends: spends) == ["claude-subscription"])
    #expect(UsageGaugeView.spendOnlySources([], spends: [:]).isEmpty)
  }

  @Test func aProviderThatReportsNoneIsSaidSo() {
    let (watch, _) = watch(withAsk: false)
    #expect(watch.transcript.providerReportsUsageLimits == nil)
    feed(watch, [#"{"type":"provider-changed","name":"api","usage_limits":false}"#])
    #expect(watch.transcript.providerReportsUsageLimits == false)
    #expect(UsageGaugeView.placeholder(providerReports: false).contains("no usage figures"))
  }

  // MARK: A line refused on its way

  @Test func aLineRefusedOnItsWayIsShownNotLost() async {
    let sent = Sent()
    let watch = HarnessAgentWatch(
      session: "s1",
      sendInput: { payload, refused in
        sent.payloads.append(payload)
        refused("the session is gone")
      })
    watch.attached()
    feed(watch, [Self.prompt])
    _ = watch.submit("hello")
    // The refusal is a "Not sent" note, and the text comes back to the composer.
    #expect(await eventually { watch.transcript.returnedText?.text == "hello" })
  }
}
