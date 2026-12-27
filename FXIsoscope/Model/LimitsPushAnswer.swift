import Foundation
import MacroHarness
import MacsSharedCore

/// The buttons of the usage-limit and cold-resume pushes (fx-macroharness 1.141.0; scopekit
/// 7.5.0's `HarnessLimitsPush` and `HarnessPushAction`; arch's
/// `docs/2026-11-26-limits-and-cold-resume-design.md`, Part 5): sent as
/// `NotificationAnswer` sends Approve, on a one-shot client of its own, to the paired harness
/// the push came from (the app may be woken in the background, with nothing connected).
///
/// - `cold-resume`: Compact first, Send and Not now answer each gate the push names (its one
///   gate, or every entry of `fx.gates`) with `decide` and the choice. Not now is the decline:
///   it answers `cancel`, as a decline on a gate with choices means no choice made.
/// - `yes-no-cancel` (175825): Yes, No and Cancel answer an agent's `ask-yes-no` question the
///   same way, each with its choice id (`yes`, `no`, `cancel`); Cancel is the decline.
/// - `limited`: Try now starts the resume session and sends it a `resume-go` for each agent.
enum LimitsPushAnswer {
  /// Why a cold-resume button sends nothing, in the user's words; nil when it can send. A
  /// choice goes to the harness only when the push carries the gate's choices (so the harness
  /// knows choices: an older one ignores `choice` and takes a plain approve, turning Not now
  /// or Compact first into Send) and offers this one.
  static func refusal(_ action: HarnessPushAction, push: HarnessLimitsPush) -> String? {
    guard let choice = action.choiceID else { return "That button isn't a choice." }
    guard let choices = push.choices else { return "Open FXIsoscope to choose." }
    guard choices.choice(id: choice) != nil else {
      return "The approval doesn't offer \(action.title)."
    }
    guard !push.coldGates.isEmpty else {
      return "The notification didn't say which approval it was."
    }
    return nil
  }

  /// Sends a cold-resume button's choice for every gate, to each candidate in turn until one
  /// is reached: a harness's refusal is final, a failed connection tries the next.
  static func answer(
    _ action: HarnessPushAction, push: HarnessLimitsPush,
    candidates: [NotificationAnswer.Candidate], session: URLSession = .shared
  ) async -> NotificationAnswer.Outcome {
    if let why = refusal(action, push: push) { return .notAnswered(why) }
    guard !candidates.isEmpty else {
      return .notAnswered("This phone isn't paired with that window any more.")
    }
    let answers = push.answers(for: action)
    var why = ""
    for candidate in candidates {
      let result = await HTTPHarnessTransport.once(
        baseURL: candidate.baseURL, token: candidate.token, session: session
      ) { client, _ -> [HarnessDecideOutcome] in
        var outcomes: [HarnessDecideOutcome] = []
        for answer in answers {
          let outcome = await client.decide(
            session: answer.session, ask: answer.ask, choice: answer.choice)
          outcomes.append(outcome)
          if case .notReached = outcome { break }
        }
        return outcomes
      }
      switch result {
      case .failure(let failure): why = failure.message
      case .success(let outcomes):
        if case .notReached(let reason)? = outcomes.first { why = reason; continue }
        return outcome(outcomes, of: answers.count)
      }
    }
    return .notAnswered(why)
  }

  /// Every gate's outcome as one: `decided` when each was taken, else how many weren't and
  /// why (a gate answered elsewhere meanwhile is refused, and says so).
  static func outcome(_ outcomes: [HarnessDecideOutcome], of total: Int)
    -> NotificationAnswer.Outcome
  {
    let failed = outcomes.filter { !$0.isDecided }
    if failed.isEmpty, outcomes.count == total { return .decided }
    var words: [String] = []
    for failure in failed {
      if case .notAnswered(let why) = NotificationAnswer.outcome(failure), !words.contains(why) {
        words.append(why)
      }
    }
    let why = words.joined(separator: " ")
    let missing = total - outcomes.count + failed.count
    return total > 1 ? .notAnswered("\(missing) of \(total) weren't answered. \(why)") : .notAnswered(why)
  }

  /// Try now: starts the resume session and sends it a `resume-go` for each agent the push
  /// names, to each candidate in turn until one is reached. Nothing when the push doesn't
  /// offer it (`HarnessLimitsPush.offersTryNow`: the category's Try now shows on every
  /// `limited` push).
  static func tryNow(
    push: HarnessLimitsPush, candidates: [NotificationAnswer.Candidate],
    session: URLSession = .shared
  ) async -> NotificationAnswer.Outcome {
    let payloads = push.resumeGoPayloads
    guard !payloads.isEmpty else {
      return .notAnswered(
        push.ended ? "The limit has lifted already." : "There's nothing to try now.")
    }
    guard !candidates.isEmpty else {
      return .notAnswered("This phone isn't paired with that window any more.")
    }
    var why = ""
    for candidate in candidates {
      let result = await HTTPHarnessTransport.once(
        baseURL: candidate.baseURL, token: candidate.token, session: session
      ) { client, transport -> String? in
        let resume: HarnessSessionID
        switch await client.startResume() {
        case .success(let start): resume = start.session
        case .failure(let failure): return failure.message
        }
        // An accepted input gets no reply: wait for the POSTs, then see whether one was refused.
        let refusal = Refusal()
        for payload in payloads {
          client.sendInput(session: resume, payload: payload, refused: { refusal.set($0) })
        }
        await transport.inputsSettled()
        return refusal.message
      }
      switch result {
      case .failure(let failure): why = failure.message
      case .success(let refused?): return .notAnswered(refused)
      case .success(nil): return .decided
      }
    }
    return .notAnswered(why)
  }

  /// The quiet notification's title when a button wasn't taken.
  static func title(_ action: HarnessPushAction) -> String {
    action == .tryNow ? "Not tried" : "Not answered"
  }

  /// The words an `input` was refused with, set by the client's callback.
  private final class Refusal: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    var message: String? { lock.withLock { text } }
    func set(_ message: String) { lock.withLock { text = message } }
  }
}
