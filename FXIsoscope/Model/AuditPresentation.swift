import Foundation
import MacroHarness
import MacsSharedCore

/// How the Audit trail shows the log (arch's `docs/audit-trail-design.md`, and before it
/// `docs/plans/2026-11-22-audit-log-design.md`; fx-microprotocol's `docs/audit-log.md`): a
/// row's words (the rows themselves are scki's `AuditTrailRows`), an entry's fields, the
/// filter's choices, and the banner. Pure, for the tests.
enum AuditPresentation {
  // MARK: Rows
  //
  // The list's rows are scki's one folding for both apps (`AuditTrailRows.rows`): a
  // `script-run` and its approvals under their `tool-call` (approvals by `call_id`), an ask's
  // notification entries in one notification row, a `shown` with no ask as its own row, a
  // `tool-call`'s bell (`notifiedBy`), and a `resume-queue`'s report (`resumeQueue`).

  /// The categories `audit::category` gives, for the filter.
  static let knownCategories = ["commit", "push", "release", "install", "agent-start", "mail-send"]
  /// A `tool-call`'s outcomes, for the filter.
  static let knownOutcomes = ["ok", "error", "declined", "interrupted"]

  // MARK: A row's words

  /// The row's first line: a notification's headline, a resume queue's, else the entry's.
  static func title(_ row: AuditTrailRow) -> String {
    if let answer = row.nanoAnswer { return answer.headline }
    if let dropped = row.nanoDropped { return dropped.headline }
    if let notification = row.notification { return notification.headline }
    if let queue = row.resumeQueue { return queue.headline }
    return title(row.entry)
  }

  /// The row's second line: a notification's text, else the entry's; nil when there is none.
  static func detail(_ row: AuditTrailRow) -> String? {
    if let answer = row.nanoAnswer { return nanoDetail(answer) }
    if row.nanoDropped != nil { return nil }
    if let notification = row.notification { return notification.detail }
    if row.resumeQueue != nil { return nil }
    return detail(row.entry)
  }

  /// The row's icon: a bell for a notification (red when its push failed and nothing
  /// answered it), the queue's for a resume queue (red when something was held, skipped or
  /// failed), else the entry's; red too when the row is an alert (`AuditTrailRow.isAlert`: a
  /// fence denial folded under a tool call, say).
  static func symbol(_ row: AuditTrailRow) -> (name: String, isFailure: Bool) {
    if let answer = row.nanoAnswer { return ("iphone", answer.isProblem) }
    if row.nanoDropped != nil { return ("exclamationmark.triangle.fill", true) }
    if let notification = row.notification {
      let failed = !notification.pushFailed.isEmpty && notification.outcome.state != .answered
      return ("bell.fill", failed)
    }
    if let queue = row.resumeQueue { return ("arrow.clockwise.circle", queue.hasProblems) }
    let symbol = symbol(row.entry)
    return (symbol.name, symbol.isFailure || row.isAlert)
  }

  /// The mark on a call that ran unsandboxed (091434): the unsandboxed shell's yellow
  /// triangle, filled, in the `caution` tone (not orange, which means an open ask).
  /// A shell's label draws it after the unsandboxed shell's name, on the bar, the shell
  /// screen's header and the tree's shell row (`ShellLabelView.dangerMark(_:)`, item 101631),
  /// so the two are one.
  static let unsandboxedMark: (symbol: String, tone: StatusTone) =
    ("exclamationmark.triangle.fill", .caution)

  /// A sandbox denial folded under a row, as its line: the words (scki's `eventHeadline`),
  /// and whether it is red (a denial at the audit fence).
  static func denial(_ entry: AuditEntry) -> (text: String, isAlert: Bool) {
    (entry.eventHeadline ?? title(entry), entry.isFence || entry.isAlert)
  }

