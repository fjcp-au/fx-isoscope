import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// The phone agent's record in the one format of every agent (backlog 201157).
@MainActor
struct NanoRecordingTests {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("fx-nano-record-\(UUID().uuidString)", isDirectory: true)

  private func recording(version: String = "1.218.0 (240)") -> NanoRecording {
    NanoRecording(directory: directory, appVersion: version)
  }

  private func kinds(_ id: String) throws -> [String] {
    try NanoRecordStore(directory: directory).current(id: id).entries.map(\.kind)
  }

  @Test func aNewConversationHasOneSessionThenItsMessages() throws {
    let record = recording()
    let conversation = NanoConversation(id: "new", providerID: "p1", model: "m1")
    record.open(conversation)  // before the first message joins it
    let message = NanoMessage.user("Hello", context: "[now: x]")
    record.user(message, in: "new")
    var answer = NanoAnswer()
    answer.text = "Hi"
    record.assistant(answer, in: "new")
    #expect(try kinds("new") == ["session", "user", "assistant"])
    let session = try NanoRecordStore(directory: directory).current(id: "new").entries[0]
    #expect(session.fieldsJSON.contains(#""mica":"1.218.0 (240)""#), "the real app version")
    #expect(session.fieldsJSON.contains(#""core":"phone""#))
    #expect(session.fieldsJSON.contains(#""provider":"p1/m1""#))
  }

  @Test func anOldConversationIsMigratedOnceAndEachLaterOpenAddsASession() throws {
    let conversation = NanoConversation(
      id: "old", providerID: "p1", model: "m1", messages: [.user("Hi"), NanoMessage(role: .assistant, text: "Hello")])
    let first = recording()
    first.open(conversation)
    first.open(conversation)  // the same run: nothing more
    #expect(try kinds("old") == ["session", "user", "assistant"])
    let later = recording()  // the next run of the app
    later.open(conversation)
    #expect(try kinds("old") == ["session", "user", "assistant", "session"])
  }

  @Test func aRepoToolIsACallThenItsResult() throws {
    let record = recording()
    let conversation = NanoConversation(id: "repo", providerID: "p1", model: "m1")
    record.open(conversation)
    let call = NanoToolCall(id: "toolu_1", name: "read_file", input: ["path": "README.md"])
    record.tool(call, result: (text: "contents", isError: false), in: "repo")
    record.tool(call, result: (text: "no such file", isError: true), in: "repo")
    let entries = try NanoRecordStore(directory: directory).current(id: "repo").entries
    #expect(entries.map(\.kind) == ["session", "tool_call", "tool_result", "tool_call", "tool_result"])
    #expect(entries[1].fieldsJSON.contains(#""arguments":{"path":"README.md"}"#))
    #expect(entries[2].fieldsJSON.contains(#""ok":true"#))
    #expect(entries[4].fieldsJSON.contains(#""ok":false"#))
  }
}
