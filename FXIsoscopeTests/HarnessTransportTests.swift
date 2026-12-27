import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

// scopekit 6.8.0 has a transport of the same name; the tests (this file's and
// AppStateTests's) are about the app's own.
typealias HTTPHarnessTransport = FXIsoscope.HTTPHarnessTransport

/// The HTTP transport against a pretend harness (`FakeHarness`, no port bound): the
/// stream's first line, blank keep-alives, resuming after a drop, refusals, each request's
/// answer, and the pairing probe.
struct HarnessTransportTests {
  typealias Event = HTTPHarnessTransport.StreamEvent

  private func transport(_ fake: FakeHarness, token: String = "tok") -> HTTPHarnessTransport {
    HTTPHarnessTransport(baseURL: fake.baseURL, token: token, session: fake.session)
  }

  /// Runs the stream until `count` events have come (or `timeout`), then stops it.
  private func events(
    _ transport: HTTPHarnessTransport, count: Int, timeout: Duration = .seconds(6)
  ) async -> [Event] {
    let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
    let run = Task {
      await transport.run { continuation.yield($0) }
      continuation.finish()
    }
    let timer = Task {
      try? await Task.sleep(for: timeout)
      continuation.finish()
    }
    var got: [Event] = []
    for await event in stream {
      got.append(event)
      if got.count == count { break }
    }
    run.cancel()
    timer.cancel()
    return got
  }

  private static let started = #"{"type":"session-started","session":"s1","kind":"agent","location":"ms"}"#

  // MARK: The stream

