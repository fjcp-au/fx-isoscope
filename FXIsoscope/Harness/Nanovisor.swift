import Foundation
import Observation

/// FXNanovisor's status (protocol version 2, `GET /v1/status`): the Mac app the user opens
/// and quits himself that starts, stops and restarts FXMacroscope, so the phone can restart
/// it from anywhere (arch backlog 20261108062739; the protocol is fx-nanovisor's
/// `docs/protocol.md`). Beyond `nanovisor.name` and `app.running`, every field is
/// optional here, so a later version adding or dropping one still decodes.
struct NanovisorStatus: Decodable, Equatable, Sendable {
  /// Who answers: `name` is "FXNanovisor".
  struct Nanovisor: Decodable, Equatable, Sendable {
    var name: String
    var version: String?
    var pid: Int?
  }

  /// FXMacroscope.
  struct App: Decodable, Equatable, Sendable {
    var running: Bool
    var pid: Int?
    /// The running instance's version; absent when it isn't running or can't be known.
    var version: String?
    /// The bundle's version on disk (FXNanovisor 1.2.0); absent when unreadable or from an older
    /// FXNanovisor. A different one from `version` means a relaunch is waiting.
    var installed: String?
  }

  /// The action under way, or the last one until the next.
  struct Action: Decodable, Equatable, Sendable {
    struct Detail: Decodable, Equatable, Sendable {
      /// `starting`, `stopping`, `restarting` or `done`.
      var state: String?
      /// When done, the result or the error.
      var detail: String?
      /// While stopping, when the quit gives up and forces it (epoch seconds).
      var deadline: Double?

      enum CodingKeys: String, CodingKey { case state, detail, deadline }

      init(state: String?, detail: String? = nil, deadline: Double? = nil) {
        self.state = state
        self.detail = detail
        self.deadline = deadline
      }

      init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try? container.decodeIfPresent(String.self, forKey: .state)
        // Only a finished action's detail is promised to be text.
        detail = try? container.decodeIfPresent(String.self, forKey: .detail)
        deadline = try? container.decodeIfPresent(Double.self, forKey: .deadline)
      }
    }

    /// `start`, `stop` or `restart`.
    var kind: String
    var detail: Detail?

    var isUnderWay: Bool { detail?.state != "done" }
  }

  var nanovisor: Nanovisor
  var app: App
  var action: Action?

  /// The nanovisor's name and version, for the menu: "FXNanovisor 0.2.0".
  var nanovisorWords: String {
    nanovisor.version.map { "\(nanovisor.name) \($0)" } ?? nanovisor.name
  }

  /// An action is under way.
  var isActing: Bool { action?.isUnderWay == true }

  /// What the Mac's section in the switcher says.
  var words: String {
    if let action, action.isUnderWay {
      switch action.kind {
      case "restart": return "Restarting FXMacroscope…"
      case "stop": return "Stopping FXMacroscope…"
      default: return "Starting FXMacroscope…"
      }
    }
    guard app.running else { return "FXMacroscope isn't running" }
    let running = app.version.map { "FXMacroscope \($0) is running" }
      ?? (app.installed == nil ? "FXMacroscope is running" : "FXMacroscope is running, version unknown")
    return relaunchNote.map { "\(running) · \($0)" } ?? running
  }

  /// "relaunch for 1.128.0" while a relaunch is waiting: the one running isn't the one installed,
  /// or its version can't be known. Nil when not running, when FXNanovisor didn't say what is
  /// installed (an older one), or when they match.
  var relaunchNote: String? {
    guard app.running, let installed = app.installed, installed != app.version else { return nil }
    return "relaunch for \(installed)"
  }

  /// How the words are drawn.
  var tone: Tone {
    if isActing { return .acting }
    return app.running ? .running : .stopped
  }

  enum Tone { case running, stopped, acting }

  /// What the Mac's menu offers: Start while FXMacroscope isn't running, Stop and Restart
  /// while it is; nothing while an action is under way (FXNanovisor would refuse it with
  /// 409). FXNanovisor itself is quit from the Mac's Dock, never from the phone.
  var commands: [NanovisorCommand] {
    if isActing { return [] }
    return app.running ? [.stop, .restart] : [.start]
  }
}

/// What the phone asks a nanovisor to do, each after a question.
enum NanovisorCommand: String, CaseIterable, Identifiable, Sendable {
  case start, stop, restart
  var id: String { rawValue }

  var path: String { "v1/app/\(rawValue)" }

