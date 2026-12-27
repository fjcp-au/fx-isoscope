import Foundation
import MacroHarness

/// Phone notifications (fx-macroharness 1.2.0, its protocol's "Phone notifications"): the
/// token's wording, the `fx` field of the pushes it gets, and which delivered
/// notifications are stale. The requests are `HarnessClient`'s typed calls.
enum PushWire {
  /// A device token as the harness takes it: lower-case hex.
  static func hex(_ token: Data) -> String {
    token.map { String(format: "%02x", $0) }.joined()
  }

  /// The notification category an approval's alert carries (`aps.category`), with its
  /// actions: Approve and Deny.
  static let approvalCategory = "approval"

  /// The category of an approval that offers the five-minute pass (fx-macroharness 1.128.0,
  /// behind its default-off setting): Approve, Approve for 5 Minutes and Deny. The harness
  /// picks it (no `read_pass_host`, not a `chrome-*` command), as iOS takes a notification's
  /// actions from its category alone; with the setting off every approval is `approval`.
  static let approvalTimedCategory = "approval-timed"

  /// The category of an ask with no buttons (a question, and Macromail's held mail): no
  /// actions, only the dismissal (UX wave 3, D2). Every category reports a dismissal
  /// (`customDismissAction`), which the phone sends to its harness as `dismiss`; iOS reports
  /// one only for a notification with a category, so the harness must name this one for a
  /// question's alert and the mover's.
  static let questionCategory = "question"
}

/// The answer to an approval from its notification: its action's identifier is the
/// decision's wire name. `readPass` is the card's "Approve reads" (the Chrome read pass,
/// `r`), never a notification action: only an approval that offered it takes it.
/// `fiveMinutes` is "Approve for 5 Minutes" (`5`, scopekit 6.26.0), an action of the
/// `approval-timed` category only.
enum ApprovalDecision: String, Sendable, CaseIterable {
  case approve, deny
  case readPass = "read-pass"
  case fiveMinutes = "five-minutes"

  /// The same answer as the harness protocol names it.
  var harnessDecision: HarnessDecision {
    switch self {
    case .approve: .approve
    case .deny: .deny
    case .readPass: .readPass
    case .fiveMinutes: .fiveMinutes
    }
  }

  /// The action that was tapped, if it's one of these.
  init?(action: String) { self.init(rawValue: action) }
}

/// Which APNs a token is for: `sandbox` for a development-signed build, `production`
/// otherwise. Read from Info.plist's `FXAPSEnvironment`, which is the entitlement's
/// `aps-environment` (one build setting, `APS_ENVIRONMENT`, sets both).
enum PushEnvironment: String, Sendable {
  case sandbox, production

  /// The entitlement's value (`development` or `production`) as the harness names it.
  init(apsEnvironment: String?) {
    self = apsEnvironment == "production" ? .production : .sandbox
  }

  static var current: PushEnvironment {
    PushEnvironment(apsEnvironment: Bundle.main.object(forInfoDictionaryKey: "FXAPSEnvironment") as? String)
  }
}

/// A push's own field, `fx`: the harness and the session it's about.
struct PushPayload: Equatable, Sendable {
  /// The harness's macrospace root; nil for an anonymous harness.
  var root: String?
  var anonymous: Bool
  /// The Mac's `hello.host.id`, when the harness knew it.
  var host: String?
  var session: String
  var kind: String?
  var location: String?
  /// The agent's conversation stamp.
  var conversation: String?
  /// The session's ask ended: a background push, or (to a phone that registered
  /// `ended-alert`) the quiet end alert, "Answered on the Mac" or "Dismissed", which is
  /// never shown while the app is in front and is tidied at the next open or wake.
  var ended: Bool
  /// The badge the push set (`aps.badge`).
  var badge: Int?
  /// The ask's id (fx-macroharness 1.8.0): an approval's or a question's, opaque; what
  /// `decide` and `dismiss` name.
  var ask: String?
  /// The audit entry an alert or crash push is about (`fx.audit.seq`, fx-macroharness's
  /// surfacing): such a push names no session, and its tap opens the Audit trail there.
  var auditSeq: Int?

