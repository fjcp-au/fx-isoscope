import Foundation

/// What a nanoagent's answer tells the voice loop as it comes.
enum CarAnswerProgress: Equatable, Sendable {
  /// The whole answer so far (not the new piece).
  case text(String)
  /// The answer ended: complete, cut off (stopped, or broken off), or failed (`failure` in
  /// plain words, with what to do about it).
  case finished(text: String, cutOff: Bool, failure: String?)
}

/// The conversation the voice loop talks through: `NanoChatSession` in the app, a fake in tests.
@MainActor
protocol CarAnswering: AnyObject {
  /// Told of an answer as it comes, with the number the loop gave that answer when it asked
  /// (`ask(_:answer:)`, `retryLast(answer:)`), so the loop can drop what an older answer says late.
  var onProgress: (@MainActor (_ answer: Int, _ progress: CarAnswerProgress) -> Void)? { get set }
  /// Sends what the driver said and starts the answer, numbered `answer`. False when it can't
  /// be sent now; `failureWords` then says why.
  func ask(_ text: String, answer: Int) -> Bool
  /// Sends the last message again (after an error or a cut-off answer), numbered `answer`.
  /// False when it can't be.
  func retryLast(answer: Int) -> Bool
  /// Cuts the answer short: what came is kept, marked cut off, and `.finished` follows.
  func stopAnswer()
  /// The reason in plain words for the last failure or refusal to send.
  var failureWords: String? { get }
  /// Whether a Retry makes sense now.
  var canRetryLast: Bool { get }
  var conversationID: String { get }
  /// Whether the loop is talking through this conversation: its requests then carry the driving
  /// rules after the conversation's own system prompt, and the rules are never saved.
  var driving: Bool { get set }
}

extension NanoChatSession: CarAnswering {
  func ask(_ text: String, answer: Int) -> Bool {
    answerNumber = answer
    return send(text)
  }
  func retryLast(answer: Int) -> Bool {
    answerNumber = answer
    retry()
    return isStreaming
  }
  func stopAnswer() { stop() }
  var canRetryLast: Bool { canRetry }
  var conversationID: String { id }
  var driving: Bool {
    get { systemOverride != nil }
    set { systemOverride = newValue ? NanoAgents.drivingSystem(over: conversation.system) : nil }
  }
}
