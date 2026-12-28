import Foundation
import MacroHarness
import Observation

/// Pretend fx-macroharness listeners for demo mode (`FX_DEMO`): each shared window's
/// harness, answering the real client over `URLProtocol`, so the demo drives the same
/// stream, requests, watches and screens as a real window. Nothing leaves the process.
///
/// Each harness keeps its sessions as a running harness would: agents with a transcript
/// and a gate (MicroProtocol lines, sent as each session's `event`s), a terminal that
/// echoes what's typed, a viewer with a file, the mover, mail it can't post, and
/// inactive conversations. What the phone sends changes them, and the change comes back
/// on the stream: a message gets MICA's answer, an approval its result, a stop ends the
/// session for everyone.
final class DemoHarness: @unchecked Sendable {
  /// A window to pair: what `AppState` pairs in demo mode.
  struct Window {
    let pairing: Pairing
    let token: String
  }

  /// Sets up `scenario`'s harnesses (the last scenario's go) and returns the session that
  /// reaches them, with the windows to pair, in order.
  static func install(_ scenario: DemoScenario) -> (session: URLSession, windows: [Window]) {
    let harnesses = DemoWindows.make(scenario)
    registry.withLock { $0 = Dictionary(uniqueKeysWithValues: harnesses.map { ($0.address, $0) }) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DemoHarnessProtocol.self]
    let windows = harnesses.map { harness in
      Window(
        pairing: Pairing(
          id: UUID(), baseURL: harness.baseURL, addedAt: .now,
          host: HarnessHost(id: harness.mac.id, name: harness.mac.name), root: harness.root,
          anonymous: false),
        token: harness.token)
    }
    return (URLSession(configuration: configuration), windows)
  }

  /// The harnesses of the scenario installed last, by `host:port`.
  fileprivate static let registry = DemoLocked<[String: DemoHarness]>([:])

  /// The harness at the request's host and port. A stream opened at an address no window
  /// has (a pairing link's probe) gets a new, empty window there, as if the Mac had just
  /// shared it, with the link's token.
  fileprivate static func find(_ request: URLRequest) -> DemoHarness? {
    guard let url = request.url, let host = url.host() else { return nil }
    let address = "\(host):\(url.port ?? 80)"
    let isStream = request.httpMethod ?? "GET" == "GET" && url.path == "/v1/stream"
    let token = request.value(forHTTPHeaderField: "Authorization")?
      .replacingOccurrences(of: "Bearer ", with: "") ?? ""
    return registry.withLock { harnesses in
      if let found = harnesses[address] { return found }
      guard isStream else { return nil }
      let made = DemoWindows.fresh(host: host, port: url.port ?? 80, token: token)
      harnesses[address] = made
      return made
    }
  }

  // MARK: The harness

  struct Mac {
    let id: String
    let name: String
  }

  let mac: Mac
  let host: String
  let port: Int
  let root: String
  /// Any token but this one is refused.
  let token: String
  /// It doesn't answer at all (the `offline` scenario).
  var offline = false
  /// The macrospace's window colour its `hello` gives (`color`); none when nil.
  var color: String?

  var baseURL: URL { URL(string: "http://\(host):\(port)/")! }
  var address: String { "\(host):\(port)" }

  /// Everything below is the harness's state, touched only on `queue`.
  private let queue = DispatchQueue(label: "demo-harness")
  /// How `later` runs its work: nil, on `queue` after the delay; a test passes its own, to
  /// run the timers by hand (arch backlog 20261201104325, test D).
  private let schedule: Schedule?
  typealias Schedule = @Sendable (Double, @escaping @Sendable () -> Void) -> Void
  /// Seconds the demo takes to answer a `queue`: the UI tests' sending chip shows meanwhile.
  var queueReplyDelay: Double = DemoScenario.uiTesting ? 1.5 : 0
  var microspaces: [String] = ["."]
  /// The microspace whose file tree lists the demo's link, `Latest` (`DemoNavTree.linkIn`).
  var linkMicrospace: String?
  /// Each microspace's mail recipient, by location, as fx-macroharness 1.4.0 reports it on
  /// the `microspaces` items: the conversation's stamp, and whether it was nominated.
  var recipients: [String: (stamp: String, nominated: Bool)] = [:]
  /// The macrospace's folders, for `list-folders` (fx-macroharness 1.7.0): each folder's
  /// subfolders by its location (`.` the root), in name order; a folder not here has none.
  var folderTree: [String: [String]] = [:]
  /// The scratch microspaces (fx-macroharness 1.92.0), by absolute location, each with
  /// its title; `scratch-new` adds to them. Listed on the `microspaces` items after the
  /// macrospace's own.
  var scratchSpaces: [(location: String, title: String?)] = []
  /// Where `scratch-new` makes them.
  static let scratchRoot = "/Users/me/Scratch"
  var sessions: [DemoSession] = []
  var inactive: [DemoConversation] = []
  var mail: [(microspace: String, conversation: String?, count: Int)] = []
  /// Each microspace's scheduled prompts (the agents' reminders), as the `scheduled-prompts`
  /// line's `prompts` objects: sent on each stream's open, as the harness does after `hello`,
  /// and to every stream again when a `reminder-cancel` drops one.
  var scheduled: [(microspace: String, prompts: [[String: Any]])] = []
  private var nextSession = 1
  /// The rows the phone has open (`nav-open`), and whether it shows hidden files
  /// (`nav-hidden`): one set for every client, as the demo has one phone.
  private var navOpen: Set<String> = []
  private var navShowsHidden = false
  private var nextClient = 2  // the Mac's own window is client 1
  private var streams: [DemoHarnessProtocol] = []
  private var streaming: Timer?
  private var streamed = 0

  init(
    mac: Mac, host: String, port: Int, root: String, token: String, schedule: Schedule? = nil
  ) {
    self.mac = mac
    self.host = host
    self.port = port
    self.root = root
    self.token = token
    self.schedule = schedule
  }

  /// Adds a session, giving it the next id.
  @discardableResult
  func add(_ session: DemoSession) -> DemoSession {
    session.id = "s\(nextSession)"
    if session.kind == "mover" { session.root = root }
    nextSession += 1
    sessions.append(session)
    return session
  }

  // MARK: Requests

