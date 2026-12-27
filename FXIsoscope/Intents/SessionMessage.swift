import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol

/// Intent 3's sending: a message to a session, the way the composer sends it
/// (`HarnessAgentWatch.submit`): as input at its prompt, queued while MICA works.
enum SessionMessage {
  /// How the message goes.
  enum Route: Equatable, Sendable {
    case input
    case queue
    case refused(String)
  }

  /// The composer's rule from the gate the session has open now: `prompt` takes the
  /// message as input; no gate (MICA at work) queues it; an open approval, question or
  /// shell takes no message from here, and a session that has ended none at all.
  static func route(gate: String?, status: SessionStatusKind, text: String) -> Route {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .refused("There was nothing to send.") }
    if trimmed.hasPrefix("$") { return .refused("Shell lines can't be sent from here.") }
    switch gate {
    case "prompt": return .input
    case "approve": return .refused("It's waiting on an approval; answer that first.")
    case "reply": return .refused("It's waiting on an answer to its question; answer that first.")
    case "shell": return .refused("It's at a shell prompt, which can't take a message from here.")
    default:
      switch status {
      case .exited, .failed, .inactive, .elsewhere: return .refused("That agent has stopped.")
      default: return .queue
      }
    }
  }

  /// What happened to a send.
  enum Outcome: Equatable, Sendable {
    case sent
    case queued
    case notSent(String)
  }

  /// Sends `text` to `session` over a one-shot connection.
  static func send(
    _ text: String, to session: SuiteSnapshot.Session, target: SuiteReader.Target,
    urlSession: URLSession = .shared, timeout: TimeInterval = 8
  ) async -> Outcome {
    let route = route(gate: session.gate, status: session.status, text: text)
    if case .refused(let why) = route { return .notSent(why) }
    let id = session.session
    let result = await HTTPHarnessTransport.once(
      baseURL: target.pairing.baseURL, token: target.token, session: urlSession,
      timeout: timeout
    ) { client, transport -> String? in
      if route == .input {
        // An accepted input gets no reply: wait for the POST, then see whether it was refused.
        let refusal = Refusal()
        client.sendInput(
          session: id, payload: MicaInput.line(text).wireLine, refused: { refusal.set($0) })
        await transport.inputsSettled()
        return refusal.message
      }
      if case .failure(let failure) = await client.queue(session: id, text: text) {
        return failure.message
      }
      return nil
    }
    switch result {
    case .failure(let failure): return .notSent(failure.message)
    case .success(let refusal?): return .notSent(HarnessDecideRefusal(message: refusal).words)
    case .success(nil): return route == .input ? .sent : .queued
    }
  }

  /// The words an `input` was refused with, set by the client's callback.
  private final class Refusal: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    var message: String? { lock.withLock { text } }
    func set(_ message: String) { lock.withLock { text = message } }
  }
}
