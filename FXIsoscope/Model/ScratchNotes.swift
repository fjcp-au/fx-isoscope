import Foundation

/// Scratch notes (isos-9; fx-agents-arch item `20261124132912`, design
/// `132912-scratch-note-design.md`, "On the phone (phase 2)"; fx-macroharness 1.145.0's
/// `scratch-note-new`): empty markdown files the harness makes in the shared scratch
/// microspace's `notes/` folder, each named by the time it was made
/// (`2026-11-27-104512+0800.md`, a second in one second `…-2.md`). The scratch window lists
/// them under a Notes row after the microspaces, newest first.
///
/// A copy of FXMacroscope's rules (`Sources/MacsModel/ScratchNotes.swift` in fx-macroscope,
/// which this app can't import), kept to them and to its tests (`ScratchNotesTests`), so both
/// apps title and order alike until scopekit holds them (arch item 20261127080027). The
/// phone reads no file's text, so a closed note is titled by its time (its first line needs
/// a `title` on `list-dir`'s entries); one open in the phone's editor by its first line.
enum ScratchNotes {
  /// The folder, in the shared scratch microspace.
  static let folderName = "notes"
  /// The shared scratch microspace's folder name, directly in the scratch macrospace.
  static let sharedName = "scratch"
  /// The longest title a note's first line gives; longer is cut, with an ellipsis.
  static let titleLimit = 60
  /// How much of a note is read for its title: its first non-blank line is in it.
  static let titleReadLimit = 4096

  /// The shared scratch microspace among the harness's scratch rows (`scratch/scratch`):
  /// the one whose folder is named `sharedName`; nil when none is listed yet.
  static func sharedLocation(scratchRows: [String]) -> String? {
    scratchRows.first { ($0 as NSString).lastPathComponent == sharedName }
  }

  /// A path relative to the shared scratch microspace is a note: a file directly in the
  /// notes folder (a folder inside it holds ordinary files).
  static func isNote(path: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 2 && parts[0] == folderName && !parts[1].isEmpty
  }

  /// A path relative to the shared scratch microspace is the notes folder or inside it:
  /// left out of the microspace's own file tree, as the Notes row lists them.
  static func isInNotesFolder(path: String) -> Bool {
    path == folderName || path.hasPrefix(folderName + "/")
  }

  /// A note's title from its text: the first line that isn't blank, a markdown heading's
  /// `#`s and the spaces after them stripped (a heading's only: `#tag` keeps its `#`), cut to
  /// `titleLimit` characters (an ellipsis after); nil when the text is blank (the row shows
  /// the note's time).
  static func title(firstLineOf text: some StringProtocol) -> String? {
    for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      var trimmed = Substring(line).trimmingCharacters(in: .whitespaces)[...]
      let hashes = trimmed.prefix { $0 == "#" }
      let after = trimmed.dropFirst(hashes.count)
      if !hashes.isEmpty, after.first.map({ $0 == " " || $0 == "\t" }) ?? true {
        trimmed = after.drop { $0 == " " || $0 == "\t" }
      }
      let title = trimmed.trimmingCharacters(in: .whitespaces)
      guard !title.isEmpty else { continue }
      guard title.count > titleLimit else { return title }
      return String(title.prefix(titleLimit)).trimmingCharacters(in: .whitespaces) + "…"
    }
    return nil
  }

  /// The time a note's name says (`2026-11-27-104512+0800.md`, `…-2.md`); nil for a name of
  /// any other shape (a renamed note: its file's modification date stands in).
  static func date(ofName name: String) -> Date? {
    var base = Substring(name)
    if base.hasSuffix(".md") { base = base.dropLast(3) }
    guard base.count >= 22 else { return nil }
    let rest = base.dropFirst(22)
    if !rest.isEmpty {
      guard rest.first == "-", rest.count > 1, rest.dropFirst().allSatisfy(\.isASCII),
        rest.dropFirst().allSatisfy(\.isNumber)
      else { return nil }
    }
    return date(ofStamp: base.prefix(22))
  }

  /// The time a stamp says (`2026-11-14-101500+1100`, exactly); nil for anything else.
  static func date(ofStamp stamp: some StringProtocol) -> Date? {
    guard stamp.count == 22 else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd-HHmmssZ"
    return formatter.date(from: String(stamp))
  }

  /// An empty note's title: its time, `27 Nov 10:45`, in `timeZone`.
  static func timeTitle(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "d MMM HH:mm"
    return formatter.string(from: date)
  }

  /// A note's row title: its first line's title, else its time (a note named by it), else
  /// its file's name.
  static func rowTitle(name: String, firstLine: String?, timeZone: TimeZone = .current) -> String {
    firstLine ?? date(ofName: name).map { timeTitle($0, timeZone: timeZone) } ?? name
  }

  /// A note as the Notes row lists it: its file's name, and when it was made (its name's
  /// stamp, else the date the harness gives, an offset-aware date-time; nil when neither is
  /// known).
  struct Listed: Equatable, Sendable {
    let name: String
    let made: Date?

    init(name: String, created: Date?) {
      self.name = name
      made = ScratchNotes.date(ofName: name) ?? created
    }

    /// From `list-dir`'s `modified` (RFC 3339; may be empty).
    init(name: String, modified: String) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let plain = ISO8601DateFormatter()
      self.init(name: name, created: formatter.date(from: modified) ?? plain.date(from: modified))
    }
  }

  /// Newest first: by when each was made, one with no date last; a tie by name, the
  /// later (`…-2` after its first) first.
  static func ordered(_ notes: [Listed]) -> [Listed] {
    notes.sorted { a, b in
      switch (a.made, b.made) {
      case (let x?, let y?) where x != y: return x > y
      case (.some, nil): return true
      case (nil, .some): return false
      // Without the `.md`: `.` sorts after `-`, which would put a first before its `-2`.
      default:
        let x = (a.name as NSString).deletingPathExtension
        let y = (b.name as NSString).deletingPathExtension
        return x.localizedStandardCompare(y) == .orderedDescending
      }
    }
  }
}
