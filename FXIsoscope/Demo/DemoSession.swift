import Foundation

/// One session of a pretend harness (`DemoHarness`): an agent, a terminal, a viewer or
/// the mover, with what it shows. It writes its own traffic: the payloads of its
/// `event`s, as JSON text, which the harness sends on. Touched only on its harness's
/// queue.
final class DemoSession: @unchecked Sendable {
  enum Gate: Equatable {
    case prompt
    case approve(command: String, detail: String)
    case reply(String)
  }

  enum Entry {
    case user(String)
    case assistant(String)
    /// A tool call with its full arguments, as MICA records it (`tool_call`); its call id is
    /// `call-<seq>` unless given (the audit trail's Show in Transcript finds `toolu_d1`).
    case tool(String, arguments: [String: Any], callID: String? = nil)
    /// A call's result (`tool_result`), naming its call by id: the text the model got,
    /// for the detail screen (item 131708); `show` is the text the human is shown as it
    /// is (`format`, `text`, `base`), drawn as a card under the call (item 084235).
    case toolResult(String, callID: String, ok: Bool, content: String, show: [String: Any]? = nil)
    /// A compaction (`compaction`): its summary and the context's size before and after.
    case compaction(summary: String, preTokens: Int, postTokens: Int)
    /// A line the harness queued with no text of its own, only its turn context (e.g. a
    /// `[resumed: …]` note after a cut-off turn): drawn as the note alone, no empty row.
    case note(context: String)
  }

  /// The turn context the next live line of the user's carries (e.g. a `[restart: …]` note),
  /// as MICA files it beside the text; used once.
  var nextContext: String?

  /// Given by the harness when it's added.
  var id = ""
  let kind: String
  let location: String

  // An agent's.
  var title = ""
  var stamp: String?
  var cwd: String?
  var state: String?
  var gate: Gate?
  /// What MICA says once an approval is approved.
  var afterApproval = "Done: it ran without a hitch."
  /// What an approved command prints as it runs (`tool-output`), a chunk at a time, before
  /// its result; none, and the answer comes straight after the approval.
  var runOutput: [(stream: String, text: String)] = []
  /// The network an approved command reaches as it starts: MICA's `net` reports (the
  /// object without its `call`, which the run fills in), each sent as its notice.
  var runNetwork: [(text: String, net: [String: Any])] = []
  private var calls = 0
  /// Writes an entry every `DemoScenario.streamingInterval` (the `streaming` scenario), until
  /// it waits on an approval it asked for (`asks`).
  var writesOutput = false
  /// The `streamLoad` scenario: the agent streams a reply of this many chunks once the phone
  /// attaches to it (0: none).
  var loadChunks = 0
  /// The model's thinking so far this turn, sent as a `thinking-delta` when the phone attaches
  /// (the Model Output sheet, item 094510); nil: none.
  var thinking: String?
  var mail: Int?
  /// The agent's own progress, as `set-progress` reports it (`done`, `total`, `label`).
  var progress: [String: Any]?
  /// The call an approved command has open while it runs: the summary says `tool` and
  /// `open_call` (item 114834) until its result.
  var openCall: (tool: String, call: String)?
  /// The harness's pause is going: its blank Enters, until MICA is away.
  var pausing = false
  /// Its MICA takes the harness's `unpause` (the summary's `can_unpause` while paused).
  var takesUnpause = true
  /// The agent is kept awake (Keep Awake, `/stay-awake-on`; `/stay-awake-off` undoes it): the summary's
  /// `stay_awake`, sent only when true; the harness won't put it to sleep.
  var staysAwake = false
  /// The agent is starred (the summary's `starred`, sent only when true).
  var starred = false
  /// The agent runs on the emergency provider (the summary's `emergency`, sent only when true).
  var emergency = false
  /// Its MICA names the `stay-awake` feature (the summary's `can_stay_awake`).
  var takesStayAwake = true
  private(set) var queued: [(id: String, text: String, client: Int?)] = []
  private var nextQueued = 1
  private var history: [(seq: Int, entry: Entry)] = []
  private var seq = 0

  // A terminal's.
  var rows = 24
  var cols = 80
  var controller: Int? = 1
  /// The harness's paused label (fx-macroharness 1.5.0).
  var paused = false
  private var screen = ""
  private var typing = ""

  // A viewer's.
  private(set) var viewer: (path: String, microspace: String, text: String)?

  // An editor's: whether the phone is its writer (else the Mac is), the revision its text is
  // at and the revision on disk (the Mac autosaves).
  private(set) var phoneWrites = false
  private(set) var editorRev = 1
  private(set) var editorSavedRev = 1

  /// What having this in a demo editor's text, as the writer typed it, does (the demo has no
  /// Mac to take over by itself): the Mac takes the editor over.
  static let macTakesOverCue = "mac-takes-over"
  /// What typing this into a demo editor's text does: the file changes on disk under the phone's
  /// edits, so the editor merges (`editor-merge`: two differences, one a change and one a line
  /// only the disk has).
  static let diskChangesCue = "disk-changes"
  /// The merge the demo editor waits on: the disk's text.
  private(set) var mergeDisk: String?
  /// An agent attached to a file (item 084222): its package, from the microspace's root,
  /// and the file it names, beside the package.
  var attached: (package: String, about: String)?