  /// A nanoagent answer's second line: how it ended (when not done), what it changed, how long
  /// it took, and whether it notified: "Stopped · 2 files changed, 1 commit · 12 s · Notified".
  static func nanoDetail(_ answer: AuditNanoAnswer) -> String? {
    let parts = [
      answer.status, answer.summary, answer.duration, answer.wasNotified ? "Notified" : nil,
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// One of a nanoagent answer's entries, as its detail section's title: "Prompt", "Tool call
  /// write_file", "Push question", "Push answered", "Notified", "Answer"; an event the phone
  /// doesn't know reads as written.
  static func nanoEntryTitle(_ entry: AuditEntry) -> String {
    switch entry.event {
    case "prompt": return "Prompt"
    case "answer": return "Answer"
    case "tool-call":
      if let tool = entry.fields["tool"]?.string, !tool.isEmpty { return "Tool call \(tool)" }
      return "Tool call"
    case "asked": return "Push question"
    case "ended": return "Push answered"
    case "shown": return "Notified"
    case let event?: return event
    case nil: return entry.kind
    }
  }

  /// The row's last line: a nanoagent answer's time by the phone's clock (and when the Mac
  /// got it, if much later), else the entry's who and when.
  static func caption(_ row: AuditTrailRow, now: Date = Date()) -> String {
    guard let answer = row.nanoAnswer else { return caption(row.entry) }
    let when = answer.date.map { time($0, now: now) } ?? row.entry.at
    return [when, answer.reportedNote].compactMap { $0 }.joined(separator: " · ")
  }

  /// What a resume queue held, skipped or failed, one line each: "Held arch/engineer: busy".
  static func resumeProblems(_ queue: AuditResumeQueue) -> [String] {
    func lines(_ verb: String, _ items: [AuditResumeQueue.Item], count: Int) -> [String] {
      if items.isEmpty {
        return count > 0 ? ["\(verb) \(count) \(count == 1 ? "agent" : "agents")"] : []
      }
      return items.map { item in
        let why = [item.reason, item.detail].filter { !$0.isEmpty }.joined(separator: ", ")
        return why.isEmpty ? "\(verb) \(item.agent)" : "\(verb) \(item.agent): \(why)"
      }
    }
    return lines("Held", queue.held, count: queue.heldCount)
      + lines("Skipped", queue.skipped, count: queue.skippedCount)
      + lines("Failed", queue.failed, count: queue.failedCount)
  }

  /// The entry's first line: what happened, in a few words; scki's words first, for the
  /// kinds and events it words (`eventHeadline`: a sandbox denial, a rules change, a refused
  /// or paired phone, an agent deleted, a pass granted, an alert's push or banner).
  static func title(_ entry: AuditEntry) -> String {
    if let headline = entry.eventHeadline { return headline }
    switch entry.kind {
    case AuditKind.toolCall:
      return entry.tool.map(AuditTrailRows.normalised) ?? "Tool call"
    case AuditKind.approval:
      // A gate with choices names the choice ("Answered No"); else approved or declined.
      let subject = entry.subject.map(AuditTrailRows.normalised) ?? "a call"
      if let choice = entry.choice {
        return "Answered \(ApprovalChoices.label(forID: choice)): \(subject)"
      }
      let answer = entry.answer == "declined" ? "Declined" : "Approved"
      return "\(answer) \(subject)"
    case AuditKind.scriptRun:
      return entry.fields["script"]?.string ?? "Script run"
    case AuditKind.agent:
      return "Agent \(entry.event ?? "event")"
    case AuditKind.mail:
      let from = entry.fields["from"]?.string ?? "?"
      let to = entry.fields["to"]?.string ?? "?"
      return "Mail \(from) → \(to)"
    case AuditKind.audit:
      return "Audit log \(entry.event ?? "event")"
    case AuditKind.notification:
      switch entry.event {
      case AuditNotificationEvent.asked?: return "Notification asked"
      case AuditNotificationEvent.shown?: return entry.fields["title"]?.string ?? "Notification shown"
      case AuditNotificationEvent.dismissed?: return "Notification dismissed"
      case AuditNotificationEvent.ended?: return "Ask ended"
      case AuditNotificationEvent.pushFailed?: return "Push failed"
      default: return "Notification \(entry.event ?? "event")"
      }
    case AuditKind.harness:
      if let queue = AuditTrailRows.rows([entry]).first?.resumeQueue { return queue.headline }
      return entry.event == "started" ? "Harness started" : "Harness \(entry.event ?? "event")"
    default:
      return entry.kind
    }
  }

  /// The entry's second line: the command, the arguments, the subject; nil when there is none.
  static func detail(_ entry: AuditEntry) -> String? {
    switch entry.kind {
    case AuditKind.toolCall:
      guard case .object(let args) = entry.args, !args.isEmpty else { return nil }
      if let command = args["command"] { return valueText(command) }
      return args.keys.sorted().map { "\($0): \(valueText(args[$0] ?? .null))" }
        .joined(separator: ", ")
    case AuditKind.mail:
      return entry.fields["subject"].map(valueText)
    case AuditKind.scriptRun:
      return entry.fields["arguments"].map(valueText)
    case AuditKind.agent:
      return entry.fields["reason"]?.string ?? entry.fields["role"]?.string
    case AuditKind.notification:
      return (entry.fields["text"] ?? entry.fields["body"]).map(valueText)
    case AuditKind.harness:
      return entry.fields["version"]?.string.map { "version \($0)" }
    case AuditKind.config:
      return entry.fields["files"].map(valueText)
    case AuditKind.access:
      return entry.fields["client_name"]?.string ?? entry.fields["path"]?.string
    default:
      return nil
    }
  }

  /// The row's last line: who and when (`CODE/NAME`, the time).
  static func caption(_ entry: AuditEntry) -> String {
    [entry.agent, time(entry)].compactMap { $0 }.joined(separator: " · ")
  }

  /// The entry's time, short: today's as a time, an older one with its date.
  static func time(_ entry: AuditEntry, now: Date = Date()) -> String {
    guard let date = entry.date else { return entry.at }
    return time(date, now: now)
  }

  /// A time, short: today's as a time, an older one with its date.
  static func time(_ date: Date, now: Date = Date()) -> String {
    if Calendar.current.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    return date.formatted(date: .abbreviated, time: .shortened)
  }

  /// The SF Symbol for the entry's outcome or kind, and whether it is a failure (red).
  static func symbol(_ entry: AuditEntry) -> (name: String, isFailure: Bool) {
    switch entry.kind {
    case AuditKind.toolCall:
      switch entry.outcome {
      case "ok": return ("checkmark.circle.fill", false)
      case "declined": return ("hand.raised.fill", true)
      case "interrupted": return ("pause.circle.fill", true)
      default: return ("xmark.circle.fill", true)
      }
    case AuditKind.approval:
      if let choice = entry.choice, choice != ApprovalChoices.cancel {
        return ("text.bubble.fill", false)
      }
      return entry.answer == "declined" ? ("hand.raised.fill", true) : ("hand.thumbsup.fill", false)
    case AuditKind.scriptRun:
      return ("scroll", (entry.exitCode ?? 0) != 0)
    case AuditKind.agent:
      return ("person.crop.circle", false)
    case AuditKind.mail:
      return ("envelope", false)
    case AuditKind.notification:
      return ("bell.fill", entry.event == AuditNotificationEvent.pushFailed)
    case AuditKind.harness:
      return entry.event == "resume-queue"
        ? ("arrow.clockwise.circle", false) : ("server.rack", false)
    case AuditKind.sandbox:
      return ("xmark.shield", entry.isFence || entry.isAlert)
    case AuditKind.config:
      return ("gearshape", false)
    case AuditKind.access:
      return ("lock.iphone", entry.isAlert)
    default:
      return ("lock.shield", entry.isAlert)
    }
  }

  // MARK: An entry's fields

  /// One line of an entry's detail.
  struct Field: Identifiable, Equatable {
    /// The field's key on the wire (`args.command` for an argument).
    let key: String
    let label: String
    let value: String
    /// The writer withheld the value (`{"redacted":true,"len":N}`).
    let isRedacted: Bool

    var id: String { key }
  }

  /// The longest value that still shares its row with the label.
  static let stackedFieldLength = 24

  /// A field whose value is long (over `stackedFieldLength` characters), or any field at
  /// an accessibility type size, shows its label above the value at full width, so
  /// neither is squeezed into a narrow column; else label and value share the row.
  static func stacksField(_ value: String, accessibilitySize: Bool) -> Bool {
    accessibilitySize || value.count > stackedFieldLength
  }

  /// Every field of the entry, the common ones first, then the kind's own (an object's
  /// keys one line each, as `args.command`), then the chain's links. A redacted value reads
  /// "redacted, N bytes".
  static func fields(_ entry: AuditEntry) -> [Field] {
    var fields: [Field] = [
      Field(key: "kind", label: "Kind", value: entry.kind, isRedacted: false),
      Field(key: "seq", label: "Entry", value: String(entry.seq), isRedacted: false),
      Field(key: "at", label: "Time", value: entry.at, isRedacted: false),
    ]
    let common: [(String, String, String?)] = [
      ("agent", "Agent", entry.agent), ("conversation", "Conversation", entry.conversation),
      ("microspace", "Microspace", entry.microspace), ("host", "Host", entry.host),
    ]
    for (key, label, value) in common {
      if let value { fields.append(Field(key: key, label: label, value: value, isRedacted: false)) }
    }
    for key in entry.fields.keys.sorted() {
      guard let value = entry.fields[key] else { continue }
      if case .object(let inner) = value, redactedLength(value) == nil, !inner.isEmpty {
        for innerKey in inner.keys.sorted() {
          fields.append(field("\(key).\(innerKey)", label: "\(key) › \(innerKey)", inner[innerKey] ?? .null))
        }
      } else {
        fields.append(field(key, label: key, value))
      }
    }
    if let prev = entry.prev { fields.append(Field(key: "prev", label: "Previous hash", value: prev, isRedacted: false)) }
    if let hash = entry.hash { fields.append(Field(key: "hash", label: "Hash", value: hash, isRedacted: false)) }
    return fields
  }

  private static func field(_ key: String, label: String, _ value: AuditValue) -> Field {
    Field(key: key, label: label, value: valueText(value), isRedacted: redactedLength(value) != nil)
  }

  /// The length a redacted value stood for: `{"redacted":true,"len":N}`.
  static func redactedLength(_ value: AuditValue) -> Int? {
    guard case .object(let object) = value, object["redacted"]?.bool == true else { return nil }
    return object["len"]?.int ?? 0
  }

  /// A value as the screen writes it: a redacted one as "redacted, N bytes".
  static func valueText(_ value: AuditValue) -> String {
    if let length = redactedLength(value) { return "redacted, \(length) bytes" }
    return value.text
  }

  // MARK: The filter

  /// The choices the filter sheet offers. The wire has no index of the log, so they come
  /// from the entries held, with the known kinds, categories and outcomes, and whatever
  /// the filter already names (so a choice made never disappears).
  struct FilterOptions: Equatable {
    var agents: [String]
    var microspaces: [String]
    var kinds: [String]
    var categories: [String]
    var outcomes: [String]
  }

  static func options(entries: [AuditEntry], filter: AuditFilter) -> FilterOptions {
    func merged(_ known: [String], _ seen: [String?], _ chosen: [String]) -> [String] {
      var all = known
      for value in seen.compactMap({ $0 }) + chosen where !all.contains(value) { all.append(value) }
      return known.isEmpty ? all.sorted() : all
    }
    return FilterOptions(
      agents: merged([], entries.map(\.agent), filter.agents),
      microspaces: merged([], entries.map(\.microspace), filter.microspaces),
      kinds: merged(AuditKind.known, entries.map(\.kind), filter.kinds),
      categories: merged(knownCategories, entries.map(\.category), filter.categories),
      outcomes: merged(knownOutcomes, entries.map(\.outcome), filter.outcomes))
  }

  /// A moment as the filter's `since` and `until` take it: as an entry's `at` is written,
  /// with this iPhone's offset (`2026-11-22 00:00:00+11:00`).
  static func wireTime(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ssxxx"
    return formatter.string(from: date)
  }

  /// How many parts of the filter are set, for the toolbar's badge.
  static func activeCount(_ filter: AuditFilter) -> Int {
    var count = 0
    for list in [filter.agents, filter.microspaces, filter.kinds, filter.categories, filter.outcomes]
    where !list.isEmpty { count += 1 }
    if filter.sandboxed != nil { count += 1 }
    if filter.since != nil { count += 1 }
    if filter.until != nil { count += 1 }
    if let text = filter.text, !text.trimmingCharacters(in: .whitespaces).isEmpty { count += 1 }
    if filter.notable { count += 1 }
    return count
  }

  // MARK: The banner and the notes

  /// The red banner: the log was altered (an anchor alarm, or the harness's own check
  /// found the chain broken), naming the entries.
  struct Banner: Equatable {
    let seqs: [Int]
    let lines: [String]

    var title: String {
      seqs.isEmpty
        ? "Audit log altered"
        : "Audit log altered: \(seqs.count == 1 ? "entry" : "entries") \(seqs.map(String.init).joined(separator: ", "))"
    }
  }

  /// The banner for these alarms and this chain; nil when the log looks whole.
  static func banner(alarms: [AuditAlarm], chain: AuditChain?) -> Banner? {
    var seqs: [Int] = []
    var lines: [String] = []
    for alarm in alarms {
      if !seqs.contains(alarm.seq) { seqs.append(alarm.seq) }
      if !lines.contains(alarm.message) { lines.append(alarm.message) }
    }
    if let chain, !chain.ok {
      for brk in chain.breaks where brk.isAlteration {
        if !seqs.contains(brk.seq) { seqs.append(brk.seq) }
        let line = AuditAlarm.chainBroken(seq: brk.seq, kind: brk.kind).message
        if !lines.contains(line) { lines.append(line) }
      }
      if lines.isEmpty { lines.append("The Mac's own check says the chain is broken.") }
    }
    guard !lines.isEmpty else { return nil }
    return Banner(seqs: seqs.sorted(), lines: lines)
  }

  /// Said beside the banner while this connection's verify was refused (`isUnverified`).
  static let unverifiedText = "Couldn't check this log against this iPhone's record."

  /// What the audit warnings show: the red banner, the line saying the log couldn't be
  /// checked (whenever the session says so, whatever the alarms), and the anchor file's
  /// problem. Each stands alone.
  struct Warnings: Equatable {
    var banner: Banner?
    var unverified: String?
    var anchorProblem: String?

    var isEmpty: Bool { banner == nil && unverified == nil && anchorProblem == nil }
  }

  static func warnings(
    alarms: [AuditAlarm], chain: AuditChain?, isUnverified: Bool, anchorProblem: String?
  ) -> Warnings {
    Warnings(
      banner: banner(alarms: alarms, chain: chain),
      unverified: isUnverified ? unverifiedText : nil,
      anchorProblem: anchorProblem)
  }

  /// A refusal's heading; its detail is shown under it as the harness wrote it.
  static func refusalTitle(_ refusal: AuditRefusal) -> String {
    switch refusal.kind {
    case .query: "The Mac refused the search"
    case .follow: "The Mac refused to follow the log"
    case .verify: "The Mac refused the check"
    case .notified: "The Mac refused a notification's report"
    case .seen: "The Mac refused the seen mark"
    case .nano: "The Mac refused the phone agents' entries"
    case .other(let kind): "The Mac refused a request (\(kind))"
    }
  }

  /// The hint that older history was trimmed: "History starts after 2026-08-01."
  static func firstKeptHint(_ chain: AuditChain?) -> String? {
    guard let day = chain?.firstKept?.day, !day.isEmpty else { return nil }
    return "History starts after \(day)."
  }
}

/// One visit to the Audit trail, and the seen mark the Mac and the phone share (arch's
/// `docs/audit-trail-design.md`, "Seen"): the mark the screen opened with, so the rows above
/// it stay bold for the whole visit however the mark moves, and marking the newest entry
/// shown seen once a page has arrived. No per-row mark, and no Mark All Read: opening the
/// trail is that.
@MainActor
struct AuditVisit: Equatable {
  /// The seen mark when the screen opened; nil until the chain is known (nothing is bold then).
  private(set) var openedMark: Int?

  /// The screen opened, or the chain became known while it is open: keeps the mark, once.
  mutating func open(_ audit: AuditSession) {
    guard openedMark == nil, audit.chain != nil else { return }
    openedMark = audit.seen
  }

  /// Whether a row is new this visit: above the mark the screen opened with.
  func isNew(_ seq: Int) -> Bool {
    guard let openedMark else { return false }
    return seq > openedMark
  }

  /// The entries shown changed (a page arrived, or one was appended while open): the newest
  /// shown is marked seen (`audit-seen`, sent only when it is above the mark), but only when
  /// the filter shows every entry the badge counts (`coversUnseen`): under Mail, say, marking
  /// the newest mail would count off a release never on screen. Whether it was sent.
  @discardableResult
  func shown(_ audit: AuditSession) -> Bool {
    guard openedMark != nil, Self.coversUnseen(audit.filter) else { return false }
    return audit.markNewestSeen()
  }

  /// Whether a filter shows every entry the badge counts: All (no filter), Actions (only the
  /// routine entries hidden, none of which the badge counts), or the notable set alone
  /// (Releases and installs on a harness with the mark). Any other narrows it.
  static func coversUnseen(_ filter: AuditFilter) -> Bool {
    filter == AuditFilter() || filter == AuditFilter(hideRoutine: true)
      || filter == AuditFilter(notable: true)
  }
}
