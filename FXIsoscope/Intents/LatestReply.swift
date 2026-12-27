import Foundation
import MacroHarness
import MicroProtocol

/// Intent 2's reading: a session's newest assistant text, from the history pages the
/// harness already serves (`conversation-history`; no wire change), and the short form
/// Siri speaks.
enum LatestReply {
  /// Entries a page asks for, and the pages paged back through before giving up.
  static let pageSize = 20
  static let maxPages = 3
  /// What Siri speaks of a reply, at most.
  static let summaryLimit = 300

  /// What a read found.
  enum Found: Equatable, Sendable {
    case reply(String)
    /// The conversation has no assistant text (yet).
    case none
    case failed(String)
  }

  // MARK: Picking

  /// The newest non-empty assistant text among `entries` (a page's compact JSON, oldest
  /// first).
  static func newestText(in entries: [String]) -> String? {
    for json in entries.reversed() {
      guard case .assistant(let text, _)? = SegmentHistory.entry(json: json)?.body else { continue }
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return nil
  }

  /// The newest assistant text, newest page first and then older ones through `page`
  /// (given a cursor, or nil for the newest), at most `maxPages` of them.
  static func find(
    page: (String?) async -> BrowseResult<HarnessHistoryPage>
  ) async -> Found {
    var before: String?
    for _ in 0..<maxPages {
      switch await page(before) {
      case .success(let one):
        if let text = newestText(in: one.entries) { return .reply(text) }
        guard one.more, let next = one.before else { return .none }
        before = next
      case .refused(_, let message): return .failed(message)
      case .failed(let message): return .failed(message)
      }
    }
    return .none
  }

  /// Reads `session`'s newest reply over a one-shot connection per page.
  static func read(
    _ session: SuiteSnapshot.Session, target: SuiteReader.Target, urlSession: URLSession = .shared,
    timeout: TimeInterval = 8
  ) async -> Found {
    guard let conversation = session.conversation else { return .none }
    return await find { before in
      let location = session.location.isEmpty ? nil : session.location
      switch await HTTPHarnessTransport.once(
        baseURL: target.pairing.baseURL, token: target.token, session: urlSession,
        timeout: timeout,
        { client, _ in
          await client.conversationHistory(
            conversation: conversation, microspace: location, before: before, limit: pageSize)
        })
      {
      case .failure(let failure): return .failed(failure.message)
      case .success(let page): return page
      }
    }
  }

  // MARK: Summarising

  /// The reply's opening sentence or two, at most `summaryLimit` characters, with the
  /// markdown and the code blocks stripped: what a voice can say.
  static func summary(of text: String) -> String {
    let plain = plainText(text)
    guard !plain.isEmpty else { return "" }
    var taken = ""
    var count = 0
    for sentence in sentences(of: plain) {
      let next = taken.isEmpty ? sentence : taken + " " + sentence
      if next.count > summaryLimit {
        // Nothing yet: the first sentence alone is too long, so cut it at a word.
        if taken.isEmpty { return cut(next) }
        break
      }
      taken = next
      count += 1
      if count == 2 { break }
    }
    return taken
  }

  /// `text` without fenced code, inline code marks, headings, quotes, bullets, emphasis
  /// or link targets, on one line.
  static func plainText(_ text: String) -> String {
    var body = text.replacingOccurrences(
      of: "(?s)```.*?(```|$)", with: " ", options: .regularExpression)
    body = body.replacingOccurrences(
      of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
    let lines = body.split(whereSeparator: \.isNewline).map { line -> String in
      var one = String(line).trimmingCharacters(in: .whitespaces)
      let heading = one.hasPrefix("#")
      one = one.replacingOccurrences(
        of: "^(#{1,6}\\s+|>\\s*|[-*+]\\s+|\\d+[.)]\\s+)", with: "", options: .regularExpression)
      // A heading is a sentence of its own when spoken.
      if heading, let last = one.last, !".!?:".contains(last) { one += "." }
      return one
    }
    var joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
    for mark in ["**", "__", "`", "*"] { joined = joined.replacingOccurrences(of: mark, with: "") }
    return joined.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
  }

  /// `text` split after each `.`, `!` or `?` that ends a word.
  private static func sentences(of text: String) -> [String] {
    var result: [String] = []
    var current = ""
    let chars = Array(text)
    for (index, char) in chars.enumerated() {
      current.append(char)
      let atEnd = index + 1 == chars.count
      if ".!?".contains(char), atEnd || chars[index + 1] == " " {
        result.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      }
    }
    let rest = current.trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { result.append(rest) }
    return result
  }

  private static func cut(_ text: String) -> String {
    let room = summaryLimit - 1
    let head = String(text.prefix(room))
    let words = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
    return words + "…"
  }
}

extension SuiteReader {
  /// The session whose `SuiteSnapshot.Session.id` is `id`, as its window lists it now,
  /// with its window's target: only that window is asked.
  static func find(
    id: String, targets: [Target], session: URLSession = .shared, timeout: TimeInterval = 8
  ) async -> (target: Target, session: SuiteSnapshot.Session)? {
    guard let pairingID = id.split(separator: "/").first.flatMap({ UUID(uuidString: String($0)) }),
      let target = targets.first(where: { $0.pairing.id == pairingID })
    else { return nil }
    let window = await Self.window(target, session: session, timeout: timeout)
    return window.sessions.first { $0.id == id }.map { (target, $0) }
  }
}