  // A folder session's shell `1` (an agent's): sized elsewhere until a watcher takes control.
  var hasShell = false
  var shellController: Int? = 1
  var shellRows = 24
  var shellCols = 80
  /// An approved command runs in shell `1` (`shell-command`, its output, `shell-done`), so
  /// its transcript row opens the terminal at it (the `shellRun` scenario).
  var runsInShell = false
  /// Shell `1` lists a command running in the background, so Active shows its row.
  var shellBusy = false
  /// What shell `1` has printed since it opened, after its first prompt; a watcher who
  /// attaches later is sent it all again in the redraw.
  private var shellPrinted = ""
  private var shellCommands = 0

  // The mover's: how many messages it holds, and the window's root (set as the harness
  // adds it), under which its demo messages' mailboxes sit.
  var held: Int?
  var root = ""

  // The audit session's: the log, oldest first, each with its seq, hash and prev.
  private(set) var auditEntries: [[String: Any]] = []
  /// The seen mark (UX wave 3): the newest seq the phone's human has seen; the rest is new.
  private(set) var auditSeen = 0

  private init(kind: String, location: String) {
    self.kind = kind
    self.location = location
  }

  static func agent(
    at location: String, title: String, stamp: String, history: [Entry],
    state: String = "idle", gate: Gate? = .prompt, cwd: String? = nil
  ) -> DemoSession {
    let session = DemoSession(kind: "agent", location: location)
    session.title = title
    session.stamp = stamp
    session.state = state
    session.gate = gate
    session.cwd = cwd
    for entry in history { session.record(entry) }
    return session
  }

  static func terminal(at location: String, cwd: String) -> DemoSession {
    let session = DemoSession(kind: "terminal", location: location)
    session.cwd = cwd
    session.screen = session.promptText
    return session
  }

  /// A viewer of `path` (relative to `microspace`): its location is the file's folder.
  static func viewer(path: String, microspace: String, text: String) -> DemoSession {
    let folder = (path as NSString).deletingLastPathComponent
    let location = folder.isEmpty ? microspace : (microspace == "." ? folder : microspace + "/" + folder)
    let session = DemoSession(kind: "viewer", location: location)
    session.viewer = (path, microspace, text)
    return session
  }

  /// An agent attached to the file `path` (from `microspace`'s root): a folder agent whose
  /// package sits beside the file and names it (item 084222).
  static func attachedAgent(
    toFile path: String, microspace: String, title: String, stamp: String, history: [Entry]
  ) -> DemoSession {
    let session = agent(at: microspace, title: title, stamp: stamp, history: history, cwd: microspace)
    session.attached = (path + ".agent", (path as NSString).lastPathComponent)
    return session
  }

  /// An editor of `path` (fx-macroharness 1.90.0): listed as a viewer is, its location the
  /// file's folder. It answers `editor-refresh` with its text (a small Markdown file unless
  /// given one). `writer` is whether the phone is its writer: an editor the phone starts is
  /// (the harness gives it the role from the first frame), one opened on the Mac has the
  /// Mac for its writer until the phone takes over.
  static func editor(
    path: String, microspace: String, writer: Bool = false,
    text: String = "# Design\n\nA small file for the editor.\n\n- first\n- second\n\n```swift\nlet answer = 42\n```\n"
  ) -> DemoSession {
    let folder = (path as NSString).deletingLastPathComponent
    let location = folder.isEmpty ? microspace : (microspace == "." ? folder : microspace + "/" + folder)
    let session = DemoSession(kind: "editor", location: location)
    session.viewer = (path, microspace, text)
    session.phoneWrites = writer
    return session
  }

  static func mover(held: Int) -> DemoSession {
    let session = DemoSession(kind: "mover", location: ".")
    session.held = held
    return session
  }


  /// The audit session (fx-microprotocol 5.16.0), served by the harness itself: a short,
  /// whole log under `root`: a tool call let through by an approval, a reported script run
  /// folded under its call, a failed call, an unsandboxed one, an agent started and a mail;
  /// the push asking for the unsandboxed call's approval, and a resume queue with one held.
  /// The seen mark stands before the release, so the newest few are new.
  static func audit(root: String) -> DemoSession {
    let session = DemoSession(kind: HarnessKinds.audit, location: ".")
    session.root = root
    let mine = root + "/scopes/fx-isoscope"
    let common: [String: Any] = [
      "agent": "isos/engineer", "conversation": "20261111-090000", "microspace": mine,
      "host": "home-mac",
    ]
    let own: [[String: Any]] = [
      ["kind": "agent", "at": "2026-11-22 09:00:00+11:00", "event": "started", "by": "arch/coordinator", "role": "engineer", "model": "opus"],
      ["kind": "tool-call", "at": "2026-11-22 09:01:00+11:00", "tool": "run-shell", "call_id": "toolu_d1", "args": ["command": "git status --short"], "sandboxed": true, "outcome": "ok", "duration_ms": 120, "exit_code": 0],
      ["kind": "notification", "at": "2026-11-22 09:01:50+11:00", "event": "asked", "ask": "1", "ask_kind": "approval", "session_kind": "agent", "subject": "run-shell-unsandboxed", "text": "git push", "call_id": "toolu_d2", "pushed": 1],
      ["kind": "notification", "at": "2026-11-22 09:01:52+11:00", "event": "shown", "ask": "1", "session_kind": "agent", "client": "phone", "title": "Approval", "body": "git push"],
      ["kind": "approval", "at": "2026-11-22 09:02:02+11:00", "subject": "run-shell-unsandboxed", "answer": "approved", "via": "phone", "ask": "1", "call_id": "toolu_d2"],
      ["kind": "tool-call", "at": "2026-11-22 09:02:05+11:00", "tool": "run-shell-unsandboxed", "call_id": "toolu_d2", "args": ["command": "git push"], "sandboxed": false, "outcome": "ok", "duration_ms": 2400, "exit_code": 0, "category": "push"],
      ["kind": "tool-call", "at": "2026-11-22 09:03:00+11:00", "tool": "mcp__mica__run-reported-script", "call_id": "toolu_d3", "args": ["name": "release-ipa", "arguments": ["version": "1.130.0"]], "sandboxed": true, "outcome": "error", "duration_ms": 95000],
      ["kind": "script-run", "at": "2026-11-22 09:04:35+11:00", "run_id": "20261121220435-d3d3", "script": "release-ipa", "tier": "reported", "sandboxed": false, "arguments": ["version": "1.130.0"], "exit_code": 1, "error": "no tag at HEAD", "duration_ms": 94800, "call_id": "toolu_d3"],
      ["kind": "tool-call", "at": "2026-11-22 09:05:00+11:00", "tool": "write-file", "call_id": "toolu_d4", "args": ["path": "docs/notes.md", "content": ["redacted": true, "len": 2048]], "sandboxed": true, "outcome": "ok", "duration_ms": 8],
      ["kind": "mail", "at": "2026-11-22 09:06:00+11:00", "from": "isos", "to": "arch", "id": "20261121220600-isos-arch", "subject": "done, untested", "urgent": false],
      ["kind": "harness", "at": "2026-11-22 09:07:00+11:00", "event": "resume-queue", "mode": "usage", "resumed": ["isos/engineer"], "held": [["agent": "macs/engineer", "reason": "busy", "detail": "a build is running"]], "skipped": [Any](), "failed": [Any]()],
    ]
    var prev = ""
    for (index, fields) in own.enumerated() {
      var entry = common.merging(fields) { _, new in new }
      let seq = index + 1
      entry["v"] = 1
      entry["seq"] = seq
      entry["prev"] = prev
      entry["hash"] = String(format: "demo%04d", seq)
      prev = String(format: "demo%04d", seq)
      session.auditEntries.append(entry)
    }
    // New since the mark: the failed release-ipa call onwards (its script run and the resume
    // queue are the notable ones, so the badge says 2).
    session.auditSeen = 6
    return session
  }

