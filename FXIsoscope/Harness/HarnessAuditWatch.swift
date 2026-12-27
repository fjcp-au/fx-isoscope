import Foundation
import MacroHarness
import Observation
import FXLog

/// The phone watching the audit log through its harness (arch's
/// `docs/plans/2026-11-22-audit-log-design.md`; fx-microprotocol's `docs/audit-log.md`): the
/// `audit` session the harness serves itself, at the macrospace root.
///
/// - **Started, or joined, for the whole connection:** when the harness's `hello` lists the
///   kind, so the anchor is checked on every connection (the snapshot that comes with the
///   attach) and the Audit trail row's badge stays true, whether or not the trail is opened.
/// - **A refused report or seen mark is only logged** (`reportRefusal`): fire and forget,
///   never shown and never sent again.
/// - **No parsing here:** each `event` goes to scki's `AuditSession`, which keeps the
///   entries, the chain and the anchor's alarms, and asks for the hashes to verify.
@MainActor
@Observable
final class HarnessAuditWatch {
  let session: HarnessSessionID
  /// What the harness last said; owned by the connection, so the screens keep it across a
  /// watch made again (a new client).
  let audit: AuditSession
  /// The harness has answered the attach.
  private(set) var isAttached = false
  /// The session ended (the harness stopped serving it).
  private(set) var hasEnded = false
  /// Why the phone couldn't watch it (the attach was refused).
  private(set) var problem: String?
  /// Told when the harness says where the phone's nanoagent entries stand (the chain's
  /// `nanoSeq` first known or moved, or an `audit-nano` answered), with the refusal's detail
  /// when it refused a frame (`audit-error` `nano`).
  @ObservationIgnored var onNano: (@MainActor (_ refused: String?) -> Void)?

  init(session: HarnessSessionID, audit: AuditSession) {
    self.session = session
    self.audit = audit
  }

  func receive(_ message: HarnessMessage) {
    guard case .event(_, let payload) = message else { return }
    let before = audit.reportRefusal
    let answers = audit.nanoAnswers
    let refusals = audit.nanoRefusals
    let seq = audit.nanoSeq
    audit.receive(payload: payload)
    if let refusal = audit.reportRefusal, refusal != before {
      Self.logger.warning(
        "audit report refused (\(String(describing: refusal.kind))): \(refusal.detail)"
      )
    }
    if audit.nanoRefusals != refusals {
      // An empty detail is safe: scki's `NanoAuditRefusal` (7.1.1) skips only on a known
      // shape error; anything else, "" included, waits and sends again.
      onNano?(audit.reportRefusal?.detail ?? "")
    } else if audit.nanoAnswers != answers || audit.nanoSeq != seq {
      onNano?(nil)
    }
  }

  private static let logger = FXLog.Logger(category: "audit")

  func attached() {
    isAttached = true
    problem = nil
  }

  /// The harness no longer counts the phone among the watchers (a new client): the
  /// connection starts the session again, and its snapshot verifies the anchor again.
  func lostAttachment() {
    isAttached = false
  }

  func attachFailed(_ message: String) {
    problem = "Couldn't watch the audit log: \(message)."
  }

  /// The session is closed: nothing more can be asked for.
  func ended(_ exit: HarnessExit?) {
    hasEnded = true
    audit.disconnect()
  }
}

/// This iPhone's record of one window's audit log (`AuditAnchor`), in its own file per
/// pairing: Application Support `audit/<pairing id>.json`. It is the copy that counts (the
/// Mac's sits on the same disk as the log).
///
/// A file that doesn't decode is never written over: the anchor starts empty in memory,
/// `problem` says so, and nothing is saved until the user sets the damaged file aside
/// (`setAside`), so the evidence stays as it was.
@MainActor
@Observable
final class AuditAnchorFile {
  /// Where it is saved; nil saves nothing (a test that doesn't care).
  @ObservationIgnored let store: AuditAnchorStore?
  /// Why the saved record couldn't be read; nil when it could (or there was none).
  private(set) var problem: String?

  init(directory: URL?, pairing: UUID) {
    store = directory.map {
      AuditAnchorStore(url: $0.appendingPathComponent("\(pairing.uuidString).json"))
    }
  }

  /// Application Support `audit/`.
  nonisolated static var defaultDirectory: URL {
    let base =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("audit", isDirectory: true)
  }

  /// The saved record; an empty one when there is none, or when it is damaged (`problem`).
  func load() -> AuditAnchor {
    guard let store else { return AuditAnchor() }
    do {
      return try store.load()
    } catch {
      problem = Self.damaged
      return AuditAnchor()
    }
  }

  /// Saves the record, unless the saved one is damaged and still in place.
  func save(_ anchor: AuditAnchor) {
    guard let store, problem == nil else { return }
    try? FileManager.default.createDirectory(
      at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? store.save(anchor)
  }

  /// Moves the damaged file aside (kept beside it, with the time in its name) and saves
  /// `anchor` in its place from now on. A move that fails keeps `problem` (saying so) and
  /// saves nothing, so the evidence is never written over.
  func setAside(saving anchor: AuditAnchor, mover: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) {
    guard let store, problem != nil else { return }
    let stamp = Int(Date().timeIntervalSince1970)
    let aside = store.url.deletingPathExtension().appendingPathExtension("damaged-\(stamp).json")
    do {
      if FileManager.default.fileExists(atPath: store.url.path) { try mover(store.url, aside) }
    } catch {
      problem = Self.damaged + " Couldn't set it aside: \(error.localizedDescription)"
      return
    }
    problem = nil
    save(anchor)
  }

  static let damaged =
    "This iPhone's record of the audit log couldn't be read, so the log can't be checked against it."
}