  /// The payload of a notification's `userInfo`; nil when it isn't one of a harness's.
  init?(userInfo: [AnyHashable: Any]) {
    self.init(userInfo: userInfo, needsSession: true)
  }

  /// The harness a push came from, with or without a session: a `limited` push and a
  /// gathered `cold-resume` one name none (their agents and gates carry theirs), so
  /// `session` is empty. For finding the pairing to answer through, never for tidying.
  init?(harnessOf userInfo: [AnyHashable: Any]) {
    self.init(userInfo: userInfo, needsSession: false)
  }

  private init?(userInfo: [AnyHashable: Any], needsSession: Bool) {
    guard let fx = userInfo["fx"] as? [String: Any],
      let harness = fx["harness"] as? [String: Any]
    else { return nil }
    let session = fx["session"] as? String ?? ""
    guard !needsSession || !session.isEmpty else { return nil }
    anonymous = harness["anonymous"] as? Bool ?? false
    root = anonymous ? nil : harness["root"] as? String
    guard anonymous || root != nil else { return nil }
    host = harness["host"] as? String
    self.session = session
    kind = fx["kind"] as? String
    location = fx["location"] as? String
    conversation = fx["conversation"] as? String
    ended = fx["ended"] as? Bool ?? false
    badge = (userInfo["aps"] as? [String: Any])?["badge"] as? Int
    ask = (fx["ask"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    auditSeq = (fx["audit"] as? [String: Any])?["seq"] as? Int
  }

  /// Whether a harness with this `root`, `anonymous` and Mac is the one the push came from:
  /// the same root (or both anonymous) on the same Mac. The Mac is checked only when both
  /// know it (an older harness names none). A harness not yet heard from this launch passes
  /// what its pairing kept from its last `hello`.
  func matches(root: String?, anonymous: Bool, host: String?) -> Bool {
    if let mine = self.host, let theirs = host, mine != theirs { return false }
    if self.anonymous || anonymous { return self.anonymous && anonymous }
    return self.root == root
  }

  /// Whether `other` is about the same session of the same harness: an ended ask takes
  /// away its notifications.
  func isSameSession(as other: PushPayload) -> Bool {
    session == other.session
      && other.matches(root: root, anonymous: anonymous, host: host)
  }
}

/// Which delivered notifications to take away as the app opens (iOS may delay or drop
/// the background push that would have): those whose harness is online and listed, and
/// whose session is gone or no longer asking (`needsAttention`).
enum PushTidy {
  /// `asking` says, for a notification's payload, whether its session still asks: true or
  /// false when its harness knows, nil when it can't say yet (not matched, not listed).
  /// A quiet end alert (`fx.ended`, the push's `ended-alert`) is always stale: it only says
  /// how the ask ended, and goes at the next open or wake.
  static func stale(
    _ delivered: [(id: String, payload: PushPayload)], asking: (PushPayload) -> Bool?
  ) -> [String] {
    delivered.filter { $0.payload.ended || asking($0.payload) == false }.map(\.id)
  }

  /// What the app's open does about the notifications and the icon's badge: the stale ones
  /// go, and the badge is what really waits on the user (`waiting`, known while every harness
  /// is connected and has listed), else the delivered notifications left. Always one: with
  /// nothing delivered and nothing waiting it is 0, so a badge a lost "ended" push left
  /// behind goes (1.115.2).
  static func outcome(
    _ delivered: [(id: String, payload: PushPayload)], asking: (PushPayload) -> Bool?,
    waiting: Int?
  ) -> (remove: [String], badge: Int) {
    let stale = Self.stale(delivered, asking: asking)
    return (stale, max(0, waiting ?? delivered.count - stale.count))
  }
}
