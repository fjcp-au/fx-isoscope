import Foundation
import Observation

/// One note spoken in the car ("note that …"): kept on the phone, to read, copy, share or send
/// to an agent once parked.
struct CarNote: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var text: String
  var date: Date
  /// The car conversation it was said in, when there was one.
  var conversation: String?
  /// When it was sent to an agent, once it has been.
  var sent: Date?

  /// What "Send to agent…" sends: the note, with where and when it was made.
  func message(timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mmxxx"  // 2026-11-20 08:14+11:00
    return "Note from the car, \(formatter.string(from: date)): \(text)"
  }
}

/// What the voice loop needs of the notes: keep one, take one back.
@MainActor
protocol CarNoteKeeping: AnyObject {
  /// Keeps a note said in `conversation`; returns its id, or nil when it couldn't be saved
  /// (and then it isn't kept).
  @discardableResult
  func add(_ text: String, conversation: String?) -> UUID?
  /// Takes a note back (the loop's "scratch that").
  func remove(_ id: UUID)
}

/// The notes made by voice in the car, newest first, saved on the phone at
/// `Application Support/nano/car-notes.json`. The file opens after the first unlock, so a note
/// made in the car with the phone locked is kept.
@MainActor
@Observable
final class CarNotes: CarNoteKeeping {
  /// The one the phone's screens and the car scene share.
  static let shared = CarNotes(file: CarNotes.defaultFile)

  static var defaultFile: URL {
    NanoAgents.defaultDirectory.appendingPathComponent("car-notes.json")
  }

  private(set) var notes: [CarNote] = []

  @ObservationIgnored private let file: URL?
  @ObservationIgnored private let now: () -> Date

  /// Notes kept at `file` (nil: kept in memory only, for tests).
  init(file: URL? = nil, now: @escaping () -> Date = Date.init) {
    self.file = file
    self.now = now
    load()
  }

  @discardableResult
  func add(_ text: String, conversation: String? = nil) -> UUID? {
    let note = CarNote(text: text, date: now(), conversation: conversation)
    notes.insert(note, at: 0)
    guard save() else {
      notes.removeAll { $0.id == note.id }
      return nil
    }
    return note.id
  }

  func remove(_ id: UUID) {
    guard notes.contains(where: { $0.id == id }) else { return }
    notes.removeAll { $0.id == id }
    save()
  }

  /// Marks a note as sent to an agent now.
  func markSent(_ id: UUID) {
    guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
    notes[index].sent = now()
    save()
  }

  func note(_ id: UUID) -> CarNote? { notes.first { $0.id == id } }

  /// Sends a note to an agent by hand, as `deliver` does with the note's message. It is marked
  /// sent only when it went (`.sent`) or was queued (`.queued`); a refusal (the agent waiting
  /// on an approval, stopped, unreachable) leaves it unsent. Nil when the note is gone.
  func send(_ id: UUID, deliver: (String) async -> SessionMessage.Outcome) async -> SessionMessage.Outcome? {
    guard let found = self.note(id) else { return nil }
    let outcome = await deliver(found.message())
    switch outcome {
    case .sent, .queued: markSent(id)
    case .notSent: break
    }
    return outcome
  }

  /// How many notes have not been sent to an agent.
  var unsentCount: Int { notes.filter { $0.sent == nil }.count }

  // MARK: Saving

  /// Where a file that can't be read or decoded is put aside, so the next save doesn't overwrite it.
  static func aside(for file: URL) -> URL {
    file.appendingPathExtension("bad")
  }

  private func load() {
    guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let data = try? Data(contentsOf: file),
      let found = try? decoder.decode([CarNote].self, from: data)
    {
      notes = found.sorted { $0.date > $1.date }
      return
    }
    // Unreadable: start empty, but keep what was there (the next save would overwrite it).
    let bad = Self.aside(for: file)
    try? FileManager.default.removeItem(at: bad)
    try? FileManager.default.moveItem(at: file, to: bad)
  }

  /// Whether the notes reached the disk (always true when kept in memory only).
  @discardableResult
  private func save() -> Bool {
    guard let file else { return true }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      let data = try encoder.encode(notes)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    } catch {
      return false
    }
  }
}