  /// The chain every audit frame carries: whole, kept from the first entry.
  private var auditChain: [String: Any] {
    guard let last = auditEntries.last else { return ["ok": true, "breaks": [Any]()] }
    return [
      "ok": true, "breaks": [Any](),
      "head": ["seq": last["seq"] ?? 0, "hash": last["hash"] ?? "", "at": last["at"] ?? ""],
      "first_kept": ["seq": 1, "prev": "", "day": ""],
      "seen": auditSeen,
      "unseen": auditEntries.filter { ($0["seq"] as? Int ?? 0) > auditSeen && Self.auditNotable($0) }.count,
    ]
  }

  /// The snapshot sent on attach: the chain, no entries.
  var auditSnapshot: String { Self.json(["type": "audit", "chain": auditChain]) }

  /// The notable entries, as the harness counts `unseen` (scki's `AuditEntry.isNotable`).
  private static func auditNotable(_ entry: [String: Any]) -> Bool {
    switch entry["kind"] as? String {
    case "script-run": true
    case "tool-call": ["release", "install"].contains(entry["category"] as? String ?? "")
    case "agent": entry["by"] != nil
    case "harness": entry["event"] as? String == "resume-queue"
    case "mail": entry["first_from_other"] as? Bool == true
    case "audit": entry["event"] as? String == "break"
    default: false
    }
  }

  /// The routine entries the Actions view leaves out, as the harness applies `hide_routine`
  /// (scki's `AuditEntry.isRoutine`; since scki 24.0.0 the app no longer hides them itself).
  private static func auditRoutine(_ entry: [String: Any]) -> Bool {
    let event = entry["event"] as? String
    switch entry["kind"] as? String {
    case "tool-call":
      let outcome = entry["outcome"] as? String
      return entry["sandboxed"] as? Bool == true && entry["category"] == nil
        && (outcome == "ok" || outcome == "error")
    case "harness": return event == "started"
    case "audit": return event == "trimmed" || event == "torn" || event == "dropped"
    default: return false
    }
  }

  /// Appends an entry to the log, chained to the last, as the harness writes one.
  private func appendAudit(_ fields: [String: Any]) {
    var entry = fields
    let seq = (auditEntries.last?["seq"] as? Int ?? 0) + 1
    entry["v"] = 1
    entry["seq"] = seq
    entry["prev"] = auditEntries.last?["hash"] ?? ""
    entry["hash"] = String(format: "demo%04d", seq)
    entry["at"] = entry["at"] ?? "2026-11-22 09:10:00+11:00"
    entry["host"] = "home-mac"
    auditEntries.append(entry)
  }

  /// Every `audit-notified` the demo has been sent, oldest first: what the tests check.
  private(set) var auditNotified: [[String: Any]] = []

