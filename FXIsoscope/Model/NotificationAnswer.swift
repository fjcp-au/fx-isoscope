import Foundation
import MacroHarness
import MacsSharedCore

/// Approve, Approve for 5 Minutes and Deny on an approval's notification (phase 2 of phone notifications, arch's
/// `docs/phone-notifications-design.md`; fx-macroharness 1.8.0's `decide`): the app may be
/// woken in the background with no screen and no connection, so the answer goes on a
/// client of its own (`HTTPHarnessTransport.once`), to the paired harness the push names,
/// for exactly the ask it names.
enum NotificationAnswer {
  /// How it went.
  enum Outcome: Equatable, Sendable {
    /// The harness took it (`decided`): the notification goes.
    case decided
    /// It wasn't answered, and why, in the user's words: said in a quiet notification.
    case notAnswered(String)
  }

  /// Where a paired harness is, and its token.
  struct Candidate: Equatable, Sendable {
    var baseURL: URL
    var token: String
    /// Its last `hello` offered `dismiss` (`Pairing.features`).
    var dismisses = false
  }

  /// The pairings that may be the push's harness, by what each kept from its last `hello`
  /// (`PushPayload.matches`), with their tokens; pairings with no token are left out.
  static func candidates(
    for payload: PushPayload, pairings: [Pairing], tokens: [UUID: String]
  ) -> [Candidate] {
    pairings.compactMap { pairing in
      guard
        payload.matches(
          root: pairing.root, anonymous: pairing.anonymous ?? false, host: pairing.host?.id),
        let secret = tokens[pairing.id]
      else { return nil }
      return Candidate(
        baseURL: pairing.baseURL, token: secret,
        dismisses: pairing.offers(HarnessFeature.dismiss))
    }
  }

  /// How an approval notification's button goes, by whether the push carries choices.
  enum Route: Equatable, Sendable {
    /// A plain approval: the decision as it is.
    case plain
    /// A gate with choices: this choice instead (Deny is its cancel choice).
    case choice(String)
    /// Not sent, and why in the user's words.
    case refuse(String)
  }

  /// The route of `decision` on a push with `choices` (`fx.choices`, a gate such as the
  /// cold-resume one): Approve (or a pass) must never answer `y`, which a harness takes as
  /// the default (Send, a costly re-read), so it is refused with a pointer to the app's
  /// choice buttons; Deny is the gate's cancel choice. Without choices, plain.
  static func route(_ decision: ApprovalDecision, choices: ApprovalChoices?) -> Route {
    guard let choices else { return .plain }
    if decision == .deny, let cancel = choices.cancelChoice { return .choice(cancel.id) }
    return .refuse("It offers choices: open FXIsoscope to choose.")
  }

  /// Sends `decision` for the payload's ask, to each candidate in turn until one answers:
  /// a harness's refusal is final, a failed connection tries the next. With `choices`, as
  /// `route` says.
  static func answer(
    _ decision: ApprovalDecision, for payload: PushPayload, choices: ApprovalChoices? = nil,
    candidates: [Candidate], session: URLSession = .shared
  ) async -> Outcome {
    guard let ask = payload.ask else {
      return .notAnswered("The notification didn't say which approval it was.")
    }
    let route = route(decision, choices: choices)
    if case .refuse(let why) = route { return .notAnswered(why) }
    guard !candidates.isEmpty else {
      return .notAnswered("This phone isn't paired with that window any more.")
    }
    var why = ""
    for candidate in candidates {
      let result = await HTTPHarnessTransport.once(
        baseURL: candidate.baseURL, token: candidate.token, session: session
      ) { client, _ -> HarnessDecideOutcome in
        if case .choice(let id) = route {
          return await client.decide(session: payload.session, ask: ask, choice: id)
        }
        return await client.decide(
          session: payload.session, ask: ask, decision: decision.harnessDecision)
      }
      switch result {
      case .success(.notReached(let reason)): why = reason
      case .success(let decided): return outcome(decided)
      case .failure(let failure): why = failure.message
      }
    }
    return .notAnswered(why)
  }

  /// A notification swiped away (its category's `customDismissAction`): `dismiss` for the
  /// push's ask (Macromail's is `held`), so it goes from the other devices too
  /// (fx-macroharness's "Dismissing"). Sent only to a candidate whose harness offered
  /// `dismiss` when last heard: the background client hears no `hello`, so
  /// `HarnessClient.dismiss` (which checks it) would refuse, and the request is sent as it
  /// is. Best effort: a refusal (a stale ask) or no harness reached does nothing; true when
  /// a harness took it.
  @discardableResult
  static func dismiss(
    _ payload: PushPayload, candidates: [Candidate], session: URLSession = .shared
  ) async -> Bool {
    guard !payload.ended, let ask = dismissedAsk(payload) else { return false }
    for candidate in candidates where candidate.dismisses {
      let result = await HTTPHarnessTransport.once(
        baseURL: candidate.baseURL, token: candidate.token, session: session
      ) { client, _ in
        await client.request(.dismiss(session: payload.session, ask: ask))
      }
      switch result {
      case .success(let reply):
        // Anything but `dismissed` is a refusal: a stale dismissal does nothing.
        if case .dismissed = reply { return true }
        return false
      case .failure: continue  // not reached: try the next
      }
    }
    return false
  }

  /// The ask a dismissal names: the push's `fx.ask`, or `held` for Macromail's mover.
  static func dismissedAsk(_ payload: PushPayload) -> String? {
    if let ask = payload.ask { return ask }
    return payload.kind == "mover" ? "held" : nil
  }

  /// A harness's outcome as ours: `decided`, or why not in the user's words. A refusal is
  /// final (the caller stops there); `notReached` is said as it is.
  static func outcome(_ outcome: HarnessDecideOutcome) -> Outcome {
    if outcome.isDecided { return .decided }
    if case .unexpected = outcome {
      return .notAnswered("The harness's answer didn't make sense — is FXIsoscope up to date?")
    }
    return .notAnswered(outcome.failureWords ?? "")
  }

  /// The quiet notification's title.
  static func title(_ decision: ApprovalDecision) -> String {
    switch decision {
    case .approve, .readPass, .fiveMinutes: "Not approved"
    case .deny: "Not denied"
    }
  }
}
