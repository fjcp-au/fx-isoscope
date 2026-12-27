import Foundation
import Testing

@testable import FXIsoscope

/// The notes made by voice in the car: kept newest first, saved on the phone, sent by hand.
@MainActor
struct CarNotesTests {
  /// A clock that moves a minute at each reading, from 2026-11-19 21:14:00 UTC.
  final class Clock {
    var date = Date(timeIntervalSince1970: 1_795_122_840)
    func now() -> Date {
      defer { date = date.addingTimeInterval(60) }
      return date
    }
  }

  private func tempFile() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("car-notes-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("car-notes.json")
  }

  @Test func notesAreNewestFirst() {
    let clock = Clock()
    let notes = CarNotes(now: clock.now)
    notes.add("first")
    notes.add("second", conversation: "c1")
    #expect(notes.notes.map(\.text) == ["second", "first"])
    #expect(notes.notes.first?.conversation == "c1")
    #expect(notes.notes.last?.conversation == nil)
  }

  @Test func aNoteCanBeTakenBackAndAnUnknownOneIsIgnored() throws {
    let notes = CarNotes()
    let id = try #require(notes.add("milk"))
    notes.add("bread")
    notes.remove(UUID())
    #expect(notes.notes.count == 2)
    notes.remove(id)
    #expect(notes.notes.map(\.text) == ["bread"])
  }

  @Test func sendingMarksANoteAndTheUnsentAreCounted() throws {
    let clock = Clock()
    let notes = CarNotes(now: clock.now)
    let first = try #require(notes.add("first"))
    notes.add("second")
    #expect(notes.unsentCount == 2)
    notes.markSent(first)
    #expect(notes.unsentCount == 1)
    #expect(notes.note(first)?.sent != nil)
    notes.markSent(UUID())
    #expect(notes.unsentCount == 1)
  }

  @Test func notesSurviveARestart() throws {
    let file = tempFile()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let clock = Clock()
    let notes = CarNotes(file: file, now: clock.now)
    let first = try #require(notes.add("first", conversation: "c1"))
    notes.add("second")
    notes.markSent(first)

    let again = CarNotes(file: file)
    #expect(again.notes == notes.notes)
    #expect(again.note(first)?.sent != nil)
    #expect(again.notes.map(\.text) == ["second", "first"])
  }

  @Test func removingANoteIsSavedToo() throws {
    let file = tempFile()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let notes = CarNotes(file: file)
    let id = try #require(notes.add("milk"))
    notes.remove(id)
    #expect(CarNotes(file: file).notes.isEmpty)
  }

  @Test func aMissingOrDamagedFileIsNoNotes() throws {
    let file = tempFile()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    #expect(CarNotes(file: file).notes.isEmpty)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: file)
    #expect(CarNotes(file: file).notes.isEmpty)
  }

  @Test func aDamagedFileIsPutAsideNotOverwritten() throws {
    let file = tempFile()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: file)
    let notes = CarNotes(file: file)
    #expect(notes.notes.isEmpty)
    let bad = CarNotes.aside(for: file)
    #expect(bad.lastPathComponent == "car-notes.json.bad")
    #expect(try Data(contentsOf: bad) == Data("not json".utf8))
    #expect(!FileManager.default.fileExists(atPath: file.path))
    // A note made afterwards is kept, and the damaged copy is still there.
    #expect(notes.add("milk") != nil)
    #expect(CarNotes(file: file).notes.map(\.text) == ["milk"])
    #expect(FileManager.default.fileExists(atPath: bad.path))
  }

  @Test func aNoteThatCannotBeSavedIsNotKept() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("car-notes-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // A plain file where the notes' directory would be: it can't be made.
    let blocker = directory.appendingPathComponent("nano")
    try Data().write(to: blocker)
    let notes = CarNotes(file: blocker.appendingPathComponent("car-notes.json"))
    #expect(notes.add("milk") == nil)
    #expect(notes.notes.isEmpty)
  }

  @Test func aNoteIsMarkedSentWhenItWentOrWasQueued() async throws {
    let notes = CarNotes()
    let sent = try #require(notes.add("sent"))
    let queued = try #require(notes.add("queued"))
    var delivered: [String] = []
    let one = await notes.send(sent) { text in
      delivered.append(text)
      return .sent
    }
    let two = await notes.send(queued) { _ in .queued }
    #expect(one == .sent)
    #expect(two == .queued)
    #expect(delivered.count == 1)
    #expect(delivered.first?.hasPrefix("Note from the car, ") == true)
    #expect(delivered.first?.hasSuffix(": sent") == true)
    #expect(notes.unsentCount == 0)
  }

  @Test func aRefusedSendLeavesTheNoteUnsent() async throws {
    let notes = CarNotes()
    let id = try #require(notes.add("milk"))
    let outcome = await notes.send(id) { _ in .notSent("It's waiting on an approval; answer that first.") }
    #expect(outcome == .notSent("It's waiting on an approval; answer that first."))
    #expect(notes.note(id)?.sent == nil)
    #expect(notes.unsentCount == 1)
  }

  @Test func sendingANoteThatIsGoneSendsNothing() async {
    let notes = CarNotes()
    var called = false
    let outcome = await notes.send(UUID()) { _ in
      called = true
      return .sent
    }
    #expect(outcome == nil)
    #expect(!called)
  }

  @Test func theDefaultFileIsInTheNanoDirectory() {
    #expect(CarNotes.defaultFile.lastPathComponent == "car-notes.json")
    #expect(CarNotes.defaultFile.deletingLastPathComponent() == NanoAgents.defaultDirectory)
  }

  @Test func theMessageToAnAgentSaysWhereAndWhen() {
    let note = CarNote(
      text: "the gate code is 4471", date: Date(timeIntervalSince1970: 1_795_122_840 + 7))
    let sydney = TimeZone(identifier: "Australia/Sydney")!
    #expect(note.message(timeZone: sydney) == "Note from the car, 2026-11-20 08:14+11:00: the gate code is 4471")
    let utc = TimeZone(identifier: "UTC")!
    #expect(note.message(timeZone: utc) == "Note from the car, 2026-11-19 21:14+00:00: the gate code is 4471")
  }
}