  /// The answer to an audit session's input: a page, the hashes, the new seen mark, the
  /// entry a notification's report wrote, or nothing for a follow; nil for a request it
  /// doesn't know.
  func auditAnswer(_ payload: [String: Any]) -> String? {
    switch payload["type"] as? String {
    case "audit-query":
      let filter = payload["filter"] as? [String: Any] ?? [:]
      let before = payload["before"] as? Int ?? Int.max
      let limit = payload["limit"] as? Int ?? 200
      let matching = auditEntries.reversed().filter {
        ($0["seq"] as? Int ?? 0) < before && Self.auditMatches($0, filter)
      }
      let page = Array(matching.prefix(limit))
      var frame: [String: Any] = ["type": "audit-page", "entries": page, "chain": auditChain]
      if matching.count > limit, let last = page.last?["seq"] { frame["next"] = last }
      return Self.json(frame)
    case "audit-follow":
      return ""
    case "audit-verify":
      let seqs = payload["seqs"] as? [Int] ?? []
      let hashes = seqs.map { seq -> [String: Any] in
        let hash = auditEntries.first { $0["seq"] as? Int == seq }?["hash"]
        return ["seq": seq, "hash": hash ?? NSNull()]
      }
      return Self.json(["type": "audit-hashes", "hashes": hashes, "chain": auditChain])
    case "audit-seen":
      // The mark only moves forward, and never past the head.
      let seq = min(payload["seq"] as? Int ?? 0, auditEntries.last?["seq"] as? Int ?? 0)
      auditSeen = max(auditSeen, seq)
      return Self.json(["type": "audit-seen", "chain": auditChain])
    case "audit-notified":
      // Written as a `shown` notification entry; the followers would get it as an event.
      auditNotified.append(payload)
      var entry: [String: Any] = [
        "kind": "notification", "event": "shown", "client": "phone",
        "what": payload["what"] ?? "", "title": payload["title"] ?? "", "body": payload["body"] ?? "",
      ]
      if let ask = payload["ask"] { entry["ask"] = ask }
      appendAudit(entry)
      return ""
    default:
      return nil
    }
  }

  /// The filter's lists, `sandboxed`, `text`, `notable` and `hide_routine`, as the harness
  /// reads them (the demo's times are all one morning, so `since` and `until` keep everything).
  private static func auditMatches(_ entry: [String: Any], _ filter: [String: Any]) -> Bool {
    let lists = [
      ("agents", "agent"), ("microspaces", "microspace"), ("kinds", "kind"),
      ("categories", "category"), ("outcomes", "outcome"),
    ]
    for (key, field) in lists {
      guard let wanted = filter[key] as? [String], !wanted.isEmpty else { continue }
      guard let value = entry[field] as? String, wanted.contains(value) else { return false }
    }
    if let sandboxed = filter["sandboxed"] as? Bool, entry["sandboxed"] as? Bool != sandboxed {
      return false
    }
    if filter["notable"] as? Bool == true, !auditNotable(entry) { return false }
    if filter["hide_routine"] as? Bool == true, auditRoutine(entry) { return false }
    if let text = filter["text"] as? String, !text.isEmpty,
      !json(entry).localizedCaseInsensitiveContains(text)
    {
      return false
    }
    return true
  }


  // MARK: As the harness lists it

  var listed: [String: Any] {
    ["session": id, "kind": kind, "location": location, "watchers": 1, "summary": summary]
  }

  var summary: [String: Any] {
    var summary: [String: Any] = [:]
    switch kind {
    case "agent":
      summary = agentSummary
    case "terminal":
      summary["rows"] = rows
      summary["cols"] = cols
      summary["controller"] = controller
      summary["cwd"] = cwd
      summary["paused"] = paused
      summary["running"] = false  // its commands finish at once
    case "viewer":
      summary["path"] = viewer?.path
      summary["microspace"] = viewer?.microspace
      summary["state"] = "ok"
    case "editor":
      summary["path"] = viewer?.path
      summary["microspace"] = viewer?.microspace
      summary["state"] = "ok"
      summary["unsaved"] = true
    case "mover":
      summary["held"] = held
    default:
      break
    }
    return summary
  }

  /// An agent's summary, as its session lists it.
  private var agentSummary: [String: Any] {
    var summary: [String: Any] = [:]
    do {
      summary["state"] = state
      summary["activity"] = activity
      summary["gate"] = gateName
      summary["title"] = title
      summary["conversation"] = stamp
      summary["provider"] = "claude"
      summary["cwd"] = cwd
      summary["mail"] = mail
      summary["progress"] = progress
      if let openCall {
        summary["tool"] = true
        summary["open_call"] = ["tool": openCall.tool, "call": openCall.call]
      }
      summary["queued"] = queued.map { entry -> [String: Any] in
        var item: [String: Any] = ["id": entry.id, "source": "watcher", "text": entry.text]
        item["client"] = entry.client
        return item
      }
      summary["pausing"] = pausing
      summary["can_unpause"] = canUnpause
      if staysAwake { summary["stay_awake"] = true }
      if starred { summary["starred"] = true }
      if emergency { summary["emergency"] = true }
      summary["can_stay_awake"] = takesStayAwake
      // The name is the package folder's (153922): a rename moves the folder, so `title` it is.
      summary["package"] = attached?.package ?? "\(title).agent"
      if let attached { summary["about"] = attached.about }
      if hasShell, kind == "agent" {
        summary["shells"] = shellsSummary
      }
    }
    return summary
  }

  /// Shell `1`, as the summary lists it: idle, or busy with a command in the background.
  private var shellsSummary: [[String: Any]] {
    var shell: [String: Any] = ["name": "1", "sandboxed": true, "busy": shellBusy]
    if shellBusy {
      shell["command"] = ["id": "b1", "text": "cargo build", "origin": "agent", "state": "background"]
    }
    return [shell]
  }

  private var activity: String? {
    switch state {
    case "approval": "approval"
    case "waiting": "question"
    case "paused": "away"
    case let state?: state
    case nil: nil
    }
  }

  /// For a failing UI test's summary (`DemoStateBoard`): what the harness holds, not what
  /// it last sent.
  var demoState: String {
    "\(id) \(title): state \(state ?? "none"), gate \(gateName ?? "none"), pausing \(pausing)"
  }

