import Foundation
import MacsShared
import MacsSharedCore
import MicroProtocol

/// What a long-press Copy takes from an agent's transcript: one row, one block of an
/// answer, or a row and everything after it. The phone's port of FXMacroscope's
/// `TranscriptCopyText` (the Mac's static transcript, 23 Nov), so a copy reads the same on
/// both: each is the text of the thing pressed and nothing else; the whole transcript is the
/// screen menu's Copy Whole Transcript.
enum TranscriptCopyText {
  /// One row: the saved entry's text (`MicaTranscript.text`: the substance, not what a
  /// collapsed row summarizes). A tool row is what it shows when opened, whether it is open
  /// or not (`tool`); a shell row is the command, its output and a non-zero exit code. The
  /// divider is not text (""). A shown card is its text alone, without its label, as the Mac's.
  @MainActor static func row(_ content: MicaTranscript.Content, in transcript: MicaTranscript) -> String {
    if case .shown(_, let shown) = content { return shown.text }
    guard case .tool(let name, let args, _, let log, let arguments) = content else {
      return transcript.text(content)
    }
    return tool(name: bareName(name), args: args, arguments: arguments, log: log)
  }

  /// The saved entry with `id` (entries are in id order: a binary search), nil once it has
  /// been trimmed.
  @MainActor static func content(
    _ id: MicaTranscript.Entry.ID, in transcript: MicaTranscript
  ) -> MicaTranscript.Content? {
    let entries = transcript.entries
    var low = 0
    var high = entries.count
    while low < high {
      let middle = (low + high) / 2
      if entries[middle].id < id { low = middle + 1 } else { high = middle }
    }
    return low < entries.count && entries[low].id == id ? entries[low].content : nil
  }

  /// A tool's name without the claude core's prefix (`mcp__mica__run-shell`), as the Mac's
  /// `ToolArgsFormat.bareName`.
  static func bareName(_ tool: String) -> String {
    let prefix = "mcp__mica__"
    return tool.hasPrefix(prefix) ? String(tool.dropFirst(prefix.count)) : tool
  }

  /// A tool row as text: its title line (the name and the headline), then every line the
  /// opened row draws, from the same sources (`toolBody`, the shell and script lines, the
  /// visible log). So a call whose arguments say more than the headline (a long command, a
  /// file's content) is copied in full, and a value the row caps (`… N more lines`) is
  /// capped here too. `name` is the bare name, as the row has it.
  static func tool(
    name: String, args: String, arguments: [String: MicaJSONValue]?, log: [String]
  ) -> String {
    let headline = ToolFormat.headline(tool: name, args: args)
    var lines = ["⏺ \(name)" + (headline.isEmpty ? "" : " \(headline)")]
    lines += toolBody(name: name, args: args, arguments: arguments).map(\.text)
    lines += ToolFormat.shellLines(tool: name, args: args)
    lines += ToolFormat.scriptLines(tool: name, args: args)
    lines += ToolFormat.expandedLog(tool: name, args: args, log: log)
    return lines.joined(separator: "\n")
  }

  /// An opened tool row's body lines: the full arguments when MICA sent them (and they say
  /// more than the headline), else a fetch's whole URL and what the banner's `args` leave
  /// beyond the headline. The row draws these and its Copy takes them, so the two cannot
  /// differ.
  static func toolBody(
    name: String, args: String, arguments: [String: MicaJSONValue]?
  ) -> [ToolArgumentLines.Line] {
    if let arguments,
      let lines = ToolArgumentLines.styledLines(
        tool: name, headline: ToolFormat.headlineArgument(tool: name, args: args),
        arguments: arguments)
    {
      return lines
    }
    return (fetchURLLines(tool: name, args: args) + ToolFormat.expandBody(tool: name, args: args))
      .map { ToolArgumentLines.Line($0) }
  }

  /// A fetch's whole URL, which its headline may cut (`ToolFormat.fetchHeadline`): with no
  /// full arguments, the log's "fetches …" line is dropped as an echo, so the row shows the
  /// args' first line.
  static func fetchURLLines(tool: String, args: String) -> [String] {
    guard ToolFormat.webTool(tool) == .fetch else { return [] }
    let url = args.split(separator: "\n", omittingEmptySubsequences: false).first
      .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return url.isEmpty ? [] : [url]
  }

  /// The row menu's item for the whole row, named for its kind (the Mac's, backlog
  /// 20261123005900): never a bare "Copy". From the drawn row, so the menu reads nothing of
  /// the transcript while the row draws: a line by its label (a tool's name is a tool call),
  /// a call's network line a notice. (A divider has no menu.)
  static func rowTitle(_ row: TranscriptRow) -> String {
    switch row.kind {
    case .human: return "Copy Message"
    case .answer: return "Copy Answer"
    case .divider: return "Copy Notice"
    case .shown: return "Copy Output"
    case .line(let line):
      if row.isExtraLine { return "Copy Notice" }
      switch line.label {
      case "approval": return "Copy Decision"
      case "shell": return "Copy Command"
      case "note", "context", "stderr", "compacted", "network", "blocked": return "Copy Notice"
      default: return "Copy Tool Call"
      }
    }
  }

