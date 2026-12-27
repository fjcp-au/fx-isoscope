import Foundation
import NanoChat
import FXLog

/// The nanoagents' audit record (arch's `docs/audit-trail-nanoagents-design.md`): what the user's
/// phone-side agents did, queued in scki's `NanoAuditOutbox` for every paired Mac's harness to
/// write into its audit log (`AppState.sendNanoAudit`). Sizes only for prompts and answers, a
/// title only when the user named the conversation; never a prompt's or an answer's text.
///
/// - **The answer's number:** one answer's entries (its prompt, tool calls, push question,
///   notification and end) share the conversation's id and this number, so the trail folds them
///   into one row. A retry takes a new number, so the cut-off try keeps its own row. The
///   numbers are kept per conversation in a file beside the queue, apart from the voice loop's
///   `answerNumber`.
/// - Only the app's own nanoagents have one (`NanoAgents.live` on the standard defaults): the
///   demo and the tests' nanoagents record nothing.
@MainActor
final class NanoAuditRecorder {
  let outbox: NanoAuditOutbox
  private let numbersFile: URL
  private var numbers: [String: Int]
  /// Told after each entry is queued, so the paired harnesses can send it.
  var onRecord: (@MainActor () -> Void)?

  init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    outbox = NanoAuditOutbox(
      file: directory.appendingPathComponent("outbox.json"), now: now, timeZone: timeZone,
      onSkip: { NanoAuditRecorder.logSkip(pairing: $0, entry: $1, detail: $2) })
    numbersFile = directory.appendingPathComponent("answers.json")
    numbers =
      (try? Data(contentsOf: numbersFile)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) }
      ?? [:]
  }

  /// Application Support `nano-audit/`, beside the conversations' `nano/` (NanoStore's own).
  static var defaultDirectory: URL {
    let base =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("nano-audit", isDirectory: true)
  }

  /// The next answer's number in a conversation, from 1; each try (a retry too) takes a new one.
  func nextAnswer(in nano: String) -> Int {
    let next = (numbers[nano] ?? 0) + 1
    numbers[nano] = next
    saveNumbers()
    return next
  }

  /// A conversation deleted: its count goes (its id is never used again).
  func forget(_ nano: String) {
    guard numbers.removeValue(forKey: nano) != nil else { return }
    saveNumbers()
  }

  /// Queues an entry (numbered and stamped by the outbox), then says so.
  func record(_ entry: NanoAuditEntry) {
    outbox.record(entry)
    onRecord?()
  }

  /// An entry a Mac's harness refused alone, skipped for that Mac (scki 7.1.1): the Mac's log
  /// shows the gap as `dropped`, so the phone's own log says which entry and why.
  nonisolated static func logSkip(pairing: String, entry: NanoAuditEntry, detail: String) {
    logger.warning(
      "nano audit entry \(entry.clientSeq) (\(entry.event), answer \(entry.answer)) skipped for \(pairing): \(detail)"
    )
  }

  private nonisolated static let logger = FXLog.Logger(category: "nano-audit")

  private func saveNumbers() {
    guard let data = try? JSONEncoder().encode(numbers) else { return }
    try? data.write(to: numbersFile, options: .atomic)
  }
}

/// A tool call's fields for the record: the path, the size of what was written or read (never
/// the content), `git-commit`'s message, and whether the commit was left waiting.
@MainActor
enum NanoAuditToolFields {
  static func entry(
    _ call: NanoToolCall, result: (text: String, isError: Bool), nano: String, answer: Int, title: String?
  ) -> NanoAuditEntry {
    let path = call.input["path"] as? String
    var bytes: Int?
    switch call.name {
    case RepoTools.Name.writeFile: bytes = (call.input["content"] as? String)?.utf8.count
    case RepoTools.Name.editFile: bytes = (call.input["new_string"] as? String)?.utf8.count
    case RepoTools.Name.readFile: bytes = result.isError ? nil : result.text.utf8.count
    default: bytes = nil
    }
    let message = call.name == RepoTools.Name.gitCommit ? call.input["message"] as? String : nil
    let waiting = call.name == RepoTools.Name.gitCommit && result.text.hasPrefix(WorkingCopyBridge.commitWaitingPrefix)
    return .toolCall(
      nano: nano, answer: answer, title: title, tool: auditName(call.name), path: path, bytes: bytes,
      message: message, ok: !result.isError, waiting: waiting)
  }

  /// The tool's name as the audit record has always written it (`write_file`, `git_commit`):
  /// scopekit's `AuditNanoAnswer.summary` counts files, commits and pushes by those names, so
  /// MICA's (`write-file`) would leave its "Did" line blank. Until scopekit takes both.
  static func auditName(_ tool: String) -> String {
    tool.replacingOccurrences(of: "-", with: "_")
  }
}