  private var gateName: String? {
    switch gate {
    case .prompt: "prompt"
    case .approve: "approve"
    case .reply: "reply"
    case nil: nil
    }
  }

  // MARK: An agent's traffic

  /// What a watcher attaching is sent: MICA's hello and state, the conversation so far,
  /// then the gate open now.
  func catchUp(client: Int?) -> [String] {
    switch kind {
    case "agent":
      var lines = opening()
      lines.append(Self.json(["type": "history-begin", "conversation": stamp ?? "", "reason": "request"]))
      for (seq, entry) in history { lines.append(Self.json(["type": "history", "entry": Self.entry(seq, entry)])) }
      lines.append(Self.json(["type": "history-done", "omitted": 0]))
      lines += thinkingLines()
      lines += gateLines()
      return lines + shellLines(client: client)
    case "terminal":
      return [sizeEvent(client: client), output("\u{1B}c" + screen)]
    case "mover":
      return moverCatchUp
    case HarnessKinds.audit:
      return [auditSnapshot]
    default:
      return []
    }
  }

  /// What its first watcher is sent as it starts.
  func startup(client: Int?) -> [String] {
    switch kind {
    case "agent":
      gate = .prompt
      state = "idle"
      // A resumed conversation replays its history as MICA starts on it.
      var lines = opening()
      if !history.isEmpty {
        lines.append(Self.json(["type": "history-begin", "conversation": stamp ?? "", "reason": "start"]))
        for (seq, entry) in history { lines.append(Self.json(["type": "history", "entry": Self.entry(seq, entry)])) }
        lines.append(Self.json(["type": "history-done", "omitted": 0]))
      }
      return lines + gateLines()
    case "terminal":
      return [sizeEvent(client: client), output(screen)]
    case HarnessKinds.audit:
      return [auditSnapshot]
    case "editor":
      // The editor sends its starter the text unasked.
      return editorContent(tag: nil)
    default:
      return []
    }
  }

  // MARK: A mover's traffic

  /// fx-macromail's catch-up for a late watcher: hello, the microboxes, and each held
  /// message.
  private var moverCatchUp: [String] {
    var lines = [
      Self.json(["type": "hello", "protocol": 1, "version": "0.5.0", "interval_seconds": 5]),
      moverMicroboxes,
    ]
    for index in 0..<(held ?? 0) { lines.append(Self.json(heldMessage(index))) }
    return lines
  }

  /// The demo's isos mailbox, its receiver the Phone notifications agent (`DemoWindows`), so
  /// the Macromail screen shows the receiver's envelope.
  var moverMicroboxes: String {
    let box: [String: Any] = [
      "path": root + "/scopes/fx-isoscope", "address": "isos", "state": "ok", "waiting": held ?? 0, "held": held ?? 0, "inbox": 1,
      "recipient": "20261111-090000", "inbox_messages": [[String: Any]](),
    ]
    return Self.json(["type": "microboxes", "microboxes": [box]])
  }

  /// A message in `microspace`'s `.microspace/mail/<box>/` (absolute); with no `box`, the
  /// mailbox itself.
  private func mailFolder(_ microspace: String, _ box: String?) -> String {
    let base = root + "/" + microspace + "/.microspace/mail/"
    return box.map { base + $0 + "/" } ?? base
  }

  /// The demo's `index`th held message: `held` as the mover sends it.
  private func heldMessage(_ index: Int) -> [String: Any] {
    let isos = index % 2 == 0
    let id = isos ? "2026111907\(10 + index)00-isos-arch.md" : "2026111907\(10 + index)00-isos-macs.md"
    return [
      "type": "held", "id": id, "path": mailFolder("scopes/fx-isoscope", "outbox") + id,
      "reason": isos ? "unknown-address" : "recipient-down",
      "detail": isos ? "no microbox has the address 'arch'" : "its microbox is missing",
      "subject": isos ? "Macromail on the phone: built" : "Which contract field?",
    ]
  }

  /// What a `collect-deliver` does: the mover delivers a message and says so.
  func moverDelivered() -> String {
    let id = "20261119090000-arch-isos.md"
    return Self.json([
      "type": "delivered", "id": id, "from": "arch", "to": "isos",
      "from_path": mailFolder("scopes/fx-agents-arch", "archive") + id,
      "to_path": mailFolder("scopes/fx-isoscope", "inbox") + id,
      "at": "2026-11-19T09:00:00+11:00", "subject": "Test and release",
    ])
  }

  private func opening() -> [String] {
    var lines = [
      Self.json([
        "type": "hello", "protocol": 2, "version": "1.80.0",
        "features": ["replay-requests", "live-entries"],
      ]),
      Self.json(["type": "provider-changed", "name": "claude"]),
      Self.json(["type": "conversation-changed", "id": title, "stamp": stamp ?? ""]),
    ]
    if let cwd { lines.append(Self.json(["type": "cwd-changed", "cwd": cwd])) }
    lines.append(Self.json(["type": "title", "activity": activity ?? "idle"]))
    lines.append(Self.usageLimits())
    return lines
  }

  /// A thinking turn in progress, for the Model Output sheet (item 094510). Sent after the
  /// history: replaying a user line starts a new turn and would forget it.
  private func thinkingLines() -> [String] {
    guard let thinking else { return [] }
    return [Self.json(["type": "thinking-delta", "text": thinking])]
  }

