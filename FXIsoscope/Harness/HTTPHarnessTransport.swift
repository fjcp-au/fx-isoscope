import Foundation
import MacroHarness

/// fx-macroharness's protocol carried over HTTP (its `docs/protocol.md`, "Over the
/// network"): the stream (`GET /v1/stream`) brings everything the harness sends this
/// client except replies, and each request is its own `POST /v1/request?client=ID`,
/// answered in its response. Every call carries the bearer token.
///
/// `run` keeps the stream open: it reads the `client` line first, then hands each line on;
/// on a drop it reopens with `?client=ID` (the harness's grace period keeps this client's
/// sessions for about a minute), backing off while the Mac doesn't answer. With
/// `&received=N`, the lines the client has had (fx-macroharness 0.12.0, "Resuming from the
/// log"), the harness resends from there instead of replaying every session. It stops for
/// good on `401` (the token is wrong) or `404` (no harness there).
///
/// Lives in this app because `MacroHarness` is fx-macroscope's package. It is Foundation
/// only and knows nothing of the phone, so it could move into the package as is once a
/// second HTTP client exists, or to test it against the harness's own fixtures.
final class HTTPHarnessTransport: HarnessTransport, @unchecked Sendable {
  /// What the stream did, in order with its lines.
  enum StreamEvent: Equatable, Sendable {
    /// The stream is open, for client `client`; `resumed` false means a new client, which
    /// watches nothing (after a drop longer than the grace period, its sessions are gone).
    /// `caughtUp`: how a resumed stream is caught up (`queued` or `replay`); nil when the
    /// `client` line names none (a new client, or an older harness).
    case opened(client: Int, resumed: Bool, caughtUp: HarnessStreamLine.CaughtUp? = nil)
    /// One line from the stream: `hello`, a broadcast, or a session's traffic.
    case line(String)
    /// The stream ended or couldn't be opened; `run` tries again after a pause.
    case dropped(String)
    /// The harness refused the stream for good; `run` has returned.
    case refused(Refusal)
  }

  enum Refusal: Equatable, Sendable {
    /// `401`: the token is wrong (the Mac shared again with a new one): pair again.
    case unauthorized
    /// `404`: the server there doesn't serve `/v1/stream`, so it isn't a harness.
    case notHarness
  }

  let baseURL: URL
  private let token: String
  private let session: URLSession
  /// A copy of `session` whose own timeouts outlast `startWait`: `URLSession.shared` caps a
  /// request at 60 s, so a longer per-request value alone can be ignored. The copy keeps a
  /// test stub's `protocolClasses`.
  private let startSession: URLSession
  private let startWait: TimeInterval
  private let requestWait: TimeInterval
  private let lock = NSLock()
  private var clientID: Int?
  /// The last `input` sent: each one waits for the one before it to be answered, so
  /// keystrokes reach the harness in the order typed (separate POSTs could overtake).
  private var inputTail: Task<Void, Never>?

  /// The pause before reopening a dropped stream, doubling to `maxBackoff`.
  static let firstBackoff: Duration = .seconds(1)
  static let maxBackoff: Duration = .seconds(15)
  /// How long the stream may go without a byte: the harness sends a blank line every 15 s.
  static let streamIdleTimeout: TimeInterval = 45
  /// The harness gives up on most replies after 10 s (`504`); a little longer here.
  static let requestTimeout: TimeInterval = 15
  /// How long a request that starts or joins a session waits, and which requests those are:
  /// scopekit's, so one copy is kept by hand (092511).
  static let startTimeout: TimeInterval = MacroHarness.HTTPHarnessTransport.startTimeout
  static let startOrJoinKinds: Set<String> = MacroHarness.HTTPHarnessTransport.startOrJoinKinds
  /// Pairing waits this long for an answer before pairing the link as before.
  static let probeTimeout: TimeInterval = 8
  /// A reach check waits this long (`reach()`): a Mac on the link answers in well under a
  /// second, so this tells "unreachable" from "slow" long before the stream's own 45 s.
  static let reachTimeout: TimeInterval = 5

