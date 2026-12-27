import Foundation

/// Each session's unsent text: what the user typed into its composer and didn't send stays with
/// the session when he leaves its screen (back to the list, another session, the app
/// backgrounded) and is there when he comes back. Sending empties the composer, which
/// drops it. Kept in the defaults beside the other per-session state, so a relaunch keeps
/// it too; the demo keeps it only while the app runs. Forgetting a window drops its
/// drafts.
///
/// An agent's draft is kept by its conversation once that's known, not its session id: a
/// relaunched FXMacroscope brings the agent back under another id, and the old id may name
/// another agent then. A session whose conversation isn't known yet keeps it by id, and it
/// moves to the conversation when that's known (the agent screen does it).
@MainActor
final class Drafts {
  private var texts: [String: String]
  private let defaults: UserDefaults?
  static let defaultsKey = "drafts"

  /// `defaults` nil keeps the drafts in memory only (the demo).
  init(defaults: UserDefaults?) {
    self.defaults = defaults
    texts =
      (defaults?.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:])
      .filter { !$0.value.isEmpty }
  }

  /// A session's draft: its conversation's when `conversation` is given (setting it lets
  /// go of any kept by the session's id), else the session's own.
  subscript(ref: HarnessSessionRef, conversation conversation: String? = nil) -> String {
    get { texts[Self.key(ref, conversation)] ?? "" }
    set {
      if conversation != nil { set("", at: Self.key(ref, nil)) }
      set(newValue, at: Self.key(ref, conversation))
    }
  }

  /// Drops every draft of a forgotten window.
  func forget(pairing: UUID) {
    let prefix = pairing.uuidString + "/"
    let before = texts.count
    texts = texts.filter { !$0.key.hasPrefix(prefix) }
    if texts.count != before { save() }
  }

  private func set(_ text: String, at key: String) {
    guard texts[key, default: ""] != text else { return }
    texts[key] = text.isEmpty ? nil : text
    save()
  }

  private func save() {
    defaults?.set(texts, forKey: Self.defaultsKey)
  }

  /// `PAIRING/s3` for a session, `PAIRING/c/STAMP` for a conversation (ids never hold `/`).
  private static func key(_ ref: HarnessSessionRef, _ conversation: String?) -> String {
    guard let conversation else { return "\(ref.pairingID.uuidString)/\(ref.session)" }
    return "\(ref.pairingID.uuidString)/c/\(conversation)"
  }
}
