import Foundation
import MacroHarness
import MacsRemoteAPI
import MicroProtocol
import Testing

@testable import FXIsoscope

/// An approval that offers choices instead of yes and no (isos-5; fx-microprotocol 6.6.0, the
/// cold-resume gate): the card's buttons, the default first and Cancel last, each answering
/// with its choice's id; a plain approval keeps Approve and Deny.
@MainActor
struct ApprovalChoicesTests {
  final class Sent: @unchecked Sendable {
    var payloads: [String] = []
    var asks: [(String, ApprovalDecision)] = []
    var choices: [(String, String)] = []
  }

  private func watch(_ sent: Sent) -> HarnessAgentWatch {
    let calls = HarnessSessionCalls(
      queue: { _, _ in .success("q1") }, unqueue: { _, _ in .success(()) },
      pause: { _ in .success(()) })
    let watch = HarnessAgentWatch(
      session: "s1", calls: calls,
      decideByAsk: { @Sendable ask, decision in
        sent.asks.append((ask, decision))
        return nil
      },
      decideChoice: { @Sendable ask, choice in
        sent.choices.append((ask, choice))
        return nil
      },
      sendInput: { payload, _ in sent.payloads.append(payload) })
    watch.attached()
    watch.receive(
      .event(session: "s1", payload: #"{"type":"hello","protocol":1,"version":"1.150.0","features":[]}"#))
    return watch
  }

  private static let cold =
    #"{"type":"approve","command":"Resume after 3 h: the cache has gone cold","detail":"{}","ask":"a-1","choices":[{"id":"send","label":"Send"},{"id":"cancel","label":"Cancel"},{"id":"compact","label":"Compact first"},{"id":"clear","label":"Clear context"}],"default":"send"}"#

  @Test func theDefaultComesFirstAndCancelLast() throws {
    let watch = watch(Sent())
    watch.receive(.event(session: "s1", payload: Self.cold))
    let buttons = try #require(ApprovalChoiceButtons(watch.transcript.gateChoices)).buttons
    #expect(buttons.map(\.label) == ["Send", "Compact first", "Clear context", "Cancel"])
    #expect(buttons.map(\.isDefault) == [true, false, false, false])
    #expect(buttons.map(\.isCancel) == [false, false, false, true])
    #expect(ApprovalChoiceButtons.identifier("send") == "approval-choice-send")
  }

  @Test func aDefaultThatIsntFirstOnTheWireStillLeads() throws {
    let choices = try #require(
      MicaChoices(
        items: [MicaChoice(id: "a", label: "A"), MicaChoice(id: "b", label: "B")], defaultID: "b"))
    let buttons = try #require(ApprovalChoiceButtons(choices)).buttons
    #expect(buttons.map(\.id) == ["b", "a"])
    #expect(buttons.allSatisfy { !$0.isCancel }, "no cancel choice: no cancel button")
  }

  @Test func aPlainApprovalKeepsYesAndNo() {
    let watch = watch(Sent())
    watch.receive(
      .event(session: "s1", payload: #"{"type":"approve","command":"run-shell: ls","detail":"{}","ask":"a-2"}"#))
    #expect(watch.transcript.gateChoices == nil)
    #expect(ApprovalChoiceButtons(watch.transcript.gateChoices) == nil)
  }

  @Test func aChoiceAnswersWithItsIdAsRawInput() async {
    let sent = Sent()
    let watch = watch(sent)
    watch.receive(.event(session: "s1", payload: Self.cold))
    #expect(watch.decide("compact"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.payloads.first?.contains("compact") == true, "sent: \(sent.payloads)")
    #expect(sent.asks.isEmpty, "a choice has no decide-by-ask form")
    #expect(watch.transcript.gate == nil, "the gate is answered")
    #expect(watch.transcript.gateChoices == nil)
  }

  /// The latest summary's `pending` for the gate, carrying choices: this harness knows them.
  private static func knowing(ask: String = "a-1") -> HarnessSessionSummary {
    HarnessSessionSummary(
      pending: HarnessPendingApproval(
        command: "Resume after 3 h", ask: ask,
        choices: MicaChoices(items: [MicaChoice(id: "send", label: "Send")])))
  }

  @Test func aHarnessThatKnowsTheChoicesTakesItByDecide() async {
    let sent = Sent()
    let watch = watch(sent)
    watch.receive(.event(session: "s1", payload: Self.cold))
    watch.summaryChanged(Self.knowing())
    #expect(watch.decidesChoiceInHarness(ask: "a-1"))
    #expect(watch.decide("compact"))
    #expect(await eventually { sent.choices.count == 1 })
    #expect(sent.choices.first?.0 == "a-1")
    #expect(sent.choices.first?.1 == "compact")
    #expect(sent.payloads.isEmpty, "not as input as well")
    #expect(watch.transcript.gate == nil, "the gate is answered")
  }

  @Test func aHarnessThatHasntShownTheChoicesGetsThemAsInput() async {
    for summary in [
      HarnessSessionSummary(),
      HarnessSessionSummary(pending: HarnessPendingApproval(command: "Resume", ask: "a-1")),
      Self.knowing(ask: "a-9"),
    ] {
      let sent = Sent()
      let watch = watch(sent)
      watch.receive(.event(session: "s1", payload: Self.cold))
      watch.summaryChanged(summary)
      #expect(!watch.decidesChoiceInHarness(ask: "a-1"))
      #expect(watch.decide("compact"))
      #expect(await eventually { sent.payloads.count == 1 })
      #expect(sent.choices.isEmpty, "an older harness would take choice as approve: \(summary)")
    }
  }

  @Test func aChoiceWithACommentGoesAsInputEvenToAKnowingHarness() async {
    let sent = Sent()
    let watch = watch(sent)
    watch.receive(.event(session: "s1", payload: Self.cold))
    watch.summaryChanged(Self.knowing())
    #expect(watch.decide("compact", comment: "note"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.choices.isEmpty)
  }

  @Test func yesAndNoNeverAnswerAGateWithChoices() {
    for known in [false, true] {
      let sent = Sent()
      let watch = watch(sent)
      watch.receive(.event(session: "s1", payload: Self.cold))
      if known { watch.summaryChanged(Self.knowing()) }
      for answer in ["y", "n", "r", "5"] {
        #expect(!watch.decide(answer), "\(answer) would be taken as Send")
      }
      #expect(sent.asks.isEmpty)
      #expect(sent.payloads.isEmpty)
      #expect(sent.choices.isEmpty)
      #expect(watch.transcript.gateChoices != nil, "the gate stays open")
    }
  }

  @Test func theCardSaysChooseForAGateWithChoices() {
    #expect(ApprovalChoiceButtons.card(command: "ls", choices: nil).heading == "Approve?")
    let cold = ApprovalChoiceButtons.card(
      command: "ls", choices: MicaChoices(items: [MicaChoice(id: "send", label: "Send")]))
    #expect(cold.heading == "Choose")
    #expect(cold.text == "ls")
    #expect(!cold.plain)
  }

  @Test func theCardShowsAYesNoQuestionAsPlainText() {
    let yesNo = MicaChoices(items: [
      MicaChoice(id: "yes", label: "Yes"), MicaChoice(id: "no", label: "No"),
      MicaChoice(id: "cancel", label: "Cancel"),
    ])
    let card = ApprovalChoiceButtons.card(command: "ask-yes-no: Ship it?", choices: yesNo)
    #expect(card.heading == "Question")
    #expect(card.text == "Ship it?")
    #expect(card.plain)
  }

  @Test func aCommentRidesWithTheChoice() async {
    let sent = Sent()
    let watch = watch(sent)
    watch.receive(.event(session: "s1", payload: Self.cold))
    #expect(watch.decide("compact", comment: "note"))
    #expect(await eventually { sent.payloads.count == 1 })
    #expect(sent.payloads.first?.contains("compact: note") == true, "sent: \(sent.payloads)")
    #expect(sent.asks.isEmpty)
  }
}