  /// The account's usage limits, as a harness replays them to a watcher that attaches
  /// (fx-microprotocol 1.79.0): the five-hour window a quarter used, the weekly one
  /// nearing its cap, so the gauge shows both tones.
  static func usageLimits(now: Date = .now) -> String {
    let seconds = Int(now.timeIntervalSince1970)
    let fiveHour = seconds + 2 * 3_600 + 30 * 60
    return json([
      "type": "usage-limits", "source": "claude-subscription", "observed_at": seconds,
      "status": "allowed", "resets_at": fiveHour, "limiting_window": "five_hour",
      "windows": [
        ["name": "five_hour", "utilization": 0.24, "resets_at": fiveHour, "status": "allowed"],
        [
          "name": "seven_day", "utilization": 0.83, "resets_at": seconds + 3 * 86_400,
          "status": "allowed_warning",
        ],
      ],
      "overage": ["status": "allowed", "in_use": false],
    ])
  }

  private func gateLines() -> [String] {
    switch gate {
    case .prompt:
      return Self.promptLines(title: title)
    case .approve(let command, let detail):
      return [Self.json(["type": "approve", "command": command, "detail": detail])]
    case .reply(let request):
      return [Self.json(["type": "reply", "request": request])]
    case nil:
      return []
    }
  }

  /// A new entry, kept for the next catch-up and returned as MICA sends it live: The user's
  /// message as an `entry` (`live-entries`), MICA's reply as an `answer` (a live `entry`
  /// of its own isn't drawn: the `answer` shows it).
  func entry(_ entry: Entry) -> String {
    let seq = record(entry)
    switch entry {
    case .user:
      var filed = Self.entry(seq, entry)
      if let context = nextContext {
        filed["context"] = context
        nextContext = nil
      }
      return Self.json(["type": "entry", "entry": filed])
    case .note: return Self.json(["type": "entry", "entry": Self.entry(seq, entry)])
    case .assistant(let text): return Self.json(["type": "answer", "text": text])
    case .tool(let tool, let arguments, _):
      // `attention` is required: a banner without it is dropped (scopekit's `Wire`). `args`
      // is the row's words, as MICA sends them: the command, or the path.
      let args = (arguments["command"] ?? arguments["path"]) as? String ?? ""
      return Self.json([
        "type": "tool-banner", "name": tool, "tool": tool, "args": args, "attention": "plain",
        "arguments": arguments,
      ])
    case .toolResult(let tool, let callID, let ok, let content, let show):
      var result: [String: Any] = [
        "type": "tool-result", "tool": tool, "ok": ok, "summary": "", "call": callID, "output": content,
      ]
      if let show { result["show"] = show }
      return Self.json(result)
    case .compaction(_, let pre, let post):
      // Live, MICA sends only its notice: no summary.
      return Self.json([
        "type": "notice", "text": "[compacted: \(pre) → \(post) tokens]", "voice": "harness", "blank_after": false,
      ])
    }
  }

  /// An approved command's `tool-banner`, with the `call` its `tool-output` and
  /// `tool-result` name (fx-microprotocol 1.81.0); kept for the next catch-up.
  func callBanner(command: String) -> (call: String, line: String) {
    calls += 1
    let call = "c\(calls)"
    let arguments = ["command": command]
    record(.tool("run-shell", arguments: arguments))
    return (
      call,
      Self.json([
        "type": "tool-banner", "name": "run-shell", "tool": "run-shell", "args": command,
        "attention": "plain", "arguments": arguments, "call": call,
      ])
    )
  }

  @discardableResult
  private func record(_ entry: Entry) -> Int {
    seq += 1
    history.append((seq, entry))
    return seq
  }

  /// MICA takes the turn: its gate closes.
  func working() -> [String] {
    blanks = 0
    gate = nil
    state = "working"
    return [Self.json(["type": "title", "activity": "working"])]
  }

  /// Blank Enters in a row at the prompt.
  private var blanks = 0

  /// A blank Enter at the prompt: MICA's title and prompt again, and after the third in a
  /// row it's away (paused), as MICA is.
  func blankEnter() -> [String] {
    blanks += 1
    gate = .prompt
    state = blanks >= 3 ? "paused" : "idle"
    return [Self.json(["type": "title", "activity": blanks >= 3 ? "away" : "idle"])] + gateLines()
  }

  /// Paused at its prompt, with a MICA that takes `unpause`.
  var canUnpause: Bool { state == "paused" && gate == .prompt && takesUnpause }

  /// The harness's `unpause`: back idle at the prompt, its blank Enters forgotten.
  func unpause() -> [String] {
    blanks = 0
    return atPrompt()
  }

  /// MICA asks to run `command`: its approval opens, and it writes nothing more while it
  /// waits, as MICA doesn't.
  func asks(command: String) -> [String] {
    gate = .approve(command: command, detail: "")
    state = "approval"
    writesAfterAnswer = writesOutput || writesAfterAnswer
    writesOutput = false
    return gateLines()
  }

  /// It wrote output before `asks`: it writes again once the approval is answered.
  private var writesAfterAnswer = false

  /// Its approval answered: the output `asks` stopped starts again.
  func answered() {
    if writesAfterAnswer { writesOutput = true }
    writesAfterAnswer = false
  }

  /// MICA is back at its prompt.
  func atPrompt() -> [String] {
    gate = .prompt
    state = "idle"
    return [Self.json(["type": "title", "activity": "idle"])] + gateLines()
  }

  func enqueue(_ text: String, client: Int?) -> String {
    let id = "q\(nextQueued)"
    nextQueued += 1
    queued.append((id, text, client))
    return id
  }

  func unqueue(_ id: String) -> Bool {
    guard let index = queued.firstIndex(where: { $0.id == id }) else { return false }
    queued.remove(at: index)
    return true
  }

