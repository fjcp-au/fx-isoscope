import MacroHarness
import MicroProtocol

/// The emergency provider in one window (fx-agents-arch `docs/2026-11-28-accounts-and-limits-design.md`,
/// em-isos-1): the providers its config names and how many agents run on one now, for the
/// gauge's red count and the all-agents actions (Emergency Provider for All, Emergency Off
/// for All) in the gauge, the Resuming view and the pushes. A plain value, so it is tested
/// without drawing it.
struct EmergencyStatus: Equatable {
  /// The emergency providers named: the `claude-accounts` line's, or failing that the ones the
  /// summaries and listings name. Empty: the feature is off, and no all-agents action shows.
  var providers: [String] = []
  /// The agents on the emergency provider now, active or not.
  var switched = 0

  static let onForAllTitle = "Emergency Provider for All"
  static let offForAllTitle = "Emergency Off for All"
  /// The badge on a switched agent's row and screen.
  static let badge = "emergency"
  /// Why a per-agent switch (Stop After This Turn, Carry On) wasn't sent; the menus have no
  /// per-agent emergency switch since harmonise isos-7, as on the Mac.
  static let notSent = "the Mac isn’t connected"
  static let noAddress =
    "the phone can’t name this agent: Macromail isn’t running on the Mac, or its microspace has no mail"

  /// Where a per-agent switch finds an agent session's agent: its microspace (the summary's
  /// `microspace`, else the session's location) and its conversation stamp; nil with neither
  /// summary nor session.
  static func target(_ summary: HarnessSessionSummary?, _ info: HarnessSessionInfo?)
    -> (location: String, stamp: String?)?
  {
    guard let location = summary?.microspace ?? info?.location else { return nil }
    return (location, summary?.conversation)
  }

  /// A per-agent switch: the address to send, or why it isn't sent (no mail code, so no
  /// address: `noAddress`).
  enum AgentSwitch: Equatable {
    case send(String)
    case refused(String)
  }

  static func agentSwitch(code: String?, stamp: String?) -> AgentSwitch {
    address(code: code, stamp: stamp).map(AgentSwitch.send) ?? .refused(noAddress)
  }

  /// The provider the count names: the first named.
  var provider: String? { providers.first }

  /// Emergency Provider for All is offered: a provider is named.
  var offersOn: Bool { !providers.isEmpty }
  /// Emergency Off for All is offered: some agent is switched.
  var offersOff: Bool { switched > 0 }
  /// Anything to show under the gauge.
  var shows: Bool { offersOn || offersOff }

  /// The gauge's red count, `3 on fireworks`; nil when no agent is switched.
  var count: String? {
    guard switched > 0 else { return nil }
    return "\(switched) on \(provider ?? Self.badge)"
  }

  /// The gauge's line: the red count, or `Emergency: fireworks` greyed while none is switched.
  var line: String? {
    if let count { return count }
    return provider.map { "Emergency: \($0)" }
  }

  /// The window's status from what the harness has said: `accounts` (the last
  /// `claude-accounts` line, nil before one), the live sessions with their summaries, and the
  /// listed conversations (the inactive ones' flags). An agent is counted once, by its
  /// microspace and conversation stamp, whether it is live, listed or both.
  static func make(
    accounts: ClaudeAccounts?, sessions: [HarnessSessionInfo],
    summaries: [HarnessSessionID: HarnessSessionSummary], conversations: [HarnessConversation]?
  ) -> EmergencyStatus {
    var named: [String] = accounts?.emergencyProviders ?? []
    var switched: Set<String> = []
    func name(_ provider: String?) {
      if let provider, !provider.isEmpty, !named.contains(provider) { named.append(provider) }
    }
    for info in sessions {
      guard let summary = summaries[info.session] ?? info.summary else { continue }
      guard info.kind == HarnessKinds.agent else { continue }
      if accounts == nil { name(summary.emergencyProvider) }
      if summary.emergency {
        switched.insert("\(info.location)|\(summary.conversation ?? info.session)")
      }
    }
    for item in conversations ?? [] where !item.copy && !item.lost {
      if accounts == nil { name(item.emergencyProvider) }
      if item.emergency { switched.insert("\(item.location)|\(item.stamp)") }
    }
    return EmergencyStatus(providers: named, switched: switched.count)
  }

  /// The address an `emergency-on` or `emergency-off` from the phone names one agent by:
  /// `CODE/STAMP` (the harness finds a conversation by its stamp); nil without the
  /// microspace's mail code, or with an empty stamp.
  static func address(code: String?, stamp: String?) -> String? {
    guard let code, !code.isEmpty, let stamp, !stamp.isEmpty else { return nil }
    return "\(code)/\(stamp)"
  }
}