  /// One HTTP request, answered as the harness answers it.
  fileprivate func handle(_ request: URLRequest, body: String, on stream: DemoHarnessProtocol) {
    queue.async { [self] in
      guard !offline else { return stream.fail(URLError(.cannotConnectToHost)) }
      guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else {
        return stream.reply(status: 401, lines: [Self.line(["type": "error", "message": "unauthorized"])])
      }
      let url = request.url!
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let client = query.first { $0.name == "client" }?.value.flatMap(Int.init)
      switch (request.httpMethod ?? "GET", url.path) {
      case ("GET", "/v1/stream"): open(stream)
      case ("DELETE", "/v1/stream"): stream.reply(status: 204, lines: [])
      case ("POST", "/v1/request"):
        // A `queue` answered late, as a busy hub does (175627): the phone's sending chip
        // shows meanwhile.
        let late = queueReplyDelay > 0 && body.contains(#""type":"queue""#)
        if late {
          later(queueReplyDelay) { [self] in
            let (status, lines) = answer(body, client: client)
            stream.reply(status: status, lines: lines)
          }
        } else {
          let (status, lines) = answer(body, client: client)
          stream.reply(status: status, lines: lines)
        }
      default:
        stream.reply(status: 404, lines: [Self.line(["type": "error", "message": "no such path"])])
      }
    }
  }

  /// A stream opened: its `client` line, the `hello`, and the mail standing; then it
  /// stays open for everything the harness sends.
  private func open(_ stream: DemoHarnessProtocol) {
    let client = nextClient
    nextClient += 1
    streams.append(stream)
    var hello: [String: Any] = [
      "type": "hello", "protocol": 1, "version": "1.2.0",
      "kinds": ["agent", "mover", "terminal", "viewer", "editor", "audit"], "root": root, "client": client,
      "host": ["id": mac.id, "name": mac.name],
      "features": [
        HarnessFeature.renameConversation, HarnessFeature.unpause, HarnessFeature.dismiss,
        HarnessFeature.place, HarnessFeature.archiveConversation, HarnessFeature.reminders,
        HarnessFeature.reminderSwitch, HarnessFeature.navTree, HarnessFeature.navLevels,
      ],
    ]
    hello["color"] = color
    var lines = [
      Self.line(["type": "client", "client": client, "resumed": false]),
      Self.line(hello),
      // The demo's agents are given a fixed place, in Sydney (081549).
      Self.line(["type": "place-changed", "place": DemoPlace.place.object]),
      // The pacer's figures, so its screen shows its headings (Policy, Slots, Windows: 231939).
      Self.line(Self.pacingObject),
    ]
    for item in mail {
      var object: [String: Any] = [
        "type": "mail-waiting", "microspace": item.microspace, "count": item.count,
        "reason": "held-elsewhere",
      ]
      object["conversation"] = item.conversation
      lines.append(Self.line(object))
    }
    for item in scheduled {
      lines.append(
        Self.line(["type": "scheduled-prompts", "microspace": item.microspace, "prompts": item.prompts]))
    }
    lines += navOutlineLines()
    stream.open(lines: lines)
    startStreamingIfAsked()
  }

  /// The demo pacer's state: finish policy, on course, four of six slots in use, and the
  /// two Claude windows with their targets, an hour and two days from now.
  private static var pacingObject: [String: Any] {
    let now = Int(Date().timeIntervalSince1970)
    return [
      "type": "pacing", "policy": "finish", "speed": "on-course", "slots": 6, "in_use": 4,
      "reason": "window", "limiting_window": "five_hour", "observed_at": now,
      "windows": [
        ["name": "five_hour", "target": 0.9, "projected": 0.88, "resets_at": now + 3600, "slots": 6],
        ["name": "seven_day", "target": 0.9, "resets_at": now + 2 * 86400],
      ],
    ]
  }

  /// A stream closed (the app went to the background, or left).
  fileprivate func closed(_ stream: DemoHarnessProtocol) {
    queue.async { [self] in streams.removeAll { $0 === stream } }
  }

  /// A `POST /v1/request`: its status and reply lines. Not private: a test with its own
  /// `schedule` calls it directly, off `queue`.
  func answer(_ body: String, client: Int?) -> (Int, [String]) {
    let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
    let type = object["type"] as? String ?? ""
    let req = object["req"] as? String
    func reply(_ fields: [String: Any]) -> (Int, [String]) {
      var fields = fields
      fields["req"] = req
      return (200, [Self.line(fields)])
    }
    func refuse(_ message: String, session: String? = nil) -> (Int, [String]) {
      var fields: [String: Any] = ["type": "error", "message": message]
      fields["session"] = session
      return reply(fields)
    }
    let id = object["session"] as? String
    let session = sessions.first { $0.id == id }
    switch type {
    case "list":
      return reply(["type": "sessions", "sessions": sessions.map(\.listed)])
    case "microspaces":
      return reply(["type": "microspaces", "items": microspaceItems()])
    case "list-folders":
      let location = Self.normalised(object["location"] as? String)
      guard location == "." || folderTree.values.contains(where: { $0.contains(location) }) else {
        return refuse("no folder \(location) in the macrospace")
      }
      return reply([
        "type": "folders", "location": location,
        "folders": (folderTree[location] ?? []).map { child -> [String: Any] in
          var item: [String: Any] = [
            "name": Self.lastPart(child), "location": child, "eligible": ineligibility(child) == nil,
          ]
          item["reason"] = ineligibility(child)
          return item
        },
      ])
    case "make-microspace":
      return makeMicrospace(object, reply: reply, refuse: { refuse($0) })
    case "scratch-new":
      return scratchNew(reply: reply)
    case "list-dir":
      return listDir(object, reply: reply)
    case "nav-open":
      let keys = object["keys"] as? [String] ?? []
      navOpen.formUnion(keys)
      publishOpenLevels()
      later(0.02) { [self] in broadcast(keys.map { Self.line(navTree.level($0, showsHidden: navShowsHidden)) }) }
      return (204, [])
    case "nav-close":
      navOpen.subtract(object["keys"] as? [String] ?? [])
      publishOpenLevels()
      return (204, [])
    case "nav-hidden":
      navShowsHidden = object["show"] as? Bool ?? false
      let keys = navOpen.sorted()
      later(0.02) { [self] in broadcast(keys.map { Self.line(navTree.level($0, showsHidden: navShowsHidden)) }) }
      return (204, [])
    case "conversation-history":
      return conversationHistory(object, reply: reply)
    case "conversations":
      return reply(["type": "conversations", "items": conversationItems()])
    case "attach":
      guard let session else { return refuse("no session \(id ?? "")", session: id) }
      later(0.05) { [self] in send(session.catchUp(client: client), for: session) }
      startChunksIfAsked(session)
      return reply([
        "type": "attached", "session": session.id, "kind": session.kind, "location": session.location,
      ])
    case "detach":
      return reply(["type": "detached", "session": id ?? ""])
    case "stop":
      guard let session else { return refuse("no session \(id ?? "")", session: id) }
      end(session, reason: "stopped")
      return reply(["type": "stopped", "session": session.id])
    case "start":
      return start(object, client: client, reply: reply, refuse: refuse)
    case "input":
      guard let session else { return refuse("no session \(id ?? "")", session: id) }
      let payload = object["payload"] as? [String: Any] ?? [:]
      if let refusal = input(payload, to: session, client: client) {
        return refuse(refusal, session: session.id)
      }
      return (204, [])
    case "queue":
      guard let session, let text = object["text"] as? String else { return refuse("no session") }
      if stayAwake(text, session) {  // MICA runs it at its next prompt; the demo at once
        return reply(["type": "queued", "session": session.id, "id": "q-stay-awake"])
      }
      let entry = session.enqueue(text, client: client)
      broadcastSummary(session)
      return reply(["type": "queued", "session": session.id, "id": entry])
    case "unqueue":
      guard let session, let entry = object["id"] as? String, session.unqueue(entry) else {
        return refuse("no such entry")
      }
      broadcastSummary(session)
      return reply(["type": "unqueued", "session": session.id, "id": entry])
    case "pause":
      guard let session, session.kind == "agent" else {
        return refuse(
          "only an agent session goes to sleep: a terminal's sleep is its label", session: id)
      }
      guard !session.staysAwake else { return refuse("it stays awake", session: session.id) }
      guard session.gate == .prompt, session.state == "idle", session.queued.isEmpty,
        !session.pausing
      else { return refuse("MICA isn't idle at its prompt", session: session.id) }
      session.pausing = true
      broadcastSummary(session)
      pauseBlank(session, left: 3)
      return reply(["type": "pausing", "session": session.id])
    case "unpause":
      guard let session, session.kind == "agent" else {
        return refuse("only an agent session wakes", session: id)
      }
      guard session.state == "paused", session.gate == .prompt else {
        return refuse("the agent isn't asleep at its prompt", session: session.id)
      }
      guard session.takesUnpause else {
        return refuse(
          "its MICA is too old to wake; send it a message or restart it", session: session.id)
      }
      send(session.unpause(), for: session)
      broadcastSummary(session)
      return reply(["type": "unpaused", "session": session.id])
    case "dismiss":
      // Nothing to withdraw in the demo: no notification was pushed.
      guard let session, let ask = object["ask"] as? String else { return refuse("no session") }
      return reply(["type": "dismissed", "session": session.id, "ask": ask])
    case "label":
      guard let session, session.kind == "terminal", let paused = object["paused"] as? Bool else {
        return refuse("only a terminal has an asleep label", session: id)
      }
      session.paused = paused
      broadcastSummary(session)
      return reply(["type": "labelled", "session": session.id, "paused": paused])
    case "focus":
      var focused: [String: Any] = ["type": "focused"]
      focused["session"] = id
      return reply(focused)
    case "push-register":
      return reply(["type": "push-registered"])
    case "push-unregister":
      return reply(["type": "push-unregistered"])
    case "rename-conversation":
      return renameConversation(object, reply: reply, refuse: { refuse($0) })
    case "archive-conversation":
      return archiveConversation(object, reply: reply, refuse: { refuse($0) })
    case "ping":
      return reply(["type": "pong"])
    case "reminder-cancel":
      cancelReminder(object)
      return (204, [])  // not answered: the microspace's new listing follows
    case "reminder-enable":
      enableReminder(object)
      return (204, [])  // not answered: the microspace's new listing follows
    case "place":
      // The demo's phone is always the source.
      return reply(["type": "place-set"])
    default:
      return refuse("unknown request \(type)")
    }
  }

  /// `reminder-enable` (140744): sets the reminder's `enabled` (written only when false, as the
  /// harness does) and sends that microspace's new `scheduled-prompts` to everyone.
  private func enableReminder(_ object: [String: Any]) {
    let stamp = object["stamp"] as? String
    let id = object["id"] as? String
    let enabled = object["enabled"] as? Bool ?? true
    for index in scheduled.indices {
      guard
        let at = scheduled[index].prompts.firstIndex(where: {
          $0["stamp"] as? String == stamp && $0["id"] as? String == id
        })
      else { continue }
      if enabled {
        scheduled[index].prompts[at].removeValue(forKey: "enabled")
      } else {
        scheduled[index].prompts[at]["enabled"] = false
      }
      let item = scheduled[index]
      let line = Self.line(
        ["type": "scheduled-prompts", "microspace": item.microspace, "prompts": item.prompts])
      later(0.05) { [self] in broadcast([line]) }
    }
  }

  /// `reminder-cancel`: drops the agent's reminder (by stamp and id, in whichever
  /// microspace lists it) and sends that microspace's new `scheduled-prompts` to everyone;
  /// an unknown one changes nothing, as the harness ignores it.
  private func cancelReminder(_ object: [String: Any]) {
    let stamp = object["stamp"] as? String
    let id = object["id"] as? String
    for index in scheduled.indices {
      let before = scheduled[index].prompts.count
      scheduled[index].prompts.removeAll {
        $0["stamp"] as? String == stamp && $0["id"] as? String == id
      }
      guard scheduled[index].prompts.count != before else { continue }
      let item = scheduled[index]
      let line = Self.line(
        ["type": "scheduled-prompts", "microspace": item.microspace, "prompts": item.prompts])
      later(0.05) { [self] in broadcast([line]) }
    }
  }

  /// `scratch-new`: a scratch microspace and its agent, the requester its first watcher:
  /// `scratch-made`, then `microspaces-changed` to everyone.
  /// `list-dir`: the same small project in every microspace: `Sources/` (with a file), a
  /// README, and a dot file when asked. Anything else is `not-found`, as the Mac says it.
  private func listDir(
    _ object: [String: Any], reply: ([String: Any]) -> (Int, [String])
  ) -> (Int, [String]) {
    let microspace = object["microspace"] as? String ?? "."
    let path = object["path"] as? String ?? "."
    func entry(_ name: String, _ kind: String, _ size: Int = 0) -> [String: Any] {
      ["name": name, "kind": kind, "size": size, "modified": "2026-11-14T06:05:09+11:00"]
    }
    var entries: [[String: Any]]
    switch path {
    case ".":
      entries = [entry("README.md", "file", 120), entry("Sources", "folder")]
      if object["dot_files"] as? Bool == true { entries.append(entry(".gitignore", "file", 9)) }
    case "Sources":
      entries = [entry("main.swift", "file", 300)]
    default:
      return reply([
        "type": "browse-refused", "reason": "not-found", "message": "No such folder: \(path)",
      ])
    }
    return reply(["type": "dir-listing", "microspace": microspace, "path": path, "entries": entries])
  }

  /// `conversation-history`: one short page, whichever conversation is asked for.
  private func conversationHistory(
    _ object: [String: Any], reply: ([String: Any]) -> (Int, [String])
  ) -> (Int, [String]) {
    let at = "2026-11-14T06:05:09+11:00"
    return reply([
      "type": "history-page", "conversation": object["conversation"] as? String ?? "",
      "entries": [
        ["kind": "user", "seq": 1, "at": at, "text": "What does this file do?"],
        ["kind": "assistant", "seq": 2, "at": at, "text": "It is the demo's README.", "calls": 0],
      ],
      "more": false,
    ])
  }

  private func scratchNew(reply: ([String: Any]) -> (Int, [String])) -> (Int, [String]) {
    let name = "scratch-2026111\(scratchSpaces.count + 1)-1200"
    let location = "\(Self.scratchRoot)/\(name)"
    scratchSpaces.append((location, nil))
    let session = add(.agent(at: location, title: name, stamp: "20261111-1300\(String(format: "%02d", nextSession))", history: []))
    let started = Self.line([
      "type": "session-started", "session": session.id, "kind": session.kind,
      "location": session.location, "summary": session.summary,
    ])
    later(0.05) { [self] in
      broadcast([started, Self.line(["type": "microspaces-changed", "items": microspaceItems()])])
      send(session.startup(client: nil), for: session)
    }
    return reply(["type": "scratch-made", "location": location, "name": name, "session": session.id])
  }

  /// The `microspaces` items: each microspace's location, name and mail recipient.
  private func microspaceItems() -> [[String: Any]] {
    let scratch = scratchSpaces.map { space -> [String: Any] in
      var item: [String: Any] = [
        "location": space.location, "name": Self.lastPart(space.location), "scratch": true,
      ]
      item["title"] = space.title
      return item
    }
    return scratch + microspaces.map { location -> [String: Any] in
      var item: [String: Any] = [
        "location": location, "name": location == "." ? Self.lastPart(root) : Self.lastPart(location),
      ]
      if let recipient = recipients[location] {
        item["recipient"] = recipient.stamp
        item["nominated"] = recipient.nominated
      }
      return item
    }
  }

  /// A `location` as the harness gives it back: absent, empty or `.` is the root.
  static func normalised(_ location: String?) -> String {
    guard let location, !location.isEmpty else { return "." }
    return location
  }

  /// Why `make-microspace` would refuse the folder, as the harness words it; nil when it
  /// would take it (but for the address).
  private func ineligibility(_ location: String) -> String? {
    if microspaces.contains(location) { return "\(location) is a microspace already" }
    if let holder = microspaces.first(where: { $0 != "." && location.hasPrefix($0 + "/") }) {
      return "\(location) is inside the microspace \(holder)"
    }
    if microspaces.contains(where: { $0.hasPrefix(location + "/") }) {
      return "\(location) holds a microspace"
    }
    return nil
  }

  /// `make-microspace`: checked as the harness checks it (the folder, then the address,
  /// letters and digits, and free), then made: `microspace-made` to the requester, and
  /// `microspaces-changed` to everyone.
  private func makeMicrospace(
    _ object: [String: Any], reply: ([String: Any]) -> (Int, [String]),
    refuse: (String) -> (Int, [String])
  ) -> (Int, [String]) {
    let location = Self.normalised(object["location"] as? String)
    guard location != ".", folderTree.values.contains(where: { $0.contains(location) }) else {
      return refuse("\(location) isn't a folder of the macrospace")
    }
    if let reason = ineligibility(location) { return refuse(reason) }
    let address = (object["address"] as? String)?.lowercased()
      ?? HarnessMicrospace.defaultAddress(forFolderNamed: Self.lastPart(location))
    guard HarnessMicrospace.isAddress(address) else {
      return refuse("the address \"\(address)\" isn't letters and digits only")
    }
    let taken = Set(
      ["arch"] + microspaces.filter { $0 != "." }.map {
        HarnessMicrospace.defaultAddress(forFolderNamed: Self.lastPart($0))
      })
    guard !taken.contains(address) else {
      return refuse("the address \(address) is taken: choose another")
    }
    microspaces = (microspaces + [location]).sorted()
    later(0.05) { [self] in
      broadcast([Self.line(["type": "microspaces-changed", "items": microspaceItems()])])
    }
    return reply(["type": "microspace-made", "location": location, "address": address])
  }

  /// `start`: a new agent (or one resuming an inactive conversation), a terminal, or a
  /// viewer (joined, when its file's viewer is open already).
  private func start(
    _ object: [String: Any], client: Int?, reply: ([String: Any]) -> (Int, [String]),
    refuse: (String, String?) -> (Int, [String])
  ) -> (Int, [String]) {
    let kind = object["kind"] as? String ?? ""
    let location = object["location"] as? String ?? "."
    let payload = object["payload"] as? [String: Any] ?? [:]
    let session: DemoSession
    switch kind {
    case "agent":
      if let id = payload["conversation"] as? String {
        guard let index = inactive.firstIndex(where: { $0.id == id || $0.stamp == id }) else {
          return refuse("no conversation \(id)", nil)
        }
        let conversation = inactive.remove(at: index)
        // A history longer than the screen, as a real resumed conversation's is: it must
        // open at its end (arch backlog 20261127122340).
        let earlier: [DemoSession.Entry] = (1...12).flatMap { turn -> [DemoSession.Entry] in
          [
            .user("Earlier question \(turn) about \(conversation.short)."),
            .assistant("Earlier answer \(turn): the details of that step, at some length."),
          ]
        }
        session = add(.agent(
          at: conversation.location, title: conversation.short, stamp: conversation.stamp,
          history: earlier + [
            .user("Pick up \(conversation.short) where we left it."),
            .assistant("Here's where \(conversation.short) stood."),
          ]))
      } else {
        let stamp = "20261111-1200\(String(format: "%02d", nextSession))"
        session = add(.agent(at: location, title: "new-agent", stamp: stamp, history: []))
      }
    case "terminal":
      session = add(.terminal(at: location, cwd: Self.absolute(root, location)))
      session.controller = client
    case "viewer":
      let path = payload["path"] as? String ?? ""
      if let open = sessions.first(where: { $0.kind == "viewer" && $0.viewer?.path == path }) {
        return reply(["type": "attached", "session": open.id, "kind": "viewer", "location": open.location])
      }
      let suffix = (path as NSString).pathExtension.lowercased()
      // A source file runs to thousands of lines, as real ones do, so a UI test can scroll
      // the plain-text viewer's lazy lines.
      let text =
        suffix == "md" ? "# \(Self.lastPart(path))\n"
        : suffix == "swift" ? Self.longSource(Self.lastPart(path))
        : "let answer = 42  // \(Self.lastPart(path))\n"
      session = add(.viewer(path: path, microspace: location, text: text))
    case "editor":
      let path = payload["path"] as? String ?? ""
      if let open = sessions.first(where: { $0.kind == "editor" && $0.viewer?.path == path }) {
        return reply(["type": "attached", "session": open.id, "kind": "editor", "location": open.location])
      }
      session = add(.editor(path: path, microspace: location, writer: true))
    case HarnessKinds.audit:
      // One per harness, served by the harness itself: a second start joins it, and is sent the snapshot.
      if let open = sessions.first(where: { $0.kind == HarnessKinds.audit }) {
        later(0.05) { [self] in send(open.catchUp(client: client), for: open) }
        return reply(["type": "attached", "session": open.id, "kind": open.kind, "location": open.location])
      }
      session = add(.audit(root: root))
    default:
      return refuse("can't start a \(kind) session", nil)
    }
    let started = Self.line([
      "type": "session-started", "session": session.id, "kind": session.kind,
      "location": session.location, "summary": session.summary,
    ])
    later(0.05) { [self] in
      broadcast([started])
      send(session.startup(client: client), for: session)
    }
    return reply([
      "type": "started", "session": session.id, "kind": session.kind, "location": session.location,
      "pid": 4000 + (Int(session.id.dropFirst()) ?? 0),
    ])
  }

  /// A session's `input`: what it does, said back on the stream; or why it's refused.
  private func input(_ payload: [String: Any], to session: DemoSession, client: Int?) -> String? {
    switch session.kind {
    case "agent":
      return agentInput(payload, to: session, client: client)
    case "terminal":
      switch payload["type"] as? String {
      case "input":
        let data = (payload["data"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
        send(session.typed(String(decoding: data, as: UTF8.self)), for: session)
        if session.paused {  // typing is the shell working again: the label goes
          session.paused = false
          broadcastSummary(session)
        }
      case "resize", "take-control":
        if let rows = payload["rows"] as? Int, let cols = payload["cols"] as? Int {
          session.rows = rows
          session.cols = cols
        }
        session.controller = client
        send([session.sizeEvent(client: client)], for: session)
        broadcastSummary(session)
      default:
        break
      }
      return nil
    case "viewer":
      if payload["type"] as? String == "viewer-refresh" {
        send(session.viewerContent(tag: payload["tag"] as? String), for: session)
      }
      return nil
    case "editor":
      switch payload["type"] as? String {
      case "editor-refresh":
        send(session.editorContent(tag: payload["tag"] as? String), for: session)
      case "editor-take-over":
        send([session.editorTakenOver()], for: session)
      case "editor-edit":
        // The writer's steps: confirmed at once, the Mac's autosave following.
        guard let base = payload["base_rev"] as? Int, let changes = payload["changes"] as? [[String: Any]],
          let answer = session.editorEdited(base: base, changes: changes)
        else { break }
        send(answer.now, for: session)
        later(0.4) { [self] in send(answer.saved, for: session) }
      case "editor-resolve":
        // The merged text (one chunk: the demo's files are short) becomes the file, saved.
        guard payload["sha256"] as? String != nil, let data = payload["data"] as? String,
          (payload["chunks"] as? Int ?? 1) == 1,
          let answer = session.editorResolved(text: data, tag: payload["tag"] as? String)
        else { break }
        send(answer, for: session)
      default:
        break
      }
      return nil
    case HarnessKinds.audit:
      guard let answer = session.auditAnswer(payload) else { return "not a request" }
      if !answer.isEmpty { send([answer], for: session) }
      return nil
    case "mover":
      // Macromail's two requests: deliver now says what it moved; restart reports the
      // microboxes again.
      switch payload["type"] as? String {
      case "collect-deliver": send([session.moverDelivered()], for: session)
      case "restart": send([session.moverMicroboxes], for: session)
      default: return "not a request"
      }
      return nil
    default:
      return "not on the phone"
    }
  }

  /// An agent's input: a message at the prompt, an approval's answer, a question's
  /// answer, or ⌃C. MICA answers a moment later, as it would.
  /// MICA's `/stay-awake-on` and `/stay-awake-off`: the flag set, no turn; false for any other
  /// line, or where its MICA doesn't name the feature.
  private func stayAwake(_ text: String, _ agent: DemoSession) -> Bool {
    let on: Bool
    switch text.trimmingCharacters(in: .whitespaces) {
    case HarnessStayAwake.stayAwakeLine: on = true
    case HarnessStayAwake.allowSleepLine: on = false
    default: return false
    }
    guard agent.kind == "agent", agent.takesStayAwake else { return false }
    agent.staysAwake = on
    broadcastSummary(agent)
    return true
  }

  private func agentInput(_ payload: [String: Any], to agent: DemoSession, client: Int? = nil) -> String? {
    switch payload["type"] as? String {
    case "shell-take-control", "shell-resize":
      guard agent.hasShell else { return "no shell" }
      if let rows = payload["rows"] as? Int, let cols = payload["cols"] as? Int {
        agent.shellRows = rows
        agent.shellCols = cols
      }
      agent.shellController = client
      send([agent.shellSize(client: client)], for: agent)
      return nil
    case "shell-input", "shell-open", "shell-close":
      return nil
    case "line":
      let text = payload["text"] as? String ?? ""
      guard agent.gate == .prompt else { return "MICA isn't at its prompt" }
      if stayAwake(text, agent) {
        // MICA takes the command at its prompt and prompts again, as after a blank Enter:
        // without it the watch waits on a prompt that never comes (Sleep greyed).
        later(0.2) { [self] in
          guard sessions.contains(where: { $0 === agent }) else { return }
          send(agent.atPrompt(), for: agent)
          broadcastSummary(agent)
        }
        return nil
      }
      guard !text.isEmpty else {
        // A blank Enter: MICA's prompt again, away after the third (a pause).
        later(0.2) { [self] in
          guard sessions.contains(where: { $0 === agent }) else { return }
          send(agent.blankEnter(), for: agent)
          broadcastSummary(agent)
        }
        return nil
      }
      agent.pausing = false  // a watcher's own line stops a pause
      if text == Self.askLaterLine {
        askLater(agent, text)
        return nil
      }
      send([agent.entry(.user(text))] + agent.working(), for: agent)
      broadcastSummary(agent)
      reply(agent, "Noted: \(text)")
    case "decision":
      guard case .approve(let command, _) = agent.gate else { return "no approval is open" }
      let answer = payload["answer"] as? String ?? ""
      let approved = answer.hasPrefix("y") || answer.hasPrefix("5")
      agent.answered()
      send(agent.working(), for: agent)
      broadcastSummary(agent)
      if approved && !agent.runOutput.isEmpty {
        run(agent, command: command)
      } else {
        reply(agent, approved ? agent.afterApproval : "Understood: not running it.")
      }
    case "answer":
      guard case .reply = agent.gate else { return "no question is open" }
      let text = payload["text"] as? String ?? ""
      send(agent.working(), for: agent)
      broadcastSummary(agent)
      reply(agent, "Thanks: going with \(text).")
    case "interrupt", "interrupted":
      send(agent.atPrompt(), for: agent)
      broadcastSummary(agent)
      atPrompt(agent)
    default:
      break  // replay requests: everything was sent
    }
    return nil
  }

  /// The harness's pause: a blank Enter at each returned prompt, until MICA is away (after
  /// the third), or something stops it. MICA leaving its prompt (an approval, a question)
  /// stops it too, as a typed line does: until 2 Dec that left `pausing` set, and `pause`
  /// refused every later request (arch backlog 20261201104325, test D).
  private func pauseBlank(_ agent: DemoSession, left: Int) {
    later(0.2) { [self] in
      guard sessions.contains(where: { $0 === agent }), agent.pausing else { return }
      guard agent.gate == .prompt else {
        agent.pausing = false
        return broadcastSummary(agent)
      }
      send(agent.blankEnter(), for: agent)
      if agent.state == "paused" || left <= 1 { agent.pausing = false }
      broadcastSummary(agent)
      if agent.pausing { pauseBlank(agent, left: left - 1) }
    }
  }

  /// An approved command running: its banner with a `call`, its output a chunk every
  /// `runChunkInterval` (`tool-output`, fx-microprotocol 1.81.0), its `tool-result`, then
  /// MICA's answer.
  private func run(_ agent: DemoSession, command: String) {
    let shell = command.hasPrefix("run-shell: ") ? String(command.dropFirst(11)) : command
    let (call, banner) = agent.callBanner(command: shell)
    send([banner], for: agent)
    agent.openCall = ("run-shell", call)
    broadcastSummary(agent)
    // Its network, as MICA reports it: a `notice` with the call's `net` (fx-microharness
    // 1.84.0), which goes on the call's row, not a row of its own.
    send(
      agent.runNetwork.map { report in
        var net = report.net
        net["call"] = call
        return Self.line(["type": "notice", "text": report.text, "voice": "harness", "blank_after": false, "net": net])
      }, for: agent)
    // In a shell (the `shellRun` scenario): the command and its whole output in shell `1`
    // at once, long enough that the command scrolls out of the screen, so a tap on its row
    // has to scroll back to it.
    let shellID: String?
    if agent.runsInShell {
      let tests = (1...30).map { "Test Case 'NotificationTests.testCase\($0)' passed (0.010 seconds).\n" }
      let printed = agent.runOutput.map(\.text).joined() + tests.joined()
      let begun = agent.shellRun(command: shell, call: call, output: printed)
      shellID = begun.id
      send(begun.lines, for: agent)
    } else {
      shellID = nil
    }
    for (index, chunk) in agent.runOutput.enumerated() {
      later(Self.runChunkInterval * Double(index + 1)) { [self] in
        guard sessions.contains(where: { $0 === agent }) else { return }
        send(
          [Self.line(["type": "tool-output", "call": call, "stream": chunk.stream, "text": chunk.text])],
          for: agent)
      }
    }
    later(Self.runChunkInterval * Double(agent.runOutput.count + 1)) { [self] in
      guard sessions.contains(where: { $0 === agent }) else { return }
      agent.openCall = nil
      send(
        [
          Self.line([
            "type": "tool-result", "tool": "run-shell", "ok": true, "summary": "exit code 0",
            "call": call,
          ])
        ] + (shellID.map { [agent.shellDone(id: $0)] } ?? []), for: agent)
      reply(agent, agent.afterApproval)
    }
  }

  /// How often a running command's demo output comes: slow enough to watch, and under
  /// the UI tests (`DemoScenario.uiTesting`) still slow enough for a test to open the row
  /// and see it live before the result replaces it.
  static let runChunkInterval = DemoScenario.uiTesting ? 0.5 : 0.8

  /// The line that has MICA work a while, then ask to run `askLaterCommand`
  /// (TranscriptFollowUITests: an approval that opens while the user reads up).
  static let askLaterLine = "Push when ready"
  static let askLaterCommand = "git push origin release-1.15"
  /// Long enough for a UI test to scroll up first: on GitHub's 3-CPU runner the typing, the
  /// send and up to six drags take 20 s (run 52390950804 saw the card open at 8 s).
  static let askLaterDelay = 25.0

  /// MICA works, then sends its call's row and the approval for it, in that order, as MICA
  /// does (fx-agents-arch `2026-12-05-approval-order-design.md`).
  private func askLater(_ agent: DemoSession, _ text: String) {
    send([agent.entry(.user(text))] + agent.working(), for: agent)
    broadcastSummary(agent)
    later(Self.askLaterDelay) { [self] in
      guard sessions.contains(where: { $0 === agent }) else { return }
      let call = agent.entry(.tool("run-shell", arguments: ["command": Self.askLaterCommand]))
      send([call] + agent.asks(command: "run-shell: \(Self.askLaterCommand)"), for: agent)
      broadcastSummary(agent)
    }
  }

  /// MICA's answer after a moment, then its prompt.
  private func reply(_ agent: DemoSession, _ text: String) {
    later(0.6) { [self] in
      guard sessions.contains(where: { $0 === agent }) else { return }
      send([agent.entry(.assistant(text))] + agent.atPrompt(), for: agent)
      broadcastSummary(agent)
      atPrompt(agent)
    }
  }

  /// At its prompt: the first queued line goes, as the harness sends it.
  private func atPrompt(_ agent: DemoSession) {
    guard let next = agent.queued.first else { return }
    _ = agent.unqueue(next.id)
    later(0.3) { [self] in
      _ = agentInput(["type": "line", "text": next.text], to: agent)
    }
  }

  /// A session ends for everyone: an agent's conversation is inactive after.
  private func end(_ session: DemoSession, reason: String) {
    sessions.removeAll { $0 === session }
    if session.kind == "agent", let stamp = session.stamp {
      inactive.insert(
        DemoConversation(location: session.location, stamp: stamp, short: session.title), at: 0)
    }
    later(0.05) { [self] in
      broadcast([
        Self.line(["type": "session-ending", "session": session.id, "reason": reason]),
        Self.line(["type": "session-ended", "session": session.id, "reason": reason, "code": 0]),
      ])
    }
  }

  // MARK: Streaming output

  /// The `streaming` scenario: "Release notes" writes an entry every 1.5 s (0.5 s under
  /// the UI tests, `DemoScenario.streamingInterval`) while a stream is open.
  private func startStreamingIfAsked() {
    guard let agent = sessions.first(where: { $0.writesOutput }), streaming == nil else { return }
    let timer = Timer(timeInterval: DemoScenario.streamingInterval(), repeats: true) { [weak self] _ in
      guard let self else { return }
      self.queue.async {
        guard !self.streams.isEmpty, agent.writesOutput, self.sessions.contains(where: { $0 === agent })
        else { return }
        self.streamed += 1
        // Every kind of content that lands below a held view (TranscriptFollowUITests): a
        // reply replacing the one streaming in, a tool card, and the next reply starting to
        // stream, growing again half an interval later.
        let n = self.streamed
        self.send([agent.entry(.assistant("Output \(n)"))], for: agent)
        self.send(
          [agent.entry(.tool("read-file", arguments: ["path": "docs/notes-\(n).md"]))], for: agent)
        self.send([Self.delta("Drafting \(n + 1): the notes so far")], for: agent)
        self.later(DemoScenario.streamingInterval() / 2) {
          guard !self.streams.isEmpty else { return }
          self.send(
            [Self.delta(" and a second line that makes the streaming text taller than before")],
            for: agent)
        }
      }
    }
    streaming = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  /// The `streamLoad` scenario (item 231937): once the phone attaches, a reply of
  /// `loadChunks` chunks of 40 characters arrives, one every `loadChunkInterval`, then an
  /// entry that names the CPU time the app spent meanwhile (the whole process's, the phone's
  /// layout included), for the UI test to compare across transcript lengths.
  private func startChunksIfAsked(_ agent: DemoSession) {
    queue.async { [self] in
      guard agent.loadChunks > 0 else { return }
      let chunks = agent.loadChunks
      agent.loadChunks = 0
      // Taken at the first chunk, so the catch-up of the seeded rows isn't counted.
      let start = CPUStart()
      let interval = DemoScenario.loadChunkInterval
      for index in 0..<chunks {
        later(1 + Double(index) * interval) { [self] in
          if index == 0 { start.value = Self.processCPUMilliseconds() }
          // A line break every fourth chunk, as a reply has paragraphs.
          let end = index % 4 == 3 ? "\n" : " "
          send(
            [Self.delta(String(format: "%03d: lorem ipsum dolor sit amet, cons", index) + end)],
            for: agent)
        }
      }
      // After the last chunk, a pause for the phone's layout to catch up.
      later(1 + Double(chunks) * interval + 3) { [self] in
        let spent = Self.processCPUMilliseconds() - start.value
        send([agent.entry(.assistant("Stream done: cpu \(spent) ms"))], for: agent)
      }
    }
  }

  /// The CPU time at the first chunk, set on the harness's queue.
  private final class CPUStart: @unchecked Sendable { var value = 0 }

  /// This process's CPU time so far, in milliseconds.
  private static func processCPUMilliseconds() -> Int {
    var time = timespec()
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time)
    return time.tv_sec * 1000 + time.tv_nsec / 1_000_000
  }

  /// An `answer-delta`: more of the reply that is streaming in.
  private static func delta(_ text: String) -> String {
    line(["type": "answer-delta", "text": text])
  }

  // MARK: Sending

  /// A session's MicroProtocol (or terminal, or viewer) lines, each as its `event`.
  private func send(_ payloads: [String], for session: DemoSession) {
    broadcast(payloads.map { #"{"payload":\#($0),"session":"\#(session.id)","type":"event"}"# })
  }

  private func broadcastSummary(_ session: DemoSession) {
    broadcast([Self.line(["type": "session-updated", "session": session.id, "summary": session.summary])])
  }

  /// Sends `lines` to every stream; a change the tree shows (an agent started or ended, the
  /// microspaces listed differently) brings the outline after it, as maha's does (a rename or
  /// an archive sends it itself).
  private func broadcast(_ lines: [String]) {
    var lines = lines
    if lines.contains(where: { line in Self.treeChanges.contains { line.contains("\"type\":\"\($0)\"") } }) {
      lines += navOutlineLines()
    }
    for stream in streams { stream.send(lines) }
    publishState()
  }

  /// UI tests only: this window's agents as the harness holds them, for `DemoStateBoard`.
  private func publishState() {
    guard DemoScenario.uiTesting else { return }
    let lines = sessions.filter { $0.kind == "agent" }.map(\.demoState)
    let address = address
    Task { @MainActor in DemoStateBoard.shared.set(lines, for: address) }
  }

  /// UI tests only: the rows the phone has open (`nav-open` less `nav-close`), for
  /// `DemoStateBoard`: Back closes each level it pops (145158).
  private func publishOpenLevels() {
    guard DemoScenario.uiTesting else { return }
    let keys = navOpen
    let address = address
    Task { @MainActor in DemoStateBoard.shared.set(openRows: keys, for: address) }
  }

  private func later(_ seconds: Double, _ work: @escaping @Sendable () -> Void) {
    if let schedule { return schedule(seconds, work) }
    queue.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  /// `rename-conversation`, as the hub answers it: a running agent's is pending (its row
  /// retitles a moment later, as MICA announces it), a stopped one's at once; a name that
  /// slugs to nothing, or one another conversation of the microspace has, is refused.
  private func renameConversation(
    _ object: [String: Any], reply: ([String: Any]) -> (Int, [String]),
    refuse: (String) -> (Int, [String])
  ) -> (Int, [String]) {
    let target = object["conversation"] as? String ?? ""
    let location = Self.normalised(object["location"] as? String)
    let slug = Self.slug(object["name"] as? String ?? "")
    guard !slug.isEmpty else { return refuse("A name needs a letter or a digit.") }
    let taken = conversationItems().contains {
      $0["location"] as? String == location && $0["stamp"] as? String != target
        && Self.slug($0["slug"] as? String ?? $0["short"] as? String ?? "") == slug
    }
    guard !taken else { return refuse("Another conversation here is called \(slug).") }
    if let live = sessions.first(where: {
      $0.kind == "agent" && $0.stamp == target && $0.location == location
    }) {
      later(0.5) { [self] in
        live.title = slug
        broadcastSummary(live)
        broadcast(navOutlineLines())
      }
      return reply([
        "type": "conversation-renamed", "location": location, "conversation": target,
        "renamed": "", "stamp": target, "pending": true,
      ])
    }
    guard let index = inactive.firstIndex(where: { $0.stamp == target || $0.id == target }) else {
      return refuse("No conversation \(target).")
    }
    let was = inactive[index].id
    inactive[index].short = slug
    later(0.02) { [self] in broadcast(navOutlineLines()) }
    return reply([
      "type": "conversation-renamed", "location": location, "conversation": was,
      "renamed": inactive[index].id, "stamp": inactive[index].stamp,
    ])
  }

  /// `archive-conversation`, as the hub answers it: an inactive agent leaves the list, its
  /// package moved into `z_archive/`; a running one, or one held elsewhere, is refused.
  private func archiveConversation(
    _ object: [String: Any], reply: ([String: Any]) -> (Int, [String]),
    refuse: (String) -> (Int, [String])
  ) -> (Int, [String]) {
    let target = object["conversation"] as? String ?? ""
    let location = Self.normalised(object["location"] as? String)
    // The hub matches the conversation's id at its location: a copy shares its stamp.
    guard let index = inactive.firstIndex(where: {
      $0.id == target && Self.normalised($0.location) == location
    }) else {
      return refuse("No conversation \(target).")
    }
    let stamp = inactive[index].stamp
    if sessions.contains(where: {
      $0.kind == "agent" && $0.stamp == stamp && Self.normalised($0.location) == location
    }) {
      return refuse("It is running here: stop it first.")
    }
    guard !inactive[index].activeElsewhere else {
      return refuse("Another MICA holds it.")
    }
    let archived = inactive.remove(at: index)
    later(0.02) { [self] in broadcast(navOutlineLines()) }
    return reply([
      "type": "conversation-archived", "location": location, "conversation": archived.id,
      "archived": "z_archive/\(archived.short).agent", "mail_recipient_cleared": false,
    ])
  }

  /// MICA's slug of a name: lower case, letters and digits, each other run one `-`.
  static func slug(_ name: String) -> String {
    var out = ""
    for character in name.lowercased() {
      if character.isLetter || character.isNumber {
        out.append(character)
      } else if !out.isEmpty, !out.hasSuffix("-") {
        out.append("-")
      }
    }
    while out.hasSuffix("-") { out.removeLast() }
    return out
  }

  /// The navigation tree (`nav-tree`), from the windows' microspaces and agents: the scratch
  /// microspaces in the scratch window alone, in place of its walked one.
  private var navTree: DemoNavTree {
    let isScratch = root == Self.scratchRoot
    let scratch: [(location: String, label: String)] =
      isScratch
      ? scratchSpaces.map { (location: $0.location, label: $0.title ?? Self.lastPart($0.location)) } : []
    let walked = microspaces.filter { location in
      !scratch.contains { $0.location == Self.absolute(root, location) }
    }
    var agents: [DemoNavTree.Agent] = sessions.compactMap { session in
      guard session.kind == "agent", let stamp = session.stamp else { return nil }
      var folder = ""
      var file: String?
      if let attached = session.attached {
        folder = (attached.package as NSString).deletingLastPathComponent
        file = folder.isEmpty ? attached.about : folder + "/" + attached.about
      } else if let cwd = session.cwd, !cwd.hasPrefix("/"), cwd != "." {
        folder = cwd
      }
      return DemoNavTree.Agent(
        location: session.location, folder: folder, id: stamp, session: session.id, label: session.title,
        file: file)
    }
    agents += inactive.map {
      DemoNavTree.Agent(location: $0.location, folder: "", id: $0.id, session: nil, label: $0.short)
    }
    return DemoNavTree(
      rootName: Self.lastPart(root), microspaces: walked, scratch: scratch, agents: agents, rootPath: root,
      linkIn: linkMicrospace)
  }

  /// The lines after which maha sends the tree again.
  private static let treeChanges = ["session-started", "session-ended", "microspaces-changed"]

  /// `nav-root`, then each microspace's `nav-microspace`, as a new client gets them.
  private func navOutlineLines() -> [String] {
    let tree = navTree
    return [Self.line(tree.root)] + tree.microspaceObjects.map { Self.line($0) }
  }

  private func conversationItems() -> [[String: Any]] {
    let live: [[String: Any]] = sessions.compactMap { session in
      guard session.kind == "agent", let stamp = session.stamp else { return nil }
      return [
        "location": session.location, "id": stamp, "stamp": stamp, "short": session.title,
        "session": session.id, "last_active": Date.now.timeIntervalSince1970,
        // Required, as the harness sends it: an item without it is dropped from the list.
        "active_elsewhere": false,
      ]
    }
    return live + inactive.map(\.item)
  }

  // MARK: Helpers

  static func line(_ object: [String: Any]) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }

  static func lastPart(_ path: String) -> String { (path as NSString).lastPathComponent }

  /// A demo source file of 3,000 lines: `let answer = 42  // name`, then numbered lines.
  static func longSource(_ name: String) -> String {
    "let answer = 42  // \(name)\n"
      + (2...3000).map { "// line \($0) of the demo source, long enough to scroll sideways\n" }.joined()
  }

  static func absolute(_ root: String, _ location: String) -> String {
    location == "." ? root : root + "/" + location
  }
}

/// A conversation no session runs: an inactive row.
struct DemoConversation {
  var location: String
  var stamp: String
  var short: String
  var daysAgo = 3.0
  var activeElsewhere = false

  var id: String { stamp + "-" + short }

  var item: [String: Any] {
    [
      "location": location, "id": id, "stamp": stamp, "short": short, "slug": short,
      "last_active": Date.now.addingTimeInterval(-daysAgo * 86_400).timeIntervalSince1970,
      "active_elsewhere": activeElsewhere,
    ]
  }
}

/// A value behind a lock.
final class DemoLocked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func withLock<T>(_ body: (inout Value) -> T) -> T {
    lock.withLock { body(&value) }
  }
}

/// Hands each request to the `DemoHarness` at its host and port. A stream stays open,
/// and the harness writes to it whenever it has something to say.
final class DemoHarnessProtocol: URLProtocol, @unchecked Sendable {
  private var harness: DemoHarness?

  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let harness = DemoHarness.find(request) else {
      reply(status: 404, lines: [])
      return
    }
    self.harness = harness
    harness.handle(request, body: Self.body(of: request), on: self)
  }

  override func stopLoading() {
    harness?.closed(self)
  }

  func reply(status: Int, lines: [String]) {
    respond(status: status)
    if !lines.isEmpty { client?.urlProtocol(self, didLoad: Self.data(lines)) }
    client?.urlProtocolDidFinishLoading(self)
  }

  func open(lines: [String]) {
    respond(status: 200)
    send(lines)
  }

  func send(_ lines: [String]) {
    client?.urlProtocol(self, didLoad: Self.data(lines))
  }

  func fail(_ error: URLError) {
    client?.urlProtocol(self, didFailWithError: error)
  }

  private func respond(status: Int) {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/jsonl"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
  }

  private static func data(_ lines: [String]) -> Data {
    Data(lines.map { $0 + "\n" }.joined().utf8)
  }

  /// URLSession moves a request's body into a stream before a protocol sees it.
  private static func body(of request: URLRequest) -> String {
    if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
    guard let stream = request.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 { break }
      data.append(buffer, count: count)
    }
    return String(decoding: data, as: UTF8.self)
  }
}

/// UI tests only: each demo window's agents as its harness holds them (`state`, `gate`,
/// `pausing`), shown as the demo mark's value. A failing test's summary reads it, to tell a
/// pause that never landed from a summary that never reached the screen (arch backlog
/// 20261201104325). Then `open rows: KEY | KEY`, the rows the phone has open in every window,
/// once any has opened one (145158).
@MainActor @Observable
final class DemoStateBoard {
  static let shared = DemoStateBoard()

  @ObservationIgnored private var byWindow: [String: [String]] = [:]
  @ObservationIgnored private var openRows: [String: Set<String>] = [:]
  private(set) var text = ""

  func set(_ lines: [String], for window: String) {
    guard byWindow[window] != lines else { return }
    byWindow[window] = lines
    compose()
  }

  func set(openRows keys: Set<String>, for window: String) {
    guard openRows[window] != keys else { return }
    openRows[window] = keys
    compose()
  }

  private func compose() {
    var parts = byWindow.keys.sorted().flatMap { byWindow[$0] ?? [] }
    if !openRows.isEmpty {
      let keys = openRows.values.reduce(into: Set<String>()) { $0.formUnion($1) }
      parts.append("open rows: " + keys.sorted().joined(separator: " | "))
    }
    text = parts.joined(separator: "; ")
  }

  /// A demo reset: the new harnesses report afresh.
  func clear() {
    byWindow = [:]
    openRows = [:]
    text = ""
  }
}