  /// Whether the row's menu offers Show Call Details (utools-isos-2): a tool call's own line,
  /// whatever its tap does; not its network line, a decision, a command or a notice. From the
  /// drawn row, as `rowTitle`.
  static func offersCallDetails(_ row: TranscriptRow) -> Bool {
    guard case .line = row.kind, row.entry != nil else { return false }
    return rowTitle(row) == "Copy Tool Call"
  }

  /// A block's menu item, named for what it copies; nil for a block with no text (a rule).
  static func blockTitle(_ block: MarkdownBlock) -> String? {
    switch block.kind {
    case .heading: "Copy Heading"
    case .paragraph: "Copy Paragraph"
    case .bulletList, .numberedList: "Copy List"
    case .quote: "Copy Quote"
    case .table: "Copy Table"
    case .code: "Copy Code"
    case .image: "Copy Image Text"
    case .rule: nil
    }
  }

  /// One block of an answer as plain text: the words as drawn, with no inline markup (bold,
  /// code and link marks are dropped; a link is its text). The shapes that are more than
  /// words keep a plain-text form that reads the same and survives a paste into markdown:
  /// a list keeps its markers (`- `, `1. `, `- [x] `, `- [-] `, `- [/] `) and its nesting, a
  /// table is a pipe table, and a code block is its code alone, with no fence.
  static func block(_ block: MarkdownBlock) -> String {
    switch block.kind {
    case .heading(_, let text, _): return text
    case .paragraph(let runs), .quote(let runs): return inline(runs)
    case .bulletList(let items): return list(items, numbered: false, depth: 0).joined(separator: "\n")
    case .numberedList(let items): return list(items, numbered: true, depth: 0).joined(separator: "\n")
    case .table(let header, _, let rows): return table(header: header, rows: rows)
    case .code(_, let code): return code.hasSuffix("\n") ? String(code.dropLast()) : code
    case .image(let source, let alt): return alt.isEmpty ? source : alt
    case .rule: return ""
    }
  }

  static func inline(_ runs: [MarkdownBlock.Run]) -> String {
    runs.map(\.text).joined()
  }

  /// Every link a block holds (in its runs, list items, quote and table cells), in order,
  /// each once: what the block's Copy Link offers.
  static func links(_ block: MarkdownBlock) -> [String] {
    var seen = Set<String>()
    return runs(of: block).compactMap(\.linkDestination)
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  private static func runs(of block: MarkdownBlock) -> [MarkdownBlock.Run] {
    switch block.kind {
    case .heading(_, _, let runs), .paragraph(let runs), .quote(let runs): return runs
    case .bulletList(let items), .numberedList(let items):
      return items.flatMap { $0.runs + $0.nested.flatMap(runs(of:)) }
    case .table(let header, _, let rows): return header.flatMap { $0 } + rows.flatMap { $0.flatMap { $0 } }
    case .code, .image, .rule: return []
    }
  }

  /// A list's lines: each item under its marker, a nested list two spaces further in.
  private static func list(
    _ items: [MarkdownBlock.Kind.Item], numbered: Bool, depth: Int
  ) -> [String] {
    let indent = String(repeating: "  ", count: depth)
    var lines: [String] = []
    for (index, item) in items.enumerated() {
      var marker = numbered ? "\(index + 1). " : "- "
      if let task = item.task { marker += "[\(task.marker)] " }
      lines.append(indent + marker + inline(item.runs))
      for nested in item.nested {
        switch nested.kind {
        case .bulletList(let items):
          lines.append(contentsOf: list(items, numbered: false, depth: depth + 1))
        case .numberedList(let items):
          lines.append(contentsOf: list(items, numbered: true, depth: depth + 1))
        default:
          // Only lists nest under an item today; anything else keeps its text, indented.
          let text = block(nested)
          if !text.isEmpty {
            lines.append(
              contentsOf: text.split(separator: "\n", omittingEmptySubsequences: false).map {
                indent + "  " + $0
              })
          }
        }
      }
    }
    return lines
  }

  /// A pipe table: the header, the rule under it, the rows. A `|` in a cell is escaped
  /// and a line break in one is a space, so every row stays one line.
  private static func table(header: [[MarkdownBlock.Run]], rows: [[[MarkdownBlock.Run]]]) -> String {
    func line(_ cells: [[MarkdownBlock.Run]]) -> String {
      let texts = cells.map {
        inline($0).replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
      }
      return "| " + texts.joined(separator: " | ") + " |"
    }
    let rule = "|" + String(repeating: " --- |", count: max(1, header.count))
    return ([line(header), rule] + rows.map(line)).joined(separator: "\n")
  }
}
