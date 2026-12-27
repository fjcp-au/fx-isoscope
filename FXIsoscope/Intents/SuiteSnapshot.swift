import Foundation
import MacroHarness
import MacsShared
import MacsSharedCore

/// What Siri and Shortcuts know of the suite: each paired window's agent sessions and
/// their states, read headless (`SuiteReader`), and the sentence that says it. Counts and
/// states only: never a session's content (`docs/siri-proposal.md`).
struct SuiteSnapshot: Equatable, Sendable {
  /// One agent session, with what it takes to open it from the app.
  struct Session: Equatable, Sendable, Identifiable {
    var pairingID: UUID
    var session: String
    /// The conversation's short name (or `Agent session s3` before MICA has said it).
    var title: String
    var status: SessionStatusKind
    var window: String
    /// What a notification's tap matches the window by (`PushPayload.matches`).
    var root: String?
    var anonymous: Bool
    var host: String?
    var conversation: String?
    /// The microspace holding the session (the list's `location`), which a history
    /// request names; empty when unknown.
    var location: String = ""
    /// The gate open now (`prompt`, `approve`, `reply`, `shell`); nil while MICA works.
    var gate: String?

    /// A harness numbers its sessions from `s1` each time it starts, so the conversation
    /// is part of the identity: an id names one conversation, never whichever took the number.
    var id: String { "\(pairingID.uuidString)/\(session)/\(conversation ?? "")" }

    /// Waiting on the user: an open question or approval.
    var needsAttention: Bool { status == .approval || status == .waiting }
  }

  /// One paired window.
  struct Window: Equatable, Sendable, Identifiable {
    var pairingID: UUID
    var name: String
    var sessions: [Session]
    /// False when the Mac, or its harness, didn't answer.
    var reachable: Bool
    var id: UUID { pairingID }
  }

  var windows: [Window]
  /// How many windows are paired, including those with no token on this phone.
  var pairedCount: Int

  var sessions: [Session] { windows.flatMap(\.sessions) }

  var working: Int { sessions.filter { $0.status == .working || $0.status == .starting }.count }
  var waiting: Int { sessions.filter(\.needsAttention).count }
  var idle: Int { sessions.filter { $0.status == .idle }.count }
  var unreachable: Int { windows.filter { !$0.reachable }.count }

  // MARK: The sentence

  /// The one line Siri speaks: counts and states, then the usage level when the app last
  /// knew one, then any window that didn't answer.
  func sentence(usage: UsageMemory.Level? = nil) -> String {
    if pairedCount == 0 { return "No windows are paired yet. Open FXIsoscope to pair one." }
    var parts: [String] = []
    if sessions.isEmpty {
      parts.append(unreachable == windows.count ? "" : "No agents are active.")
    } else {
      var counts: [String] = []
      if working > 0 { counts.append("\(working) working") }
      if waiting > 0 { counts.append("\(waiting) waiting on you") }
      if idle > 0 { counts.append("\(idle) idle") }
      let other = sessions.count - working - waiting - idle
      if other > 0 { counts.append("\(other) other") }
      parts.append(counts.joined(separator: ", ") + ".")
    }
    if let usage { parts.append(usage.sentence) }
    switch unreachable {
    case 0: break
    case windows.count where windows.count == 1: parts.append("Its window couldn't be reached.")
    case windows.count: parts.append("None of the windows could be reached.")
    case 1: parts.append("One window couldn't be reached.")
    default: parts.append("\(unreachable) windows couldn't be reached.")
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " ")
  }
}
