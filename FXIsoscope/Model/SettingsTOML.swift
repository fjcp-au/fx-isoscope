import Foundation

/// The little of TOML the phone's `settings.toml` needs (isos-3 step 2; the app has no TOML
/// library): comments, `[table]` headers with dotted and quoted keys, and `key = value` lines
/// whose value is a boolean, an integer, a float or a string (basic or literal). No arrays,
/// inline tables, multi-line strings or dates: a line with one is an error, said with its
/// line number, so a hand edit that goes wrong is shown rather than half read.
enum SettingsTOML {
  enum Value: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
    var double: Double? {
      switch self {
      case .int(let value): Double(value)
      case .double(let value): value
      default: nil
      }
    }
  }

  /// A line that couldn't be read, with its number (from 1).
  struct Failure: Error, Equatable, CustomStringConvertible {
    var line: Int
    var reason: String
    var description: String { "Line \(line): \(reason)" }
  }

  /// Every value in the text, by its whole key path (the table's keys, then the key's).
  struct Document: Equatable {
    var values: [[String]: Value] = [:]
    /// The paths in the order they were written.
    var order: [[String]] = []
    /// The tables' paths, headers included even when empty, in order.
    var tables: [[String]] = []

    subscript(_ path: [String]) -> Value? { values[path] }

    /// The keys directly under `table`, in order.
    func keys(in table: [String]) -> [String] {
      order.filter { $0.count == table.count + 1 && Array($0.prefix(table.count)) == table }.map { $0.last! }
    }

    /// The tables directly under `table` (`[a.b.x]` under `[a, b]` is `x`), in order.
    func subtables(of table: [String]) -> [String] {
      var names: [String] = []
      for path in tables + order.map({ Array($0.dropLast()) })
      where path.count == table.count + 1 && Array(path.prefix(table.count)) == table {
        if !names.contains(path.last!) { names.append(path.last!) }
      }
      return names
    }
  }

  // MARK: Reading

  static func parse(_ text: String) throws(Failure) -> Document {
    var document = Document()
    var table: [String] = []
    // The tables dotted keys made (`a.b = 1` makes `[a]`): a header may not name one after.
    var dotted: Set<[String]> = []
    for (index, raw) in lines(text).enumerated() {
      let number = index + 1
      var scanner = Scanner(Array(raw), line: number)
      scanner.skipSpace()
      if scanner.atEnd || scanner.peek == "#" { continue }
      if scanner.peek == "[" {
        scanner.advance()
        if scanner.peek == "[" { throw Failure(line: number, reason: "arrays of tables aren't read here") }
        let path = try scanner.key()
        scanner.skipSpace()
        guard scanner.peek == "]" else { throw Failure(line: number, reason: "a table header ends in ]") }
        scanner.advance()
        try scanner.endOfLine()
        guard !document.tables.contains(path) else {
          throw Failure(line: number, reason: "the table [\(keyText(path))] is defined twice")
        }
        guard !dotted.contains(path) else {
          throw Failure(
            line: number, reason: "the table [\(keyText(path))] is already made by a dotted key above")
        }
        table = path
        document.tables.append(path)
        continue
      }
      let key = try scanner.key()
      scanner.skipSpace()
      guard scanner.peek == "=" else { throw Failure(line: number, reason: "expected = after the key") }
      scanner.advance()
      scanner.skipSpace()
      let value = try scanner.value()
      try scanner.endOfLine()
      let path = table + key
      guard document.values[path] == nil else {
        throw Failure(line: number, reason: "\(keyText(path)) is set twice")
      }
      for count in stride(from: 1, to: key.count, by: 1) {
        let made = table + key.prefix(count)
        guard !document.tables.contains(made) || dotted.contains(made) else {
          throw Failure(
            line: number, reason: "the table [\(keyText(made))] has a header: set \(keyText(path)) under it")
        }
        dotted.insert(made)
      }
      document.values[path] = value
      document.order.append(path)
    }
    return document
  }

  /// A dotted key as typed (`notifications."Mac Studio"`), as its parts.
  static func parseKey(_ text: String) throws(Failure) -> [String] {
    var scanner = Scanner(Array(text), line: 1)
    scanner.skipSpace()
    let key = try scanner.key()
    try scanner.endOfLine()
    return key
  }

  // MARK: Writing

  /// A key path as TOML writes it: bare parts where they may be, quoted otherwise.
  static func keyText(_ path: [String]) -> String {
    path.map { part in
      let bare = !part.isEmpty && part.unicodeScalars.allSatisfy { bareKeyCharacters.contains($0) }
      return bare ? part : quoted(part)
    }.joined(separator: ".")
  }

  static func valueText(_ value: Value) -> String {
    switch value {
    case .bool(let value): value ? "true" : "false"
    case .int(let value): String(value)
    case .double(let value): value == value.rounded() && abs(value) < 1e15 ? String(format: "%.1f", value) : String(value)
    case .string(let value): quoted(value)
    }
  }

  static func quoted(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\t": out += "\\t"
      case "\r": out += "\\r"
      default:
        if scalar.value < 0x20 || scalar.value == 0x7F {
          out += String(format: "\\u%04X", scalar.value)
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    return out + "\""
  }

  /// `text` with `path` set to `value`, the rest (comments included) as it was: the key's line
  /// replaced where it is (dotted keys included: `notifications."Mac" = true` at the top), else
  /// a line added at the end of its table, else after a dotted key that made the table, else
  /// its table added at the end. The text must parse.
  static func setting(_ path: [String], to value: Value, in text: String) -> String {
    let table = Array(path.dropLast())
    let key = path.last ?? ""
    var lines = lines(text)
    let line = "\(keyText([key])) = \(valueText(value))"
    var current: [String] = []
    var tableFound = table.isEmpty
    // Where a new key would go: after the table's last key line (or its header).
    var insertAt: Int? = table.isEmpty ? 0 : nil
    // Failing a header: after the last dotted key that put a key in the table, as dotted.
    var dottedAt: (index: Int, under: [String])?
    for (index, raw) in lines.enumerated() {
      switch classify(raw) {
      case .header(let header):
        current = header
        if header == table {
          tableFound = true
          insertAt = index + 1
        }
      case .key(let found, let comment):
        if current + found == path {
          let written = "\(keyText(found)) = \(valueText(value))"
          lines[index] = written + (comment.map { " " + $0 } ?? "")
          return join(lines, like: text)
        }
        if current == table {
          insertAt = index + 1
        } else if found.count > 1, current + found.dropLast() == table {
          dottedAt = (index, current)
        }
      default:
        break
      }
    }
    if !tableFound, let dottedAt {
      lines.insert(
        "\(keyText(Array(path.dropFirst(dottedAt.under.count)))) = \(valueText(value))", at: dottedAt.index + 1)
      return join(lines, like: text)
    }
    if tableFound, let insertAt {
      if table.isEmpty {
        // A top-level key goes before the first table.
        let first = lines.firstIndex { if case .header = classify($0) { true } else { false } } ?? lines.count
        let lastKey = lines[..<first].lastIndex { if case .key = classify($0) { true } else { false } }
        lines.insert(line, at: lastKey.map { $0 + 1 } ?? 0)
      } else {
        lines.insert(line, at: insertAt)
      }
      return join(lines, like: text)
    }
    while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
    if !lines.isEmpty { lines.append("") }
    lines.append("[\(keyText(table))]")
    lines.append(line)
    return join(lines, like: text)
  }

  /// `text` without the table `path`: its header and every header under it, with their key
  /// lines (a provider deleted in Settings), and any comment or blank lines just above them.
  static func removingTable(_ path: [String], in text: String) -> String {
    let lines = lines(text)
    var kept: [String] = []
    var removing = false
    for raw in lines {
      if case .header(let header) = classify(raw) {
        let wasRemoving = removing
        removing = header.count >= path.count && Array(header.prefix(path.count)) == path
        // The next table keeps its blank line before it.
        if wasRemoving, !removing, let last = kept.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
          kept.append("")
        }
        if removing {
          // The table's own comments and the blank line before it go with it.
          while let last = kept.last, case .other = classify(last) { kept.removeLast() }
          continue
        }
      }
      if !removing { kept.append(raw) }
    }
    guard kept != lines else { return text }
    return kept.isEmpty ? "" : join(kept, like: text)
  }

  /// `text` with the table `old`'s header (and every header under it) renamed to `new`, and
  /// the dotted keys that put a key in it from a table above both (`nanoagents.notify = …` at
  /// the top), their values and comments as they were.
  static func renamingTable(_ old: [String], to new: [String], in text: String) -> String {
    var lines = lines(text)
    var current: [String] = []
    for (index, raw) in lines.enumerated() {
      switch classify(raw) {
      case .header(let header):
        current = header
        guard header.starts(with: old) else { continue }
        lines[index] = "[\(keyText(new + header.dropFirst(old.count)))]"
      case .key(let found, _):
        let whole = current + found
        guard current.count < old.count, old.starts(with: current), new.starts(with: current),
          whole.count > old.count, whole.starts(with: old)
        else { continue }
        let renamed = Array((new + whole.dropFirst(old.count)).dropFirst(current.count))
        var scanner = Scanner(Array(raw), line: 0)
        scanner.skipSpace()
        _ = try? scanner.key()
        lines[index] = "\(keyText(renamed)) \(scanner.rest)"
      case .other:
        break
      }
    }
    return join(lines, like: text)
  }

  // MARK: Lines

  private enum LineKind {
    case header([String])
    case key([String], comment: String?)
    case other
  }

  private static func classify(_ raw: String) -> LineKind {
    var scanner = Scanner(Array(raw), line: 0)
    scanner.skipSpace()
    if scanner.atEnd || scanner.peek == "#" { return .other }
    if scanner.peek == "[" {
      scanner.advance()
      guard let path = try? scanner.key() else { return .other }
      return .header(path)
    }
    guard let key = try? scanner.key() else { return .other }
    scanner.skipSpace()
    guard scanner.peek == "=" else { return .other }
    scanner.advance()
    scanner.skipSpace()
    guard (try? scanner.value()) != nil else { return .key(key, comment: nil) }
    scanner.skipSpace()
    return .key(key, comment: scanner.peek == "#" ? scanner.rest : nil)
  }

  private static func lines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    if text.hasSuffix("\n") { lines.removeLast() }
    return lines
  }

  private static func join(_ lines: [String], like _: String) -> String {
    lines.joined(separator: "\n") + "\n"
  }

  private static let nonExponentLetters = CharacterSet.letters.subtracting(CharacterSet(charactersIn: "eE"))

  private static let bareKeyCharacters = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")

  // MARK: The scanner

  private struct Scanner {
    let characters: [Character]
    let line: Int
    var index = 0

    init(_ characters: [Character], line: Int) {
      self.characters = characters
      self.line = line
    }

    var atEnd: Bool { index >= characters.count }
    var peek: Character? { atEnd ? nil : characters[index] }
    var rest: String { String(characters[index...]) }
    mutating func advance() { index += 1 }

    mutating func skipSpace() {
      while let c = peek, c == " " || c == "\t" { advance() }
    }

    func failure(_ reason: String) -> Failure { Failure(line: line, reason: reason) }

    /// Nothing but space and a comment to the line's end.
    mutating func endOfLine() throws(Failure) {
      skipSpace()
      guard atEnd || peek == "#" else { throw failure("unexpected text after the value: \(rest)") }
    }

    /// A dotted key: bare or quoted parts, `.` between.
    mutating func key() throws(Failure) -> [String] {
      var parts: [String] = []
      while true {
        skipSpace()
        parts.append(try keyPart())
        skipSpace()
        guard peek == "." else { return parts }
        advance()
      }
    }

    private mutating func keyPart() throws(Failure) -> String {
      switch peek {
      case "\"": return try basicString()
      case "'": return try literalString()
      default:
        var part = ""
        while let c = peek, c.unicodeScalars.allSatisfy({ SettingsTOML.bareKeyCharacters.contains($0) }) {
          part.append(c)
          advance()
        }
        guard !part.isEmpty else { throw failure("expected a key") }
        return part
      }
    }

    mutating func value() throws(Failure) -> Value {
      switch peek {
      case "\"":
        if rest.hasPrefix("\"\"\"") { throw failure("multi-line strings aren't read here") }
        return .string(try basicString())
      case "'":
        if rest.hasPrefix("'''") { throw failure("multi-line strings aren't read here") }
        return .string(try literalString())
      case "[": throw failure("arrays aren't read here")
      case "{": throw failure("inline tables aren't read here")
      case nil: throw failure("a value is missing")
      default:
        var word = ""
        while let c = peek, c != " ", c != "\t", c != "#" {
          word.append(c)
          advance()
        }
        if word == "true" { return .bool(true) }
        if word == "false" { return .bool(false) }
        let digits = word.replacingOccurrences(of: "_", with: "")
        if let int = Int(digits) { return .int(int) }
        // Digits, a point and an exponent (`1e3`); never `inf` or `nan` spelt as words.
        if let double = Double(digits), digits.rangeOfCharacter(from: nonExponentLetters) == nil {
          return .double(double)
        }
        throw failure("\(word) isn't a value: put text in quotes")
      }
    }

    private mutating func basicString() throws(Failure) -> String {
      advance()
      var out = ""
      while let c = peek {
        advance()
        switch c {
        case "\"": return out
        case "\\":
          guard let escaped = peek else { throw failure("a string ends in \\") }
          advance()
          switch escaped {
          case "\"": out.append("\"")
          case "\\": out.append("\\")
          case "n": out.append("\n")
          case "t": out.append("\t")
          case "r": out.append("\r")
          case "b": out.append("\u{08}")
          case "f": out.append("\u{0C}")
          case "u", "U":
            let count = escaped == "u" ? 4 : 8
            guard index + count <= characters.count,
              let code = UInt32(String(characters[index..<index + count]), radix: 16),
              let scalar = Unicode.Scalar(code)
            else { throw failure("a bad \\\(escaped) escape") }
            index += count
            out.unicodeScalars.append(scalar)
          default: throw failure("an unknown escape \\\(escaped)")
          }
        default: out.append(c)
        }
      }
      throw failure("a string isn't closed")
    }

    private mutating func literalString() throws(Failure) -> String {
      advance()
      var out = ""
      while let c = peek {
        advance()
        if c == "'" { return out }
        out.append(c)
      }
      throw failure("a string isn't closed")
    }
  }
}