  var title: String {
    switch self {
    case .start: "Start FXMacroscope"
    case .stop: "Stop FXMacroscope"
    case .restart: "Restart FXMacroscope"
    }
  }

  var systemImage: String {
    switch self {
    case .start: "play"
    case .stop: "stop"
    case .restart: "arrow.clockwise"
    }
  }

  var isDestructive: Bool { self != .start }

  /// The question before it, about `mac`.
  func question(mac: String) -> String {
    switch self {
    case .start: "Start FXMacroscope on \(mac)?"
    case .stop: "Stop FXMacroscope on \(mac)?"
    case .restart: "Restart FXMacroscope on \(mac)?"
    }
  }

  var warning: String {
    switch self {
    case .start: "Its windows open and share again, and the phone reconnects to them."
    case .stop:
      "Its windows and their agents stop, and the phone loses them until FXMacroscope "
        + "starts again. It's forced to quit if it hasn't after 20 seconds."
    case .restart:
      "Its windows and their agents stop, then open and share again; the phone "
        + "reconnects to them."
    }
  }
}

/// One Mac's FXNanovisor over HTTP: the harness link's host on its port, with the Mac's
/// token.
struct NanovisorClient: Sendable {
  /// The nanovisor's well-known port, the same on every Mac.
  static let port = 8765

  let baseURL: URL
  let token: String
  let session: URLSession

  /// The nanovisor on a shared window's Mac: the window's link with the nanovisor's port
  /// (and `host` in place of the link's, when given).
  init?(harnessURL: URL, host: String? = nil, token: String, session: URLSession = .shared) {
    guard var components = URLComponents(url: harnessURL, resolvingAgainstBaseURL: false),
      components.host != nil
    else { return nil }
    if let host { components.host = host }
    components.port = Self.port
    components.path = "/"
    components.query = nil
    components.fragment = nil
    guard let url = components.url else { return nil }
    baseURL = url
    self.token = token
    self.session = session
  }

  /// Where it asks: the link's host, plus the Mac's `.local` name when the link names it
  /// some other way (a Tailscale name, say, which answers nothing while Tailscale is down
  /// on the Mac though the phone is on its LAN).
  static func clients(harnessURL: URL, token: String, session: URLSession = .shared)
    -> [NanovisorClient]
  {
    var clients = [NanovisorClient(harnessURL: harnessURL, token: token, session: session)]
    if let local = localName(harnessURL.host) {
      clients.append(NanovisorClient(harnessURL: harnessURL, host: local, token: token, session: session))
    }
    return clients.compactMap { $0 }
  }

  /// `home-mac.local` for `home-mac.tail1234.ts.net`; nil for a host already
  /// `.local`, an IP address or a single label.
  static func localName(_ host: String?) -> String? {
    guard let host, !host.hasSuffix(".local"), !host.contains(":"),
      host.contains(where: \.isLetter), let first = host.split(separator: ".").first,
      first.count < host.count
    else { return nil }
    return first + ".local"
  }

  /// The host it asks, for saying where it looked.
  var host: String { baseURL.host ?? baseURL.absoluteString }

  enum Failure: Error, Equatable {
    /// Nothing answered: normal while FXNanovisor isn't open on that Mac.
    case unreachable(String)
    case unauthorized
    /// Another action is under way.
    case busy(String)
    case status(Int)
    /// It answered, but its status couldn't be read.
    case unreadable(String)

    var message: String {
      switch self {
      case .unreachable(let why): "No FXNanovisor answered: \(why)"
      case .unauthorized: "FXNanovisor refused the Mac's token."
      case .busy(let why): why
      case .status(let code): "FXNanovisor answered \(code)."
      case .unreadable(let why): "FXNanovisor's status couldn't be read: \(why)"
      }
    }
  }

  func status() async -> Result<NanovisorStatus, Failure> {
    switch await send("GET", "v1/status") {
    case .success(let data):
      do {
        return .success(try JSONDecoder().decode(NanovisorStatus.self, from: data))
      } catch {
        return .failure(.unreadable(String(describing: error)))
      }
    case .failure(let failure):
      return .failure(failure)
    }
  }

  func perform(_ command: NanovisorCommand) async -> Result<Void, Failure> {
    await send("POST", command.path).map { _ in () }
  }