  // MARK: A terminal's

  func sizeEvent(client: Int?) -> String {
    Self.json(["type": "size", "rows": rows, "cols": cols, "control": controller == client])
  }

  /// Keystrokes: echoed as a shell would, a line run on Return, ⌃C a fresh prompt.
  func typed(_ text: String) -> [String] {
    var out = ""
    for character in text {
      switch character {
      case "\r", "\n":
        let command = typing.trimmingCharacters(in: .whitespaces)
        typing = ""
        out += "\r\n" + Self.run(command) + promptText
      case "\u{3}":
        typing = ""
        out += "^C\r\n" + promptText
      case "\u{7F}":
        if !typing.isEmpty {
          typing.removeLast()
          out += "\u{8} \u{8}"
        }
      default:
        typing.append(character)
        out.append(character)
      }
    }
    screen += out
    return [output(out)]
  }

  private var promptText: String {
    "me@home-mac \(((cwd ?? "~") as NSString).lastPathComponent) % "
  }

  private static func run(_ command: String) -> String {
    if command.isEmpty { return "" }
    if command == "ls" { return "README.md  docs  project.yml\r\n" }
    if command.hasPrefix("echo ") { return String(command.dropFirst(5)) + "\r\n" }
    return "zsh: command not found: \(command)\r\n"
  }

  /// A folder session's shell `1`, as a watcher attaching is sent it: its size and screen.
  func shellLines(client: Int?) -> [String] {
    guard hasShell else { return [] }
    return [shellSize(client: client), shellOutput("\u{1B}c" + promptText + shellPrinted)]
  }

  /// A command run in shell `1` for the transcript's `call`: its `shell-command` (its id
  /// is returned, for `shellDone`), then the command after the prompt, its output (lines
  /// end CR LF, as a terminal sends them), and the next prompt.
  func shellRun(command: String, call: String, output: String) -> (id: String, lines: [String]) {
    shellCommands += 1
    let id = "r\(shellCommands)"
    let text = command + "\r\n" + output.replacingOccurrences(of: "\n", with: "\r\n") + promptText
    shellPrinted += text
    let begun = Self.json([
      "type": "shell-command", "shell": "1", "id": id, "command": command, "origin": "agent",
      "call": call,
    ])
    return (id, [begun, shellOutput(text)])
  }

  /// The shell's command `id` has finished, with status 0.
  func shellDone(id: String) -> String {
    Self.json(["type": "shell-done", "shell": "1", "id": id, "status": 0, "duration_ms": 4200])
  }

  func shellSize(client: Int?) -> String {
    Self.json([
      "type": "shell-size", "shell": "1", "rows": shellRows, "cols": shellCols,
      "control": shellController == client,
    ])
  }

  private func shellOutput(_ text: String) -> String {
    Self.json(["type": "shell-output", "shell": "1", "data": Data(text.utf8).base64EncodedString()])
  }

  private func output(_ text: String) -> String {
    Self.json(["type": "output", "data": Data(text.utf8).base64EncodedString()])
  }

  // MARK: A viewer's

  /// The file, as a viewer sends it on `viewer-refresh`: its state, then its content; a
  /// Markdown file as Markdown, anything else as plain text (`Sources/main.swift`).
  func viewerContent(tag: String?) -> [String] {
    guard let viewer else { return [] }
    let data = Data(viewer.text.utf8)
    let markdown = (viewer.path as NSString).pathExtension.lowercased() == "md"
    var state: [String: Any] = ["type": "viewer-state", "state": "ok"]
    var content: [String: Any] = [
      "type": "viewer-content", "seq": 1, "path": viewer.path,
      "media_type": markdown ? "text/markdown" : "text/plain",
      "size": data.count, "sha256": "demo", "modified": "2026-11-11T09:41:00+11:00", "chunk": 0,
      "chunks": 1, "data": data.base64EncodedString(),
    ]
    state["tag"] = tag
    content["tag"] = tag
    return [Self.json(state), Self.json(content)]
  }

  // MARK: An editor's

  /// The file, as an editor sends it to a watcher: its role (the writer), its state, then
  /// its text in one chunk.
  func editorContent(tag: String?) -> [String] {
    guard let viewer else { return [] }
    let data = Data(viewer.text.utf8)
    var state: [String: Any] = [
      "type": "editor-state", "state": "ok", "rev": editorRev, "saved_rev": editorSavedRev,
    ]
    var content: [String: Any] = [
      "type": "editor-content", "rev": editorRev, "path": viewer.path, "media_type": "text/markdown",
      "length": (viewer.text as NSString).length, "size": data.count, "sha256": "demo",
      "modified": "2026-11-11T09:41:00+11:00", "chunk": 0, "chunks": 1, "data": viewer.text,
    ]
    var role: [String: Any] = ["type": "editor-role", "role": phoneWrites ? "writer" : "reader"]
    var refreshed: [String: Any] = ["type": "editor-refreshed", "rev": editorRev]
    if let tag {
      state["tag"] = tag
      content["tag"] = tag
      role["tag"] = tag
      refreshed["tag"] = tag
    }
    return [Self.json(role), Self.json(state), Self.json(content), Self.json(refreshed)]
  }

  /// The phone takes the editor over: it is the writer.
  func editorTakenOver() -> String {
    phoneWrites = true
    return Self.json(["type": "editor-role", "role": "writer"])
  }

