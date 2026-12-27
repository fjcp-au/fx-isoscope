import Foundation
import MacroHarness
import Testing

@testable import FXIsoscope

/// Terminal sessions on the phone (step 9), against a fake harness over HTTP: a late
/// watcher's redraw, typing as base64 `input`, the size following the screen while the
/// phone controls it, Take Control, and the shell's exit.
@MainActor
struct HarnessTerminalTests {
  /// A connection to `fake`, online, that answers `attach`, `detach`, `start` (a terminal,
  /// `s7`) and `list`, and takes every `input` (204) unless `refuse` says otherwise.
  private func online(
    _ fake: FakeHarness, stream lines: [String] = [],
    refuse: @escaping @Sendable ([String: Any]) -> String? = { _ in nil }
  ) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(5, resumed: false), FakeHarness.hello] + lines,
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      let session = object["session"] as? String ?? ""
      switch type {
      case "input":
        if let message = refuse(object["payload"] as? [String: Any] ?? [:]) {
          return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","session":"\#(session)","message":"\#(message)"}"#])
        }
        return .init(status: 204)
      case "attach":
        return .init(status: 200, lines: [#"{"type":"attached","req":"\#(req)","session":"\#(session)","kind":"terminal","location":"ms"}"#])
      case "detach":
        return .init(status: 200, lines: [#"{"type":"detached","req":"\#(req)","session":"\#(session)"}"#])
      case "start":
        return .init(status: 200, lines: [#"{"type":"started","req":"\#(req)","session":"s7","kind":"terminal","location":"ms","pid":77}"#])
      case "list":
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      default:
        return .init(status: 200, lines: [#"{"type":"error","req":"\#(req)","message":"no"}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    _ = await eventually { harness.status == .online }
    return harness
  }

  /// The terminal payloads the phone has sent, in order.
  private func inputs(_ fake: FakeHarness) -> [[String: Any]] {
    fake.seen.compactMap { seen in
      let (_, type, object) = FakeHarness.request(seen.body)
      return type == "input" ? object["payload"] as? [String: Any] : nil
    }
  }

  private func inputTypes(_ fake: FakeHarness) -> [String] {
    inputs(fake).compactMap { $0["type"] as? String }
  }

  private static func event(_ session: String, _ payload: String) -> String {
    #"{"type":"event","session":"\#(session)","payload":\#(payload)}"#
  }

  private static func output(_ session: String, _ bytes: String) -> String {
    event(session, #"{"type":"output","data":"\#(Data(bytes.utf8).base64EncodedString())"}"#)
  }

  private static func size(_ session: String, rows: Int, cols: Int, control: Bool) -> String {
    event(session, #"{"type":"size","rows":\#(rows),"cols":\#(cols),"control":\#(control)}"#)
  }

  // MARK: Watching

  @Test func aLateWatcherGetsTheSizeThenTheRedrawThenLiveOutput() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    #expect(await eventually { watch.isAttached })
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 40, cols: 120, control: false))!))
    harness.handle(.message(HarnessMessage(line: Self.output("s3", "\u{1B}c$ ls\r\n"))!))
    harness.handle(.message(HarnessMessage(line: Self.output("s3", "docs\r\n"))!))
    #expect(watch.size == .init(rows: 40, cols: 120))
    #expect(!watch.inControl)
    // The screen's emulator comes up after: what came first waits, then goes in order.
    var fed = Data()
    watch.output = { fed.append($0) }
    #expect(String(decoding: fed, as: UTF8.self) == "\u{1B}c$ ls\r\ndocs\r\n")
    #expect(watch.pending.isEmpty)
    harness.handle(.message(HarnessMessage(line: Self.output("s3", "$ "))!))
    #expect(String(decoding: fed, as: UTF8.self).hasSuffix("docs\r\n$ "))
    harness.suspend()
  }

  @Test func theRedrawComesDownTheStreamLikeAnyOutput() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    var fed = Data()
    watch.output = { fed.append($0) }
    #expect(await eventually { watch.isAttached })
    // A real harness sends the catch-up on the stream after it answers the attach.
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 24, cols: 80, control: false))!))
    harness.handle(.message(HarnessMessage(line: Self.output("s3", "\u{1B}cprompt$ "))!))
    #expect(fed.first == 0x1B)
    #expect(String(decoding: fed, as: UTF8.self) == "\u{1B}cprompt$ ")
    harness.suspend()
  }

  @Test func outputWaitingForTheScreenIsCapped() {
    let watch = HarnessTerminalWatch(session: "s1") { _, _ in }
    let chunk = String(repeating: "x", count: 1 << 20)
    for _ in 0..<6 {
      watch.receive(HarnessMessage(line: Self.output("s1", chunk))!)
    }
    #expect(watch.pending.reduce(0) { $0 + $1.count } <= HarnessTerminalWatch.pendingLimit)
    #expect(!watch.pending.isEmpty)
  }

  @Test func otherTerminalLinesAreSkipped() {
    let watch = HarnessTerminalWatch(session: "s1") { _, _ in }
    watch.receive(HarnessMessage(line: Self.event("s1", #"{"type":"bell"}"#))!)
    watch.receive(HarnessMessage(line: Self.event("s1", #"{"type":"output","data":"!!not base64"}"#))!)
    #expect(watch.pending.isEmpty)
    #expect(watch.size == nil)
  }

  // MARK: Typing

  @Test func keystrokesGoUpAsBase64Input() async throws {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    watch.type(Data("ls\r".utf8))
    watch.type(Data([0x1B, 0x5B, 0x41]))  // the up arrow
    watch.type(Data())
    #expect(await eventually { inputs(fake).count == 2 })
    let sent = inputs(fake)
    #expect(sent[0]["type"] as? String == "input")
    #expect(sent[0]["data"] as? String == "bHMN")
    #expect(Data(base64Encoded: sent[1]["data"] as? String ?? "") == Data([0x1B, 0x5B, 0x41]))
    let body = try #require(fake.seen.first { FakeHarness.request($0.body).type == "input" })
    #expect(FakeHarness.request(body.body).object["session"] as? String == "s3")
    #expect(body.query == "client=5")
    harness.suspend()
  }

  @Test func theFitIsSentWhenTheStartersSizeComesAfterIt() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    watch.viewFits(rows: 30, cols: 50)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(inputTypes(fake).isEmpty, "not in control yet")
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 24, cols: 80, control: true))!))
    #expect(await eventually { inputTypes(fake) == ["resize"] })
    harness.suspend()
  }

  @Test func withoutControlTheScreenDoesntResizeItButTakeControlFitsIt() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 50, cols: 160, control: false))!))
    watch.viewFits(rows: 30, cols: 50)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(inputTypes(fake).isEmpty, "only the controller resizes")
    watch.takeControl()
    #expect(await eventually { inputTypes(fake) == ["take-control"] })
    #expect(inputs(fake)[0]["rows"] as? Int == 30)
    #expect(inputs(fake)[0]["cols"] as? Int == 50)
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 30, cols: 50, control: true))!))
    #expect(watch.inControl)
    // The Mac takes it back: the phone stops following its screen.
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 45, cols: 140, control: false))!))
    #expect(!watch.inControl)
    #expect(watch.size == .init(rows: 45, cols: 140))
    watch.viewFits(rows: 31, cols: 50)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(inputTypes(fake) == ["take-control"])
    harness.suspend()
  }

  @Test func takeControlBeforeTheScreenHasMeasuredSendsNoSize() {
    var sent: [String] = []
    let watch = HarnessTerminalWatch(session: "s1") { payload, _ in sent.append(payload) }
    watch.takeControl()
    #expect(sent == [#"{"type":"take-control"}"#])
  }

  @Test func aSizeIsKeptWithinWhatTheHarnessTakes() {
    var sent: [String] = []
    let watch = HarnessTerminalWatch(session: "s1") { payload, _ in sent.append(payload) }
    watch.receive(HarnessMessage(line: Self.size("s1", rows: 24, cols: 80, control: true))!)
    watch.viewFits(rows: 2000, cols: 3)
    #expect(sent == [#"{"cols":3,"rows":1000,"type":"resize"}"#])
  }

  @Test func aRefusedResizeSaysWhy() async {
    let fake = FakeHarness()
    let harness = await online(fake) { payload in
      payload["type"] as? String == "resize" ? "only the controller may resize" : nil
    }
    let watch = harness.watchTerminal("s3")
    #expect(await eventually { watch.isAttached })
    harness.handle(.message(HarnessMessage(line: Self.size("s3", rows: 24, cols: 80, control: true))!))
    watch.viewFits(rows: 30, cols: 50)
    #expect(await eventually { watch.problem == "only the controller may resize" })
    harness.suspend()
  }

  // MARK: The exit

  @Test func theShellsExitCodeIsShown() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let watch = harness.watchTerminal("s3")
    #expect(watch.endedWords == nil)
    harness.handle(.message(HarnessMessage(line: #"{"type":"session-ended","session":"s3","reason":"exited","code":0}"#)!))
    #expect(watch.hasEnded)
    #expect(watch.endedWords == "The shell exited (code 0).")
    watch.type(Data("more\r".utf8))
    watch.takeControl()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(inputTypes(fake).isEmpty, "nothing goes to an ended terminal")
    harness.suspend()
  }

  @Test func aStoppedTerminalSaysSoAndKeepsALaterCode() {
    let watch = HarnessTerminalWatch(session: "s3") { _, _ in }
    watch.ended(nil)
    #expect(watch.endedWords == "The terminal ended.")
    watch.ended(HarnessExit(code: 129))
    #expect(watch.endedWords == "The shell exited (code 129).")
  }

  @Test func closingTheScreenDetachesAndTheListShowsWhoSizesIt() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    _ = harness.watchTerminal("s3")
    harness.unwatch("s3")
    #expect(harness.terminals.isEmpty)
    #expect(await eventually { fake.seen.contains { FakeHarness.request($0.body).type == "detach" } })
    #expect(!fake.seen.contains { FakeHarness.request($0.body).type == "stop" })
    let info = HarnessSessionInfo(session: "s3", kind: "terminal", location: "ms", watchers: 1)
    let mine = HarnessSessionSummary(cwd: "/Users/me/fx-agents/ms", rows: 40, cols: 120, controller: 5)
    #expect(HarnessRowText.terminalTitle(info, mine) == "ms")
    #expect(HarnessRowText.terminalTitle(info, nil) == "Terminal s3")
    #expect(HarnessRowText.terminalDetail(mine, me: harness.clientID) == "120×40 · sized by this phone")
    #expect(HarnessRowText.terminalDetail(mine, me: 9) == "120×40 · sized by another watcher")
    var free = mine
    free.controller = nil
    #expect(HarnessRowText.terminalDetail(free, me: 5) == "120×40 · no one sizes it")
    harness.suspend()
  }
}
