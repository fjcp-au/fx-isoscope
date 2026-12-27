import Foundation
import MacroHarness
import MacsSharedCore

/// The emergency provider's push buttons (em-isos-1; fx-microprotocol's
/// `docs/emergency-provider.md`; scopekit's `EmergencyPush`): `limited-emergency` offers
/// Emergency Provider for All, `emergency-over` Emergency Off for All. Sent as
/// `LimitsPushAnswer` sends Try now, on a one-shot client to the paired harness the push came
/// from. No unlock: like every phone emergency action, either is undone with the other.
/// scopekit has no `HarnessPushAction` for them, so the ids are the phone's own.
enum EmergencyPushAction: String, CaseIterable {
  case onForAll = "emergency-on-all"
  case offForAll = "emergency-off-all"

  var title: String {
    switch self {
    case .onForAll: EmergencyStatus.onForAllTitle
    case .offForAll: EmergencyStatus.offForAllTitle
    }
  }

  var icon: String {
    switch self {
    case .onForAll: "exclamationmark.triangle"
    case .offForAll: "arrow.uturn.backward.circle"
    }
  }

  /// Whether the action switches the agents to the provider.
  var on: Bool { self == .onForAll }

  /// The push category the action belongs to.
  var category: String {
    switch self {
    case .onForAll: EmergencyPush.limitedEmergency
    case .offForAll: EmergencyPush.emergencyOver
    }
  }

  /// The actions of a category, in the order they are drawn; none for any other.
  static func actions(forCategory category: String) -> [EmergencyPushAction] {
    allCases.filter { $0.category == category }
  }
}

enum EmergencyPushAnswer {
  /// How long a one-shot client stays after sending: the request is never answered, and
  /// scopekit posts it on a task of its own, so leaving at once could beat it to the harness.
  static let settle: Duration = .seconds(1)

  /// Sends the switch for all agents to each candidate in turn until one is reached.
  static func answer(
    _ action: EmergencyPushAction, candidates: [NotificationAnswer.Candidate],
    session: URLSession = .shared, settle: Duration = settle
  ) async -> NotificationAnswer.Outcome {
    guard !candidates.isEmpty else {
      return .notAnswered("This phone isn't paired with that window any more.")
    }
    var why = ""
    for candidate in candidates {
      let result = await HTTPHarnessTransport.once(
        baseURL: candidate.baseURL, token: candidate.token, session: session
      ) { client, _ -> Bool in
        let sent = client.setEmergency(action.on, scope: .all)
        if sent { try? await Task.sleep(for: settle) }
        return sent
      }
      switch result {
      case .failure(let failure): why = failure.message
      case .success(true): return .decided
      case .success(false): return .notAnswered("The harness wasn't asked.")
      }
    }
    return .notAnswered(why)
  }

  /// The quiet notification's title when a button wasn't taken.
  static let title = "Not switched"
}