  private func send(_ method: String, _ path: String) async -> Result<Data, Failure> {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 5
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    if method == "POST" {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = Data("{}".utf8)
    }
    do {
      let (data, response) = try await session.data(for: request)
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      switch code {
      case 200..<300: return .success(data)
      case 401: return .failure(.unauthorized)
      case 409: return .failure(.busy(Self.error(in: data) ?? "Another action is under way."))
      default: return .failure(.status(code))
      }
    } catch {
      return .failure(.unreachable(error.localizedDescription))
    }
  }

  /// A reply's `error`.
  private static func error(in data: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
  }
}

/// One Mac's FXNanovisor, live: found through any of the Mac's shared windows' links (the
/// LAN's or Tailscale's, whether those windows are online or not), polled while the
/// switcher shows it, and followed after an action until it's done. None answering is
/// normal: it runs only while the user has it open on that Mac.
@MainActor
@Observable
final class MacNanovisor {
  enum Reach: Equatable {
    case unknown
    /// None answered (or it refused the token): the Mac's section says why, quietly.
    case absent
    case found
  }

  private(set) var reach: Reach = .unknown
  private(set) var status: NanovisorStatus?
  /// Where the last look found none, and why: said quietly under the Mac's heading.
  private(set) var misses: [Miss] = []

  struct Miss: Equatable {
    let host: String
    let failure: NanovisorClient.Failure
  }

  /// Why none was found, in short; nil unless absent. A refusal or an unreadable answer
  /// outranks no answer, since it means one is there.
  var absentWords: String? {
    guard reach == .absent else { return nil }
    if misses.isEmpty { return "No window link to find FXNanovisor by" }
    if misses.contains(where: { $0.failure == .unauthorized }) {
      return "FXNanovisor refused the token"
    }
    for miss in misses {
      switch miss.failure {
      case .unreadable: return "FXNanovisor's status couldn't be read"
      case .status(let code): return "FXNanovisor answered \(code)"
      default: continue
      }
    }
    return "No FXNanovisor answered"
  }
  /// A command sent and not yet seen through: the section says so meanwhile.
  private(set) var sent: NanovisorCommand?

  /// Where to look: one client per distinct window link, the last that answered first.
  @ObservationIgnored var clients: [NanovisorClient] = []
  /// Called when an action the phone asked for is over, so the Mac's windows reconnect at
  /// once rather than at their next backoff.
  @ObservationIgnored var actionDone: () -> Void = {}
  @ObservationIgnored private var following: Task<Void, Never>?
  @ObservationIgnored private var working: NanovisorClient?
  /// How long to follow an action: a stop can take 20 s before it's forced, then a start.
  @ObservationIgnored var followFor: Duration = .seconds(180)
  @ObservationIgnored var followEvery: Duration = .seconds(2)

  /// Restarting, stopping or starting, by the status or by a command just sent.
  var isActing: Bool { sent != nil || status?.isActing == true }

  /// Asks for the status, trying the client that last answered first.
  func refresh() async {
    var tried = Set<URL>()
    var misses: [Miss] = []
    for client in ([working].compactMap { $0 } + clients) where tried.insert(client.baseURL).inserted {
      switch await client.status() {
      case .success(let status):
        working = client
        self.status = status
        self.misses = []
        reach = .found
        return
      case .failure(let failure):
        misses.append(Miss(host: client.host, failure: failure))
      }
    }
    working = nil
    status = nil
    self.misses = misses
    reach = .absent
  }

  /// Sends `command`; nil when FXNanovisor took it, else why not. Then follows it.
  func perform(_ command: NanovisorCommand) async -> String? {
    guard let client = working ?? clients.first else { return "No FXNanovisor answered." }
    switch await client.perform(command) {
    case .success:
      sent = command
      follow()
      return nil
    case .failure(let failure):
      return failure.message
    }
  }

  /// Polls until the action is done (or FXNanovisor is gone), then `actionDone`.
  private func follow() {
    following?.cancel()
    following = Task { [weak self] in
      guard let self else { return }
      let deadline = ContinuousClock.now + followFor
      var seenUnderWay = false
      var polls = 0
      while !Task.isCancelled, ContinuousClock.now < deadline {
        try? await Task.sleep(for: followEvery)
        await refresh()
        polls += 1
        if status?.isActing == true { seenUnderWay = true }
        if reach == .absent { break }
        // Done: under way no more after being seen so. One too quick to be seen under way
        // (a start of a running app) shows done at once; a last action of the same kind
        // can show done before the new one replaces it, so give that a few polls.
        if status?.isActing == false, seenUnderWay || polls >= 3 { break }
      }
      sent = nil
      if !Task.isCancelled { actionDone() }
    }
  }
}
