import FXLog
import Foundation
import NanoChat

/// A nanoagent's conversation as the one record of every agent (backlog 201157, mitp's
/// `segment-format.md`), written beside the app's own `nano/` store: scopekit's
/// `NanoRecordStore`, one folder per conversation under Application Support `nano-records/`.
///
/// - A conversation is migrated once, when the app first opens it (its messages as words-only
///   entries, one `session` first, the real app version in it).
/// - Each later open appends one `session` entry, as every core does at its start.
/// - A sent message is a `user` entry, an answer an `assistant` entry, and a repo tool's call
///   and result a `tool_call` and a `tool_result` entry.
/// - Writing is best effort: a failure is logged (never the contents) and the app's own store,
///   still the one the phone reads, carries on.
@MainActor
final class NanoRecording {
  let store: NanoRecordStore
  let appVersion: String
  let directory: URL
  private var opened: Set<String> = []
  private static let logger = FXLog.Logger(category: "nano-record")

  init(directory: URL, appVersion: String = AppVersion.current) {
    self.directory = directory
    self.store = NanoRecordStore(directory: directory)
    self.appVersion = appVersion
  }

  /// Application Support `nano-records/`, beside the conversations' `nano/`.
  static var defaultDirectory: URL {
    NanoAgents.defaultDirectory.deletingLastPathComponent()
      .appendingPathComponent("nano-records", isDirectory: true)
  }

  /// The `session` entry's `provider`: `<provider>/<model>`, a label that is shown, never parsed.
  nonisolated static func providerLabel(_ conversation: NanoConversation) -> String {
    "\(conversation.providerID)/\(conversation.model)"
  }

  /// Opens the conversation's record once per run of the app: migrates a conversation the
  /// record doesn't have (which writes its `session` entry), else appends a `session` entry.
  func open(_ conversation: NanoConversation) {
    guard opened.insert(conversation.id).inserted else { return }
    do {
      if try store.migrate(conversation, appVersion: appVersion) { return }
      try store.append(
        id: conversation.id, kind: "session",
        fields: [
          "mica": appVersion, "core": "phone", "provider": Self.providerLabel(conversation),
        ])
    } catch {
      opened.remove(conversation.id)
      Self.logger.error("record open failed for \(conversation.id): \(error)")
    }
  }

  /// Deletes the conversation's record folder (the record doesn't outlive the conversation).
  /// A failure is logged; a missing folder is nothing to do.
  func delete(id: String) {
    opened.remove(id)
    guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return }
    let folder = directory.appendingPathComponent(id, isDirectory: true)
    guard FileManager.default.fileExists(atPath: folder.path) else { return }
    do { try FileManager.default.removeItem(at: folder) } catch {
      Self.logger.error("record delete failed for \(id): \(error)")
    }
  }

  /// A message the user sent. Call `open` before the message joins the conversation, so a new
  /// conversation's migration doesn't write it as well.
  func user(_ message: NanoMessage, in id: String) {
    attempt(id, "user") { _ = try store.appendUser(id: id, text: message.text, context: message.context) }
  }

  /// A finished answer (a cut-off one too, marked so).
  func assistant(_ answer: NanoAnswer, in id: String) {
    attempt(id, "assistant") { _ = try store.appendAssistant(id: id, answer: answer) }
  }

  /// A repo tool's call and what it returned to the model.
  func tool(_ call: NanoToolCall, result: (text: String, isError: Bool), in id: String) {
    attempt(id, "tool") {
      _ = try store.append(
        id: id, kind: "tool_call",
        fields: ["call_id": call.id, "tool": call.name, "arguments": call.input])
      _ = try store.append(
        id: id, kind: "tool_result",
        fields: ["call_id": call.id, "tool": call.name, "ok": !result.isError, "content": result.text])
    }
  }

  private func attempt(_ id: String, _ what: String, _ write: () throws -> Void) {
    do { try write() } catch { Self.logger.error("record \(what) failed for \(id): \(error)") }
  }
}
