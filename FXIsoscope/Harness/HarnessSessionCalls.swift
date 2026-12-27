import MacroHarness

/// The typed calls an agent watch makes about its session (`queue`, `unqueue`, `pause`):
/// scopekit's `HarnessClient` calls, behind closures so a test can stand in for the
/// harness. Each waits for the harness's answer; a refusal is a `HarnessCallFailure`.
struct HarnessSessionCalls: Sendable {
  var queue: @Sendable (HarnessSessionID, String) async -> Result<String, HarnessCallFailure>
  /// `queue` with the line's editor context (the `editor_context` object as JSON text, nil for
  /// none) and whether to add it to the last queued entry (`append`, scki 6.22.0; a harness
  /// before it makes a new entry): what a message from the phone uses. A test's `queue`
  /// stands in for it, the context dropped, and its `append` for an appended one.
  var queueLine:
    @Sendable (HarnessSessionID, String, String?, Bool) async -> Result<String, HarnessCallFailure>
  var unqueue: @Sendable (HarnessSessionID, String) async -> Result<Void, HarnessCallFailure>
  var pause: @Sendable (HarnessSessionID) async -> Result<Void, HarnessCallFailure>

  /// The calls over `client`.
  init(over client: HarnessClient) {
    queue = { await client.queue(session: $0, text: $1) }
    queueLine = { await client.queue(session: $0, text: $1, editorContext: $2, append: $3) }
    unqueue = { await client.unqueue(session: $0, id: $1) }
    pause = { await client.pause(session: $0) }
  }

  init(
    queue: @escaping @Sendable (HarnessSessionID, String) async -> Result<String, HarnessCallFailure>,
    unqueue: @escaping @Sendable (HarnessSessionID, String) async -> Result<Void, HarnessCallFailure>,
    pause: @escaping @Sendable (HarnessSessionID) async -> Result<Void, HarnessCallFailure>,
    append: (@Sendable (HarnessSessionID, String) async -> Result<String, HarnessCallFailure>)? = nil
  ) {
    self.queue = queue
    self.queueLine = { session, text, _, appending in
      if appending, let append { return await append(session, text) }
      return await queue(session, text)
    }
    self.unqueue = unqueue
    self.pause = pause
  }

  /// No harness behind the watch (a demo, a test): every call is refused.
  static let none = HarnessSessionCalls(
    queue: { _, _ in .failure(HarnessCallFailure(message: "No harness")) },
    unqueue: { _, _ in .failure(HarnessCallFailure(message: "No harness")) },
    pause: { _ in .failure(HarnessCallFailure(message: "No harness")) })
}