  init(
    baseURL: URL, token: String, session: URLSession = .shared,
    startTimeout: TimeInterval = HTTPHarnessTransport.startTimeout,
    requestTimeout: TimeInterval = HTTPHarnessTransport.requestTimeout
  ) {
    self.baseURL = baseURL
    self.token = token
    self.session = session
    let configuration = session.configuration
    configuration.timeoutIntervalForRequest = startTimeout + 60
    configuration.timeoutIntervalForResource = startTimeout + 60
    self.startSession = URLSession(configuration: configuration)
    self.startWait = startTimeout
    self.requestWait = requestTimeout
  }

  /// The client ID the harness gave the open (or last) stream.
  var client: Int? { lock.withLock { clientID } }

  // MARK: Requests

  func send(
    line: String, req: String, answer: @escaping @Sendable (HarnessTransportAnswer) -> Void
  ) {
    let deliver: @Sendable () async -> Void = { [self] in
      switch await post(line) {
      case .success(let (status, data)):
        answer(Self.answer(status: status, body: data, starts: Self.startsOrJoins(line)))
      case .failure(let failure): answer(.failed(failure.message))
      }
    }
    let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    guard object?["type"] as? String == "input" else {
      Task { await deliver() }  // other requests don't wait on each other
      return
    }
    lock.withLock {
      let previous = inputTail
      inputTail = Task {
        await previous?.value
        await deliver()
      }
    }
  }

  /// Returns once every `input` sent so far has been answered (its refusal, if any, has
  /// reached the `HarnessClient` by then): an accepted input gets no reply to wait for.
  func inputsSettled() async {
    let tail = lock.withLock { inputTail }
    await tail?.value
  }

  struct Failure: Error, Equatable {
    let message: String
  }