  /// An `editor-edit` from the writer: applied to the text, answered with the steps
  /// confirmed at the next revision (`origin` writer), then, as the Mac autosaves, with the
  /// revision saved. Nothing when the phone isn't the writer or `base` isn't the revision (the
  /// real editor refuses it; the demo's phone never races). A text with the cue in it hands
  /// the editor back to the Mac, its role going down after the confirmation.
  func editorEdited(base: Int, changes: [[String: Any]]) -> (now: [String], saved: [String])? {
    guard phoneWrites, base == editorRev, let viewer else { return nil }
    let text = NSMutableString(string: viewer.text)
    for change in changes {
      guard let from = change["from"] as? Int, let to = change["to"] as? Int, from <= to,
        to <= text.length
      else { return nil }
      let inserted = change["text"] as? String ?? ""
      text.replaceCharacters(in: NSRange(location: from, length: to - from), with: inserted)
    }
    let whole = text as String
    self.viewer = (viewer.path, viewer.microspace, whole)
    let handBack = whole.contains(Self.macTakesOverCue)
    editorRev += 1
    let rev = editorRev
    var now = [
      Self.json([
        "type": "editor-changes", "rev": rev, "base_rev": base, "changes": changes,
        "origin": "writer",
      ])
    ]
    if whole.contains(Self.diskChangesCue), !viewer.text.contains(Self.diskChangesCue),
      let merge = Self.mergeFrames(yours: whole, rev: rev, savedRev: editorSavedRev)
    {
      // The disk changed first: the editor holds the merge instead of saving.
      mergeDisk = merge.disk
      return (now + merge.frames, [])
    }
    if handBack {
      phoneWrites = false
      now.append(Self.json(["type": "editor-role", "role": "reader"]))
    }
    editorSavedRev = rev
    let saved = Self.json([
      "type": "editor-saved", "rev": rev, "sha256": "demo", "modified": "2026-11-11T09:42:00+11:00",
    ])
    return (now, [saved])
  }

  /// The frames of a merge of `yours` with a disk text that differs in two places: the
  /// first "- second" line is followed by a line of its own, and the answer is 43 not 42.
  /// Nil for a text without those places.
  static func mergeFrames(
    yours: String, rev: Int, savedRev: Int
  ) -> (disk: String, frames: [String])? {
    let text = yours as NSString
    let line = text.range(of: "- second\n")
    let answer = text.range(of: "42")
    guard line.location != NSNotFound, answer.location != NSNotFound,
      NSMaxRange(line) <= answer.location
    else { return nil }
    let added = "- third\n"
    let at = NSMaxRange(line)
    let disk = text.substring(to: at) + added
      + text.substring(with: NSRange(location: at, length: answer.location - at)) + "43"
      + text.substring(from: NSMaxRange(answer))
    let shift = (added as NSString).length
    let differences: [[String: Any]] = [
      [
        "yours": ["from": at, "to": at], "disk": ["from": at, "to": at + shift],
      ],
      [
        "yours": ["from": answer.location, "to": NSMaxRange(answer)],
        "disk": ["from": answer.location + shift, "to": NSMaxRange(answer) + shift],
      ],
    ]
    let frames = [
      json(["type": "editor-state", "state": "merging", "rev": rev, "saved_rev": savedRev]),
      json([
        "type": "editor-merge", "yours_rev": rev, "sha256": "demo-disk",
        "modified": "2026-11-11T14:03:00+11:00", "length": (disk as NSString).length,
        "differences": differences, "chunk": 0, "chunks": 1, "data": disk,
      ]),
    ]
    return (disk, frames)
  }

  /// An `editor-resolve` from the writer: the merged text is the file now, saved, and the
  /// editor is back to `ok` (the answer is the editor's content, as a refresh gives it).
  func editorResolved(text: String, tag: String?) -> [String]? {
    guard phoneWrites, mergeDisk != nil, let viewer else { return nil }
    mergeDisk = nil
    self.viewer = (viewer.path, viewer.microspace, text)
    editorRev += 1
    editorSavedRev = editorRev
    return editorContent(tag: tag)
  }

  // MARK: Helpers

  private static func entry(_ seq: Int, _ entry: Entry) -> [String: Any] {
    switch entry {
    case .user(let text): ["kind": "user", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "text": text]
    case .assistant(let text):
      ["kind": "assistant", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "text": text, "calls": 0]
    case .tool(let tool, let arguments, let callID):
      [
        "kind": "tool_call", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "call_id": callID ?? "call-\(seq)",
        "tool": tool, "arguments": arguments,
      ]
    case .toolResult(let tool, let callID, let ok, let content, let show):
      ([
        "kind": "tool_result", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "call_id": callID,
        "tool": tool, "ok": ok, "content": content,
      ] as [String: Any]).merging(show.map { ["show": $0] as [String: Any] } ?? [:]) { kept, _ in kept }
    case .compaction(let summary, let pre, let post):
      [
        "kind": "compaction", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "summary": summary,
        "core": "claude", "kept": 4, "pre_tokens": pre, "post_tokens": post,
      ]
    case .note(let context):
      [
        "kind": "user", "seq": seq, "at": "2026-11-11T09:41:00+11:00", "text": "", "origin": "harness",
        "context": context,
      ]
    }
  }

  /// MICA's prompt, with the claude core's hour of cache from now, so the status line
  /// shows its countdown (1.94.0).
  static func promptLines(title: String) -> [String] {
    [
      json([
        "type": "prompt", "percent": 12, "marker": "", "time": "09:41", "provider": "claude",
        "conversation": title,
        "cache_expires_at": ISO8601DateFormatter().string(from: .now.addingTimeInterval(3600)),
      ])
    ]
  }

  private static func json(_ object: [String: Any]) -> String { DemoHarness.line(object) }
}
