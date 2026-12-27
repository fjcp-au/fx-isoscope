import Foundation

@testable import FXIsoscope

/// A pretend fx-macroharness listener behind `URLProtocol`: no port is bound and nothing
/// leaves the process. Each instance answers its own host, so tests running at once don't
/// meet. `streams` answers each `GET /v1/stream` in turn (once used up, a stream that
/// stays open and says nothing); `reply` answers each `POST /v1/request` from its body.
final class FakeHarness: @unchecked Sendable {
  struct Response: Sendable {
    var status: Int
    /// Lines of the body, each sent with its newline.
    var lines: [String] = []
    /// Keep the response open after the lines (a live stream).
    var stayOpen = false
    /// Hold the answer back this long (a request the harness takes a while over).
    var delay: TimeInterval = 0
  }

  /// One request as the fake saw it.
  struct Seen: Equatable, Sendable {
    var method: String
    var path: String
    var query: String?
    var authorization: String?
    var body: String
    /// The request's own timeout, to check which wait a request was given (092511).
    var timeout: TimeInterval = 0
  }

  let host = "harness-\(UUID().uuidString.prefix(8).lowercased()).test"
  var baseURL: URL { URL(string: "http://\(host):8123/")! }

  private let lock = NSLock()
  private var _streams: [Response] = []
  private var _seen: [Seen] = []
  private var _reply: @Sendable (String) -> Response = { _ in Response(status: 404) }
  private var _other: @Sendable (Seen) -> Response? = { _ in nil }

  var streams: [Response] {
    get { lock.withLock { _streams } }
    set { lock.withLock { _streams = newValue } }
  }

  var reply: @Sendable (String) -> Response {
    get { lock.withLock { _reply } }
    set { lock.withLock { _reply = newValue } }
  }

  var seen: [Seen] { lock.withLock { _seen } }

  /// Answers any other request (the nanovisor's, on the same host); nil is a 404.
  var other: @Sendable (Seen) -> Response? {
    get { lock.withLock { _other } }
    set { lock.withLock { _other = newValue } }
  }

  /// Registered for good: a fake lives as long as the test process (they are small).
  init() {
    Self.registry.withLock { $0[host] = self }
  }

  /// A session whose every request reaches this fake.
  var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeHarnessProtocol.self]
    return URLSession(configuration: configuration)
  }

  fileprivate func respond(to request: URLRequest, body: String) -> Response {
    let url = request.url!
    let seen = Seen(
      method: request.httpMethod ?? "GET", path: url.path,
      query: URLComponents(url: url, resolvingAgainstBaseURL: false)?.query,
      authorization: request.value(forHTTPHeaderField: "Authorization"), body: body,
      timeout: request.timeoutInterval)
    return lock.withLock {
      _seen.append(seen)
      switch (seen.method, seen.path) {
      case ("GET", "/v1/stream"):
        return _streams.isEmpty ? Response(status: 200, stayOpen: true) : _streams.removeFirst()
      case ("POST", "/v1/request"):
        return _reply(body)
      case ("DELETE", "/v1/stream"):
        return Response(status: 204)
      default:
        return _other(seen)
          ?? Response(status: 404, lines: [#"{"type":"error","message":"no such path"}"#])
      }
    }
  }

  fileprivate static func find(_ host: String?) -> FakeHarness? {
    guard let host else { return nil }
    return registry.withLock { $0[host] }
  }

  private static let registry = Locked<[String: FakeHarness]>([:])

  // MARK: Lines

  static func clientLine(_ id: Int, resumed: Bool) -> String {
    #"{"type":"client","client":\#(id),"resumed":\#(resumed)}"#
  }

  static let hello =
    #"{"type":"hello","protocol":1,"version":"0.6.0","kinds":["agent","mover","terminal"],"root":"/Users/me/fx-agents","client":1}"#

  /// The `req` and `type` of a request body.
  static func request(_ body: String) -> (req: String, type: String, object: [String: Any]) {
    let object =
      (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]) ?? [:]
    return (object["req"] as? String ?? "", object["type"] as? String ?? "", object)
  }
}

/// A value behind a lock.
final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func withLock<T>(_ body: (inout Value) -> T) -> T {
    lock.withLock { body(&value) }
  }

  var current: Value { withLock { $0 } }
}

/// Hands every request to the `FakeHarness` its host names.
final class FakeHarnessProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let fake = FakeHarness.find(request.url?.host) else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
      return
    }
    let response = fake.respond(to: request, body: Self.body(of: request))
    let deliver: @Sendable () -> Void = { [self] in
      let http = HTTPURLResponse(
        url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/jsonl"])!
      client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
      if !response.lines.isEmpty {
        client?.urlProtocol(
          self, didLoad: Data(response.lines.map { $0 + "\n" }.joined().utf8))
      }
      if !response.stayOpen { client?.urlProtocolDidFinishLoading(self) }
    }
    if response.delay > 0 {
      DispatchQueue.global().asyncAfter(deadline: .now() + response.delay) { deliver() }
    } else {
      deliver()
    }
  }

  override func stopLoading() {}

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

/// Waits until `condition` holds, polling, for at most `timeout`. True if it came to hold.
@MainActor
func eventually(
  timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while !condition() {
    if ContinuousClock.now > deadline { return false }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return true
}