  @Test func theStreamOpensWithItsClientThenHandsOnEveryLineButBlankOnes() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(7, resumed: false), "", FakeHarness.hello, "  ", Self.started],
        stayOpen: true)
    ]
    let transport = transport(fake)
    let got = await events(transport, count: 3)
    #expect(got == [.opened(client: 7, resumed: false), .line(FakeHarness.hello), .line(Self.started)])
    #expect(transport.client == 7)
    let first = fake.seen.first
    #expect(first?.method == "GET")
    #expect(first?.path == "/v1/stream")
    #expect(first?.query == nil, "a new client names none")
    #expect(first?.authorization == "Bearer tok")
  }

  @Test func aDroppedStreamReopensAsTheSameClient() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(7, resumed: false), FakeHarness.hello]),
      .init(status: 200, lines: [FakeHarness.clientLine(7, resumed: true)], stayOpen: true),
    ]
    let got = await events(transport(fake), count: 4)
    #expect(got.count == 4)
    #expect(got.first == .opened(client: 7, resumed: false))
    if case .dropped = got[2] {} else { Issue.record("expected a drop, got \(got[2])") }
    #expect(got.last == .opened(client: 7, resumed: true))
    let streams = fake.seen.filter { $0.path == "/v1/stream" }
    #expect(streams.map(\.query) == [nil, "client=7"])
  }

  /// The `client` line's `caught_up` reaches the connection (scopekit 25.2.0, item 102717),
  /// so it needn't guess a replay from a missing `hello`.
  @Test func aResumedStreamSaysHowItWasCaughtUp() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(7, resumed: false), FakeHarness.hello]),
      .init(
        status: 200, lines: [#"{"type":"client","client":7,"resumed":true,"caught_up":"replay"}"#],
        stayOpen: true),
    ]
    let got = await events(transport(fake), count: 4)
    #expect(got.first == .opened(client: 7, resumed: false, caughtUp: nil))
    #expect(got.last == .opened(client: 7, resumed: true, caughtUp: .replay))
  }

  @Test func aStreamWithoutItsClientLineHandsOnNothing() async {
    let fake = FakeHarness()
    fake.streams = [.init(status: 200, lines: [FakeHarness.hello], stayOpen: true)]
    let transport = transport(fake)
    let got = await events(transport, count: 1, timeout: .milliseconds(500))
    #expect(got.isEmpty)
    #expect(transport.client == nil)
  }

  @Test(arguments: [
    (401, HTTPHarnessTransport.Refusal.unauthorized),
    (404, .notHarness),
  ])
  func aRefusedStreamStopsForGood(status: Int, refusal: HTTPHarnessTransport.Refusal) async {
    let fake = FakeHarness()
    fake.streams = [.init(status: status)]
    let got = await events(transport(fake), count: 2, timeout: .seconds(2))
    #expect(got == [.refused(refusal)], "no retry after a refusal")
    #expect(fake.seen.count == 1)
  }

  @Test func anotherStatusIsADropAndRetried() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 500),
      .init(status: 200, lines: [FakeHarness.clientLine(3, resumed: false)], stayOpen: true),
    ]
    let got = await events(transport(fake), count: 2)
    #expect(got.count == 2)
    if case .dropped(let why) = got.first { #expect(why.contains("500")) }
    #expect(got.last == .opened(client: 3, resumed: false))
  }

  // MARK: Requests

  @Test func aRequestBeforeTheStreamOpensFails() async {
    let fake = FakeHarness()
    let client = HarnessClient(transport: transport(fake)) { _ in }
    let reply = await client.request(.ping)
    guard case .error(_, _, let message, _) = reply else {
      Issue.record("expected an error, got \(reply)")
      return
    }
    #expect(message.contains("Not connected"))
    #expect(fake.seen.isEmpty)
  }

  @Test func aRequestIsPostedForItsClientAndItsReplyComesBackInTheResponse() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(7, resumed: false)], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, _, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [#"{"type":"pong","req":"\#(req)"}"#])
    }
    let transport = transport(fake)
    let opened = Task { await events(transport, count: 1, timeout: .seconds(30)) }
    #expect(await eventually { transport.client == 7 })
    let client = HarnessClient(transport: transport) { _ in }
    let reply = await client.request(.ping)
    #expect(reply.req != nil)
    if case .pong = reply {} else { Issue.record("expected pong, got \(reply)") }
    let post = fake.seen.first { $0.method == "POST" }
    #expect(post?.path == "/v1/request")
    #expect(post?.query == "client=7")
    #expect(post?.authorization == "Bearer tok")
    #expect(post.map { FakeHarness.request($0.body).type } == "ping")
    opened.cancel()
  }

  @Test func anInputThatWentThroughIsQuietAndARefusedOneIsHeard() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(2, resumed: false)], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, _, object) = FakeHarness.request(body)
      let payload = object["payload"] as? [String: Any]
      if payload?["text"] as? String == "late" {
        return .init(
          status: 200,
          lines: [#"{"type":"error","req":"\#(req)","session":"s1","message":"the `prompt` gate was already answered"}"#])
      }
      return .init(status: 204)
    }
    let transport = transport(fake)
    let opened = Task { await events(transport, count: 1, timeout: .seconds(30)) }
    #expect(await eventually { transport.client == 2 })
    let refusals = Locked<[String]>([])
    let client = HarnessClient(transport: transport) { _ in }
    client.sendInput(session: "s1", payload: #"{"type":"line","text":"first"}"#) { message in
      refusals.withLock { $0.append("first: \(message)") }
    }
    client.sendInput(session: "s1", payload: #"{"type":"line","text":"late"}"#) { message in
      refusals.withLock { $0.append("late: \(message)") }
    }
    #expect(await eventually { !refusals.current.isEmpty })
    try? await Task.sleep(for: .milliseconds(200))
    #expect(refusals.current == ["late: the `prompt` gate was already answered"])
    opened.cancel()
  }

  @Test func inputsGoUpInTheOrderTypedWhileOtherRequestsDontWait() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(2, resumed: false)], stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let payload = object["payload"] as? [String: Any]
      if type == "ping" { return .init(status: 200, lines: [#"{"type":"pong","req":"\#(req)"}"#]) }
      // The first keystroke is slow to be answered; the rest mustn't overtake it.
      return .init(status: 204, delay: payload?["data"] as? String == "YQ==" ? 0.3 : 0)
    }
    let transport = transport(fake)
    let opened = Task { await events(transport, count: 1, timeout: .seconds(30)) }
    #expect(await eventually { transport.client == 2 })
    let client = HarnessClient(transport: transport) { _ in }
    for key in ["a", "b", "c", "d"] {
      client.sendInput(session: "s1", payload: #"{"type":"input","data":"\#(Data(key.utf8).base64EncodedString())"}"#)
    }
    let pong = await client.request(.ping)
    #expect(pong == .pong(req: "c5"), "a request doesn't queue behind the inputs")
    #expect(await eventually { fake.seen.filter { FakeHarness.request($0.body).type == "input" }.count == 4 })
    let typed = fake.seen.compactMap { seen -> String? in
      let object = FakeHarness.request(seen.body).object
      guard let data = (object["payload"] as? [String: Any])?["data"] as? String else { return nil }
      return Data(base64Encoded: data).map { String(decoding: $0, as: UTF8.self) }
    }
    #expect(typed == ["a", "b", "c", "d"])
    opened.cancel()
  }

  @Test(arguments: [
    (409, "reconnecting"),
    (503, "dropped this phone"),
    (504, "didn't answer in time"),
    (401, "scan the Mac's QR code again"),
  ])
  func aRefusedRequestIsExplained(status: Int, words: String) {
    let body = Data(#"{"type":"error","message":"no stream for client 7"}"#.utf8)
    guard case .failed(let message) = HTTPHarnessTransport.answer(status: status, body: body)
    else {
      Issue.record("expected a failure")
      return
    }
    #expect(message.contains(words))
    #expect(message.contains("no stream for client 7") == (status != 401))
  }

  @Test func aReplyThatIsntProtocolIsAFailure() {
    let answer = HTTPHarnessTransport.answer(status: 200, body: Data("<html>".utf8))
    guard case .failed = answer else {
      Issue.record("expected a failure, got \(answer)")
      return
    }
  }

  @Test func noContentMeansTheInputWentThrough() {
    #expect(HTTPHarnessTransport.answer(status: 204, body: Data()) == .accepted)
  }

  // MARK: The start wait (092511)

  @Test func theStartOrJoinKindsAreTheTypesTheEncoderWrites() {
    let requests: [HarnessRequest] = [
      .start(kind: "agent", location: "ms"), .attach(session: "s1"), .scratchNew(),
      .scratchNoteNew,
    ]
    let types = Set(
      requests.map { request -> String in
        let object =
          try? JSONSerialization.jsonObject(with: Data(request.wireLine(req: nil).utf8))
          as? [String: Any]
        return object?["type"] as? String ?? ""
      })
    #expect(types == HTTPHarnessTransport.startOrJoinKinds)
  }

  @Test func eachStartOrJoinRequestIsRecognizedAndOthersAreNot() {
    for request in [
      HarnessRequest.start(kind: "agent", location: "ms"), .attach(session: "s1"),
      .scratchNew(), .scratchNoteNew,
    ] {
      #expect(HTTPHarnessTransport.startsOrJoins(request.wireLine(req: nil)))
    }
    for request in [HarnessRequest.list, .ping, .stop(session: "s1")] {
      #expect(!HTTPHarnessTransport.startsOrJoins(request.wireLine(req: nil)))
    }
    #expect(!HTTPHarnessTransport.startsOrJoins("not json"))
  }

  @Test func theStartWaitOutlastsTheGatewaysAndTheOrdinaryOne() {
    #expect(HTTPHarnessTransport.startTimeout > 600)
    #expect(HTTPHarnessTransport.startTimeout > HTTPHarnessTransport.requestTimeout)
  }

  @Test func aStartThatTimesOutAtTheGatewayTellsWhereToLook() {
    let start = HTTPHarnessTransport.answer(status: 504, body: Data(), starts: true)
    let other = HTTPHarnessTransport.answer(status: 504, body: Data())
    guard case .failed(let startWords) = start, case .failed(let otherWords) = other else {
      Issue.record("expected failures")
      return
    }
    #expect(startWords.contains("It may still open: look in the session list."))
    #expect(!otherWords.contains("may still open"))
  }

  @Test func aStartGoesOutWithTheStartWaitAndOtherRequestsWithTheRequestWait() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(7, resumed: false)], stayOpen: true)
    ]
    fake.reply = { _ in FakeHarness.Response(status: 204) }
    let transport = HTTPHarnessTransport(
      baseURL: fake.baseURL, token: "tok", session: fake.session, startTimeout: 77,
      requestTimeout: 11)
    let opened = Task { await events(transport, count: 1, timeout: .seconds(30)) }
    defer { opened.cancel() }
    #expect(await eventually { transport.client == 7 })
    for request in [HarnessRequest.start(kind: "agent", location: "ms"), .list] {
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        transport.send(line: request.wireLine(req: "r1"), req: "r1") { _ in done.resume() }
      }
    }
    let waits = fake.seen.filter { $0.path == "/v1/request" }.map(\.timeout)
    #expect(waits == [77, 11])
  }

  // MARK: Leaving and probing

  @Test func leavingDeletesTheStream() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(status: 200, lines: [FakeHarness.clientLine(5, resumed: false)], stayOpen: true)
    ]
    let transport = transport(fake)
    let opened = Task { await events(transport, count: 1, timeout: .seconds(30)) }
    #expect(await eventually { transport.client == 5 })
    opened.cancel()
    await transport.leave()
    let delete = fake.seen.first { $0.method == "DELETE" }
    #expect(delete?.path == "/v1/stream")
    #expect(delete?.query == "client=5")
    #expect(transport.client == nil)
  }

  @Test func theProbeFindsAHarnessAndLeavesNoClientBehind() async {
    let fake = FakeHarness()
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(11, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    let result = await HTTPHarnessTransport.probe(
      baseURL: fake.baseURL, token: "tok", session: fake.session)
    #expect(result == .harness)
    #expect(fake.seen.contains { $0.method == "DELETE" && $0.query == "client=11" })
  }

  @Test(arguments: [
    (404, HTTPHarnessTransport.ProbeResult.notHarness),
    (401, .unauthorized),
  ])
  func theProbeTellsOtherAnswersApart(status: Int, result: HTTPHarnessTransport.ProbeResult)
    async
  {
    let fake = FakeHarness()
    fake.streams = [.init(status: status)]
    #expect(
      await HTTPHarnessTransport.probe(baseURL: fake.baseURL, token: "t", session: fake.session)
        == result)
  }
}