  /// `POST /v1/request?client=ID` with `line` as the body: the status and body, or why
  /// there's none.
  private func post(_ line: String) async -> Result<(Int, Data), Failure> {
    guard let client else { return .failure(Failure(message: "Not connected to the harness yet.")) }
    var request = URLRequest(url: url("v1/request", client: client))
    request.httpMethod = "POST"
    request.httpBody = Data(line.utf8)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let long = Self.startsOrJoins(line)
    request.timeoutInterval = long ? startWait : requestWait
    authorize(&request)
    do {
      let (data, response) = try await (long ? startSession : session).data(for: request)
      return .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data))
    } catch {
      return .failure(Failure(message: Self.describe(error)))
    }
  }

  /// Whether a request line starts or joins a session (its `type` is in `startOrJoinKinds`).
  static func startsOrJoins(_ line: String) -> Bool {
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      let type = object["type"] as? String
    else { return false }
    return startOrJoinKinds.contains(type)
  }

  /// A request's HTTP response as the client's answer: `200`'s body is the reply, `204`
  /// an input that went through, anything else a failure in words the user can act on (with
  /// the harness's own `error` message, when the body has one).
  static func answer(status: Int, body: Data, starts: Bool = false) -> HarnessTransportAnswer {
    let text = String(decoding: body, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    switch status {
    case 200:
      guard let message = HarnessMessage(line: text) else {
        return .failed("The harness's answer didn't make sense — is FXIsoscope up to date?")
      }
      return .reply(message)
    case 204:
      return .accepted
    default:
      var detail: String?
      if case .error(_, _, let message, _)? = HarnessMessage(line: text) { detail = message }
      return .failed(statusMessage(status, detail: detail, starts: starts))
    }
  }

  /// The words for a refused request.
  /// A start that timed out may still have started: the hub's late `session-started`
  /// lists the session.
  static func statusMessage(_ status: Int, detail: String?, starts: Bool = false) -> String {
    let words =
      switch status {
      case 401: "The harness refused the pairing token — scan the Mac's QR code again."
      case 409: "Not connected to the harness — reconnecting."
      case 503: "The harness dropped this phone while the request waited."
      case 504:
        starts
          ? "The harness didn't answer in time. It may still open: look in the session list."
          : "The harness didn't answer in time."
      default: "The harness answered HTTP \(status)."
      }
    guard let detail, !detail.isEmpty, status != 401 else { return words }
    return "\(words) (\(detail))"
  }

  // MARK: The stream

  /// Opens the stream and keeps it open until cancelled or refused, handing each event to
  /// `handle` on the reading task, in order. Before reopening for a known client it asks
  /// `received` how many lines the client has taken in (`HarnessStreamLine.countsTowardsResume`), and
  /// resumes from there; nil resumes without a count, which the harness answers with a
  /// replay.
  func run(
    received: @escaping @Sendable () async -> Int? = { nil },
    _ handle: @escaping @Sendable (StreamEvent) -> Void
  ) async {
    var backoff = Self.firstBackoff
    while !Task.isCancelled {
      do {
        let count = client == nil ? nil : await received()
        if Task.isCancelled { return }
        let (bytes, status) = try await openStream(received: count)
        switch status {
        case 200: break
        case 401:
          handle(.refused(.unauthorized))
          return
        case 404:
          handle(.refused(.notHarness))
          return
        default:
          throw StreamError.status(status)
        }
        var opened = false
        for try await raw in bytes.lines {
          // A blank line every 15 s keeps a quiet stream alive.
          guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
          if opened {
            handle(.line(raw))
          } else if let client = HarnessStreamLine.Client(line: raw) {
            lock.withLock { clientID = client.id }
            opened = true
            backoff = Self.firstBackoff
            handle(.opened(client: client.id, resumed: client.resumed, caughtUp: client.caughtUp))
          }
        }
        if Task.isCancelled { return }
        handle(.dropped("The harness closed the connection."))
      } catch {
        if Task.isCancelled { return }
        handle(.dropped(Self.describe(error)))
      }
      try? await Task.sleep(for: backoff)
      backoff = min(backoff * 2, Self.maxBackoff)
    }
  }

  /// `GET /v1/stream`, naming the client this transport last had, if any, and how many
  /// of its lines it has had.
  private func openStream(
    received: Int? = nil, timeout: TimeInterval = HTTPHarnessTransport.streamIdleTimeout
  ) async throws -> (URLSession.AsyncBytes, Int) {
    var request = URLRequest(url: url("v1/stream", client: client, received: received))
    request.timeoutInterval = timeout
    authorize(&request)
    let (bytes, response) = try await session.bytes(for: request)
    return (bytes, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  /// Leaves cleanly (`DELETE /v1/stream`): the harness detaches this client from every
  /// session at once, rather than after the grace period. Best effort.
  func leave() async {
    guard let client else { return }
    var request = URLRequest(url: url("v1/stream", client: client))
    request.httpMethod = "DELETE"
    request.timeoutInterval = 5
    authorize(&request)
    _ = try? await session.data(for: request)
    lock.withLock { clientID = nil }
  }

  /// Whether anything answers at `baseURL` within `reachTimeout`: a plain `GET /` with no
  /// token, so any HTTP answer at all (the harness's `404` included) means the Mac is on the
  /// link. nil when it answered; else the words for why not. `NWPathMonitor` can't tell
  /// this: Tailscale off leaves the phone's own network up, and the stream only times out
  /// after `streamIdleTimeout`.
  func reach() async -> Unreached? {
    var request = URLRequest(url: baseURL)
    request.timeoutInterval = Self.reachTimeout
    request.cachePolicy = .reloadIgnoringLocalCacheData
    do {
      _ = try await session.data(for: request)
      return nil
    } catch {
      return Self.unreached(error)
    }
  }

  /// Why a reach check failed: its kind, which picks the words the user sees, and the
  /// error's own words, for the connection log.
  struct Unreached: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
      /// No route to the Mac (timed out, no such host, no network): Tailscale off, the
      /// Mac asleep, or the phone on another network.
      case noRoute
      /// The Mac is there but refused the connection: nothing listens on the port (the
      /// window not shared, FXMacroscope quit).
      case notListening
      /// Anything else: `detail` says what.
      case other
    }
    let kind: Kind
    let detail: String
  }

  static func unreached(_ error: any Error) -> Unreached {
    let kind: Unreached.Kind
    switch (error as? URLError)?.code {
    case .timedOut?, .cannotFindHost?, .dnsLookupFailed?, .notConnectedToInternet?:
      kind = .noRoute
    case .cannotConnectToHost?: kind = .notListening
    default: kind = .other
    }
    return Unreached(kind: kind, detail: describe(error))
  }

  // MARK: Probing

  /// What the server a pairing link names turned out to be.
  enum ProbeResult: Equatable, Sendable {
    /// A harness: it opened a stream (which the probe then left).
    case harness
    /// Something that doesn't serve `/v1/stream`: not a harness.
    case notHarness
    /// A harness that refused the token.
    case unauthorized
    /// No answer, or one that didn't say.
    case unknown(String)
  }

  /// Asks the server at `baseURL` whether it is a harness: the harness answers
  /// `GET /v1/stream`, so a link to anything else (or a mistyped port) is told apart
  /// before it's saved. A harness's stream is read up to
  /// its `client` line, then left (`DELETE`), so the probe leaves no client behind.
  static func probe(
    baseURL: URL, token: String, session: URLSession = .shared
  ) async -> ProbeResult {
    let transport = HTTPHarnessTransport(baseURL: baseURL, token: token, session: session)
    do {
      let (bytes, status) = try await transport.openStream(timeout: probeTimeout)
      defer { bytes.task.cancel() }
      switch status {
      case 200: break
      case 401: return .unauthorized
      case 404: return .notHarness
      default: return .unknown(StreamError.status(status).localizedDescription)
      }
      for try await raw in bytes.lines {
        guard let client = HarnessStreamLine.Client(line: raw) else { continue }
        transport.lock.withLock { transport.clientID = client.id }
        await transport.leave()
        return .harness
      }
      return .unknown("The Mac's answer didn't make sense.")
    } catch {
      return .unknown(describe(error))
    }
  }

  // MARK: One request

  /// A `HarnessClient` of its own for one errand, for an app woken in the background (a
  /// notification's Approve or Deny) or run by an intent: opens a stream (requests need
  /// one), runs `body` with a client over this transport (its replies come as the
  /// responses, so the stream's lines are not read), leaves, and gives what `body` gave,
  /// or the words for why the stream didn't open. The stream is opened with `timeout`, so
  /// the whole stays within what iOS gives.
  static func once<Answer: Sendable>(
    baseURL: URL, token: String, session: URLSession = .shared,
    timeout: TimeInterval = probeTimeout,
    _ body: (HarnessClient, HTTPHarnessTransport) async -> Answer
  ) async -> Result<Answer, Failure> {
    let transport = HTTPHarnessTransport(baseURL: baseURL, token: token, session: session)
    do {
      let (bytes, status) = try await transport.openStream(timeout: timeout)
      defer { bytes.task.cancel() }
      guard status == 200 else {
        return .failure(Failure(message: statusMessage(status, detail: nil)))
      }
      for try await raw in bytes.lines {
        guard let client = HarnessStreamLine.Client(line: raw) else { continue }
        transport.lock.withLock { transport.clientID = client.id }
        let result = await body(HarnessClient(transport: transport) { _ in }, transport)
        await transport.leave()
        return .success(result)
      }
      return .failure(Failure(message: "The Mac's answer didn't make sense."))
    } catch {
      return .failure(Failure(message: describe(error)))
    }
  }

  // MARK: Helpers

  private func url(_ path: String, client: Int?, received: Int? = nil) -> URL {
    var components = URLComponents(
      url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
    var items: [URLQueryItem] = []
    if let client { items.append(URLQueryItem(name: "client", value: String(client))) }
    if client != nil, let received {
      items.append(URLQueryItem(name: "received", value: String(received)))
    }
    components.queryItems = items.isEmpty ? nil : items
    return components.url!
  }

  private func authorize(_ request: inout URLRequest) {
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
  }

  enum StreamError: Error, LocalizedError {
    case status(Int)

    var errorDescription: String? {
      switch self {
      case .status(let code): "The harness answered HTTP \(code)."
      }
    }
  }

  /// The words for a failed call, in the terms the user can act on.
  static func describe(_ error: any Error) -> String {
    if let url = error as? URLError {
      switch url.code {
      case .timedOut: return "The Mac didn't answer in time."
      case .cannotFindHost, .dnsLookupFailed:
        return "Can't find \(url.failingURL?.host ?? "the Mac")."
      case .cannotConnectToHost:
        return "The Mac isn't listening — is the window still shared?"
      case .networkConnectionLost: return "The connection to the Mac dropped."
      case .notConnectedToInternet:
        return "No network — or Local Network access is off (Settings › Privacy)."
      default: break
      }
    }
    return error.localizedDescription
  }
}
