import Foundation
import NanoChat
import Testing

@testable import FXIsoscope

/// A nanoagent's repo (`RepoFiles`): nothing outside the repo's folder is ever read or written,
/// whether by `..`, an absolute or home path, a symlinked file or folder, or git's own files.
struct RepoFilesTests {
  let base: URL
  let root: URL
  let outside: URL
  let files: RepoFiles

  init() throws {
    base = FileManager.default.temporaryDirectory
      .appendingPathComponent("fx-repo-files-\(UUID().uuidString)", isDirectory: true)
    root = base.appendingPathComponent("repo", isDirectory: true)
    outside = base.appendingPathComponent("outside", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
    try manager.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try manager.createDirectory(at: outside, withIntermediateDirectories: true)
    try "secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
    try "# Hello\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try "notes\n".write(to: root.appendingPathComponent("docs/notes.md"), atomically: true, encoding: .utf8)
    try "[core]\n".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
    // A link to a file outside, and a folder link outside.
    try manager.createSymbolicLink(
      at: root.appendingPathComponent("link.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
    try manager.createSymbolicLink(at: root.appendingPathComponent("out"), withDestinationURL: outside)
    files = RepoFiles(root: root)
  }

  func isOutside(_ body: () throws -> Void) -> Bool {
    do {
      try body()
      return false
    } catch let failure as RepoFiles.Failure {
      if case .outside = failure { return true }
      return false
    } catch {
      return false
    }
  }

  @Test func aListingIsInTheFindersOrder() throws {
    let folder = root.appendingPathComponent("order")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Build"), withIntermediateDirectories: true)
    for name in ["file10", "a", "file2", "c"] {
      try "x".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    #expect(try files.list("order") == "a\nBuild/\nc\nfile2\nfile10")
  }

  @Test func readsListsAndWritesInsideTheRepo() throws {
    #expect(try files.read("README.md") == "# Hello\n")
    #expect(try files.read("./docs//notes.md") == "notes\n")
    let listing = try files.list()
    #expect(listing.contains("README.md"))
    #expect(listing.contains("docs/"))
    #expect(listing.contains("link.txt@"))
    #expect(!listing.contains(".git"))
    #expect(try files.list("", recursive: true).contains("docs/notes.md"))
    try files.write("new/deep/file.md", content: "made")
    #expect(try files.read("new/deep/file.md") == "made")
    try files.edit("README.md", old: "Hello", new: "World")
    #expect(try files.read("README.md") == "# World\n")
    try files.delete("new/deep/file.md")
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("new/deep/file.md").path))
  }

  @Test func refusesParentComponents() {
    #expect(isOutside { _ = try files.read("../outside/secret.txt") })
    #expect(isOutside { _ = try files.read("docs/../../outside/secret.txt") })
    #expect(isOutside { try files.write("../escape.txt", content: "x") })
    #expect(isOutside { _ = try files.list("..") })
    #expect(isOutside { try files.delete("docs/..") })
    #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escape.txt").path))
  }

  @Test func refusesAbsoluteAndHomePaths() {
    let secret = outside.appendingPathComponent("secret.txt").path
    #expect(isOutside { _ = try files.read(secret) })
    #expect(isOutside { _ = try files.read("/etc/hosts") })
    #expect(isOutside { _ = try files.read("~/secret.txt") })
    #expect(isOutside { try files.write("/tmp/escape.txt", content: "x") })
    #expect(isOutside { _ = try files.read("README.md\0") })
  }

  @Test func refusesSymlinkedFilesAndFolders() {
    #expect(isOutside { _ = try files.read("link.txt") })
    #expect(isOutside { _ = try files.read("out/secret.txt") })
    #expect(isOutside { try files.write("out/planted.txt", content: "x") })
    #expect(isOutside { try files.write("link.txt", content: "overwritten") })
    #expect(isOutside { try files.edit("link.txt", old: "secret", new: "x") })
    #expect(isOutside { try files.delete("link.txt") })
    #expect(isOutside { _ = try files.list("out") })
    #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("planted.txt").path))
    #expect((try? String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8)) == "secret")
  }

  @Test func recursiveListingNeverFollowsAFolderLink() throws {
    let listing = try files.list("", recursive: true)
    #expect(listing.contains("out@"))
    #expect(!listing.contains("secret.txt"))
  }

  @Test func refusesGitsOwnFiles() {
    #expect(isOutside { _ = try files.read(".git/config") })
    #expect(isOutside { try files.write(".git/hooks/post-checkout", content: "x") })
    #expect(isOutside { _ = try files.list(".GIT") })
  }

  @Test func refusesTheRootItselfForWritesAndDeletes() {
    #expect(isOutside { try files.write("", content: "x") })
    #expect(isOutside { try files.delete(".") })
  }

  @Test func editNeedsExactlyOneMatch() throws {
    try files.write("twice.md", content: "a a")
    #expect(throws: RepoFiles.Failure.manyMatches("twice.md", 2)) { try files.edit("twice.md", old: "a", new: "b") }
    #expect(throws: RepoFiles.Failure.noMatch("twice.md")) { try files.edit("twice.md", old: "z", new: "b") }
  }

  @Test func instructionsLoadTheMicrospaceFiles() throws {
    try files.write(".microspace/AGENTS.md", content: "Be brief.")
    try files.write(".microspace/MEMORY.md", content: "- 2026-11-22: a fact")
    let system = MicrospaceInstructions.system(repo: "repo", files: files)
    #expect(system.contains("It's a MICA microspace"))
    #expect(system.contains("== .microspace/AGENTS.md ==\n\nBe brief."))
    #expect(system.contains("- 2026-11-22: a fact"))
    #expect(!system.contains("== AGENTS.md =="))
  }

  @Test func theSystemPromptNoLongerSaysTheDate() throws {
    // The date and time come with each message now (its `<turn-context>`, scki 6.31.0).
    #expect(!MicrospaceInstructions.system(repo: "repo", files: files).contains("Today is"))
    try files.write(".microspace/AGENTS.md", content: "Be brief.")
    let prompt = MicrospaceInstructions.system(repo: "repo", files: files)
    #expect(!prompt.contains("Today is"))
    // Nor any date (the memory line's example included), so the prompt is the same every day.
    #expect(prompt.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil)
    #expect(prompt.contains("MEMORY.md"), "the microspace part is there")
  }
}

/// A slow File Provider: an in-process presenter of one file that holds every coordinated read
/// of it for two seconds, as Working Copy's provider might. Each ask is noted first (`onAsk`).
final class SlowPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
  let presentedItemURL: URL?
  let presentedItemOperationQueue = OperationQueue()
  private let onAsk: @Sendable () -> Void

  init(_ url: URL, onAsk: @escaping @Sendable () -> Void) {
    presentedItemURL = url
    self.onAsk = onAsk
    super.init()
  }

  func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
    onAsk()
    Thread.sleep(forTimeInterval: 2)
    reader(nil)
  }
}

/// A nanoagent's file work runs off the main actor (214637): a slow provider never freezes the
/// app, and Stop cancels a read still waiting for one.
@MainActor
struct NanoFilesOffMainTests {
  let root: URL
  let readme: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("fx-repo-slow-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    readme = root.appendingPathComponent("README.md")
    try "# Hello\n".write(to: readme, atomically: true, encoding: .utf8)
  }

  @Test func aSlowProviderDoesNotBlockTheMainActor() async throws {
    let asked = Locked<Date?>(nil)
    let mainRan = Locked<Date?>(nil)
    let presenter = SlowPresenter(readme) {
      guard asked.withLock({ first in
        if first != nil { return false }
        first = Date()
        return true
      }) else { return }
      DispatchQueue.main.async { mainRan.withLock { $0 = Date() } }
    }
    NSFileCoordinator.addFilePresenter(presenter)
    defer { NSFileCoordinator.removeFilePresenter(presenter) }
    let tools = RepoTools(files: RepoFiles(root: root)) { _, _ in "Done." }
    let task = Task { @MainActor in await tools.run(NanoToolCall(id: "1", name: RepoTools.Name.readFile, input: ["path": "README.md"])) }
    let result = await task.value
    for _ in 0..<300 where mainRan.current == nil { try await Task.sleep(for: .milliseconds(10)) }
    let start = try #require(asked.current, "the presenter was asked")
    let ran = try #require(mainRan.current)
    #expect(ran.timeIntervalSince(start) < 1, "main ran \(ran.timeIntervalSince(start)) s after the provider was asked")
    #expect(result.text == "# Hello\n")
    #expect(!result.isError)
  }

  @Test func stopCancelsACoordinatedRead() async throws {
    let running = Locked<Task<(text: String, isError: Bool), Never>?>(nil)
    let cancelled = Locked<Date?>(nil)
    let presenter = SlowPresenter(readme) {
      cancelled.withLock { $0 = $0 ?? Date() }
      running.current?.cancel()
    }
    NSFileCoordinator.addFilePresenter(presenter)
    defer { NSFileCoordinator.removeFilePresenter(presenter) }
    let tools = RepoTools(files: RepoFiles(root: root)) { _, _ in "Done." }
    let task = Task { @MainActor in await tools.run(NanoToolCall(id: "1", name: RepoTools.Name.readFile, input: ["path": "README.md"])) }
    running.withLock { $0 = task }
    let result = await task.value
    let ended = Date()
    let start = try #require(cancelled.current, "the presenter was asked")
    #expect(ended.timeIntervalSince(start) < 1, "the read ended \(ended.timeIntervalSince(start)) s after Stop")
    #expect(result.isError)
    #expect(result.text.contains("cancelled"), "got: \(result.text)")
  }
}

/// Stands in for `UIApplication`'s state in the bridge's timeout tests: whether FXIsoscope is in
/// front, and how many times the wait has asked.
@MainActor
final class FrontProbe {
  var inFront = false
  private(set) var ticks = 0

  func check() -> Bool {
    ticks += 1
    return inFront
  }
}

/// Working Copy's x-callback URLs: built with every value percent-encoded, and its callbacks read.
struct WorkingCopyURLTests {
  @Test func buildsACommitWithEverythingEncoded() {
    let url = WorkingCopyURL.make(.commit, key: "k&y", repo: "my notes", message: "Fix a+b = c?", id: "ID1")
    let text = url.absoluteString
    #expect(text.hasPrefix("working-copy://x-callback-url/commit/?key=k%26y&repo=my%20notes&limit=999&message="))
    #expect(text.contains("message=Fix%20a%2Bb%20%3D%20c%3F&"))
    #expect(text.contains("x-success=fxisoscope%3A%2F%2Fx-callback-url%2Fwc-success%3Fid%3DID1"))
    #expect(text.contains("x-error=fxisoscope%3A%2F%2Fx-callback-url%2Fwc-error%3Fid%3DID1"))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(items.first { $0.name == "message" }?.value == "Fix a+b = c?")
    #expect(items.first { $0.name == "repo" }?.value == "my notes")
  }

  @Test func pullAndPushCarryNoMessage() {
    let pull = WorkingCopyURL.make(.pull, key: "k", repo: "r", id: "X").absoluteString
    #expect(pull.hasPrefix("working-copy://x-callback-url/pull/?key=k&repo=r&x-success="))
    #expect(!pull.contains("message="))
    #expect(WorkingCopyURL.make(.push, key: "k", repo: "r", id: "X").absoluteString.contains("/push/?"))
  }

  @Test func readsItsCallbacks() {
    let success = URL(string: "fxisoscope://x-callback-url/wc-success?id=ID1")!
    #expect(WorkingCopyURL.parse(success) == .init(id: "ID1", succeeded: true, errorMessage: nil))
    let failure = URL(string: "fxisoscope://x-callback-url/wc-error?id=ID2&errorMessage=No%20such%20repo")!
    #expect(WorkingCopyURL.parse(failure) == .init(id: "ID2", succeeded: false, errorMessage: "No such repo"))
    #expect(WorkingCopyURL.parse(URL(string: "fxisoscope://")!) == nil)
    #expect(WorkingCopyURL.parse(URL(string: "fxisoscope://x-callback-url/other?id=1")!) == nil)
  }

  @Test @MainActor func theBridgeResumesOnItsCallback() async {
    let bridge = WorkingCopyBridge()
    var opened: URL?
    bridge.open = { url in
      opened = url
      return true
    }
    async let result = bridge.run(.commit, key: "k", repo: "r", message: "m")
    for _ in 0..<100 where opened == nil { try? await Task.sleep(for: .milliseconds(10)) }
    let id = URLComponents(url: opened!, resolvingAgainstBaseURL: false)!.queryItems!
      .first { $0.name == "x-success" }!.value!.components(separatedBy: "id=").last!
    #expect(bridge.handle(URL(string: "fxisoscope://x-callback-url/wc-success?id=\(id)")!))
    #expect(await result == "Done.")
    #expect(!bridge.isWaiting)
  }

  @Test @MainActor func aStopBeforeTheOpenNeverOpensWorkingCopy() async {
    let bridge = WorkingCopyBridge()
    var opened: URL?
    bridge.open = { url in
      opened = url
      return true
    }
    let task = Task { @MainActor in await bridge.run(.push, key: "k", repo: "r") }
    task.cancel()
    #expect(await task.value == "Stopped.")
    for _ in 0..<10 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(opened == nil)
    #expect(!bridge.isWaiting)
  }

  @Test @MainActor func theTimeoutCountsOnlyTheTimeInFront() async {
    let bridge = WorkingCopyBridge()
    bridge.timeout = .milliseconds(50)
    bridge.tick = .milliseconds(10)
    let front = FrontProbe()
    bridge.isInFront = { front.check() }
    var opened: URL?
    bridge.open = { url in
      opened = url
      return true
    }
    async let result = bridge.run(.push, key: "k", repo: "r")
    // Away in Working Copy for many times the timeout: still waiting.
    var polls = 0
    while front.ticks < 20 && polls < 200 {
      try? await Task.sleep(for: .milliseconds(10))
      polls += 1
    }
    #expect(opened != nil)
    #expect(bridge.isWaiting)
    // Back in front with no callback: it gives up after the timeout's worth of ticks.
    front.inFront = true
    #expect(await result.hasPrefix("Error: Working Copy didn't call back in time."))
    #expect(!bridge.isWaiting)
  }

  @Test @MainActor func aCallbackOnTheWayBackBeatsTheTimeout() async {
    let bridge = WorkingCopyBridge()
    bridge.timeout = .milliseconds(50)
    bridge.tick = .milliseconds(10)
    let front = FrontProbe()
    bridge.isInFront = { front.check() }
    var opened: URL?
    bridge.open = { url in
      opened = url
      return true
    }
    async let result = bridge.run(.push, key: "k", repo: "r")
    var polls = 0
    while front.ticks < 10 && polls < 200 {
      try? await Task.sleep(for: .milliseconds(10))
      polls += 1
    }
    // Back in front: the real order is wake, a counted tick, then the callback.
    front.inFront = true
    let before = front.ticks
    polls = 0
    while front.ticks == before && polls < 200 {
      try? await Task.sleep(for: .milliseconds(1))
      polls += 1
    }
    #expect(bridge.isWaiting)
    let id = URLComponents(url: opened!, resolvingAgainstBaseURL: false)!.queryItems!
      .first { $0.name == "x-success" }!.value!.components(separatedBy: "id=").last!
    #expect(bridge.handle(URL(string: "fxisoscope://x-callback-url/wc-success?id=\(id)")!))
    #expect(await result == "Done.")
  }

  @Test @MainActor func theBridgeNeedsAKey() async {
    let result = await WorkingCopyBridge().run(.push, key: nil, repo: "r")
    #expect(result.hasPrefix("Error: no Working Copy key"))
  }

  // MARK: What a pull brought down, and a commit that waits (1.146.0)

  @Test func buildsALogAndAPullThenLogWhoseSuccessTakesTheResult() {
    let log = WorkingCopyURL.log(key: "k", repo: "my notes", limit: 1, id: "A")
    #expect(log.absoluteString.hasPrefix("working-copy://x-callback-url/log/?key=k&repo=my%20notes&limit=1&x-error="))
    let chain = WorkingCopyURL.pullThenLog(key: "k", repo: "r", limit: 20, id: "B")
    #expect(chain.absoluteString.hasPrefix("working-copy://x-callback-url/chain/?key=k&repo=r&x-error="))
    let items = URLComponents(url: chain, resolvingAgainstBaseURL: false)?.queryItems ?? []
    // x-error is shared (before the first command), so a failed pull calls back too;
    // x-success is the last command's, after it.
    #expect(items.map(\.name) == ["key", "repo", "x-error", "command", "command", "limit", "x-success"])
    #expect(items.filter { $0.name == "command" }.map(\.value) == ["pull", "log"])
    #expect(items.first { $0.name == "x-success" }?.value == "fxisoscope://x-callback-url/wc-success?id=B&result=")
    #expect(items.first { $0.name == "x-error" }?.value == "fxisoscope://x-callback-url/wc-error?id=B")
    // A commit's success takes no result, as before.
    #expect(!WorkingCopyURL.make(.commit, key: "k", repo: "r", id: "C").absoluteString.contains("result"))
  }

  @Test func readsAResultOnTheCallback() throws {
    let json = #"[{"summary":"Add notes","id":"abcdef1234567890","author":"F","parent":[]}]"#
    let url = try #require(
      URL(string: "fxisoscope://x-callback-url/wc-success?id=A&result=" + WorkingCopyURL.encode(json)))
    let callback = try #require(WorkingCopyURL.parse(url))
    #expect(callback.result == json)
    #expect(WorkingCopyLog.commits(callback.result) == [.init(id: "abcdef1234567890", summary: "Add notes")])
    #expect(WorkingCopyURL.parse(URL(string: "fxisoscope://x-callback-url/wc-success?id=A&result=")!)?.result == nil)
    #expect(WorkingCopyLog.commits("not json") == nil)
  }

  @Test func aPullSaysWhatCameDown() {
    let old = WorkingCopyLog.Commit(id: "1111111aaaa", summary: "Old")
    let mid = WorkingCopyLog.Commit(id: "2222222bbbb", summary: "Middle")
    let new = WorkingCopyLog.Commit(id: "3333333cccc", summary: "New")
    #expect(
      WorkingCopyLog.pullReport(before: old, after: [new, mid, old])
        == "Pulled 2 new commits:\n- 3333333 \"New\"\n- 2222222 \"Middle\"\nWas 1111111 \"Old\"; now 3333333 \"New\".")
    #expect(
      WorkingCopyLog.pullReport(before: old, after: [old])
        == "Already up to date: the latest commit is still 1111111 \"Old\".")
    #expect(WorkingCopyLog.pullReport(before: old, after: [new, mid]).hasPrefix("Pulled more than 2 new commits; the newest 2:"))
    #expect(WorkingCopyLog.pullReport(before: nil, after: [new]).hasPrefix("Pulled. The latest commit is now 3333333 \"New\""))
    #expect(WorkingCopyLog.pullReport(before: old, after: nil).contains("what came down isn't known (the latest commit before was 1111111"))
  }

  /// The x-success of the URL opened, with the result put on its end as Working Copy does.
  private func success(_ url: URL, result: String) -> URL {
    let success = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
      .first { $0.name == "x-success" }!.value!
    return URL(string: success + WorkingCopyURL.encode(result))!
  }

  @Test @MainActor func theBridgesPullLogsBeforeAndAfter() async {
    let bridge = WorkingCopyBridge()
    bridge.tick = .milliseconds(10)
    bridge.isInFront = { true }
    var opened: [URL] = []
    bridge.open = { url in
      opened.append(url)
      return true
    }
    async let result = bridge.run(.pull, key: "k", repo: "r")
    for _ in 0..<100 where opened.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(opened.first?.absoluteString.contains("/log/?") == true)
    bridge.handle(success(opened[0], result: #"[{"id":"1111111aaaa","summary":"Old"}]"#))
    for _ in 0..<100 where opened.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(opened.last?.absoluteString.contains("/chain/?") == true)
    bridge.handle(
      success(opened[1], result: #"[{"id":"3333333cccc","summary":"New"},{"id":"1111111aaaa","summary":"Old"}]"#))
    #expect(await result == "Pulled 1 new commit:\n- 3333333 \"New\"\nWas 1111111 \"Old\"; now 3333333 \"New\".")
    #expect(!bridge.isWaiting)
  }

  @Test @MainActor func aCommitWaitsWhenWorkingCopyCantBeOpened() async {
    let bridge = WorkingCopyBridge()
    bridge.open = { _ in false }
    let commit = await bridge.run(.commit, key: "k", repo: "r", message: "m")
    #expect(commit == WorkingCopyBridge.commitWaiting)
    #expect(commit.hasPrefix(WorkingCopyBridge.commitWaitingPrefix))
    #expect(await bridge.run(.push, key: "k", repo: "r") == WorkingCopyBridge.unopened)
    // A pull that can't open Working Copy stops at the first trip.
    #expect(await bridge.run(.pull, key: "k", repo: "r") == WorkingCopyBridge.unopened)
  }

  @Test @MainActor func aWaitingCommitIsAnErrorForTheModel() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("wc-\(UUID().uuidString)")
    let tools = RepoTools(files: RepoFiles(root: root)) { _, _ in WorkingCopyBridge.commitWaiting }
    let result = await tools.run(NanoToolCall(id: "1", name: "git-commit", input: ["message": "m"]))
    #expect(result.isError)
    #expect(result.text.contains("Tell the user"))
  }

  /// Phone agents isos-1 (112411): the tools take MICA's names, and edit-file MICA's
  /// `old_string` and `new_string`, so the Mac's instructions and skills name them right.
  @Test @MainActor func theToolsTakeMICAsNamesAndArguments() async throws {
    #expect(
      RepoTools.specs.map(\.name) == [
        "list-files", "read-file", "write-file", "edit-file", "delete-file", "git-commit", "git-pull", "git-push",
      ])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tools = RepoTools(files: RepoFiles(root: root)) { _, _ in "" }
    let wrote = await tools.run(NanoToolCall(id: "1", name: "write-file", input: ["path": "a.md", "content": "one two"]))
    #expect(!wrote.isError)
    let edited = await tools.run(
      NanoToolCall(id: "2", name: "edit-file", input: ["path": "a.md", "old_string": "two", "new_string": "three"]))
    #expect(!edited.isError)
    #expect(await tools.run(NanoToolCall(id: "3", name: "read-file", input: ["path": "a.md"])).text == "one three")
    let old = await tools.run(
      NanoToolCall(id: "4", name: "edit-file", input: ["path": "a.md", "old_text": "one", "new_text": "1"]))
    #expect(old.isError && old.text.contains("old_string and new_string"))
    #expect(await tools.run(NanoToolCall(id: "5", name: "read_file", input: ["path": "a.md"])).isError)
  }
}

/// The tool loop's replies (`NanoToolLoop`), and one round trip over a scripted transport.
@MainActor
struct NanoToolLoopTests {
  @Test func parsesAnAnthropicToolUse() throws {
    let body = """
      {"content":[{"type":"text","text":"Looking."},{"type":"tool_use","id":"tu1","name":"read-file","input":{"path":"AGENTS.md"}}],
      "stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":5}}
      """
    let reply = try NanoToolLoop.parse(body, kind: .anthropic)
    #expect(reply.text == "Looking.")
    #expect(reply.calls.count == 1)
    #expect(reply.calls.first?.name == "read-file")
    #expect(reply.calls.first?.input["path"] as? String == "AGENTS.md")
    #expect(reply.usage == NanoUsage(inputTokens: 10, outputTokens: 5))
  }

  @Test func parsesAnOpenAIToolCall() throws {
    let body = """
      {"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function",
      "function":{"name":"list-files","arguments":"{\\"path\\":\\"docs\\"}"}}]},"finish_reason":"tool_calls"}]}
      """
    let reply = try NanoToolLoop.parse(body, kind: .openAICompatible)
    #expect(reply.calls.first?.name == "list-files")
    #expect(reply.calls.first?.input["path"] as? String == "docs")
  }

  @Test func mapsErrors() {
    #expect(NanoToolLoop.error(status: 401, body: "{}") == .keyRefused)
    #expect(NanoToolLoop.error(status: 429, body: "{}") == .rateLimited(retryAfter: nil))
    #expect(
      NanoToolLoop.error(status: 400, body: #"{"error":{"message":"prompt is too long"}}"#) == .contextTooLong)
    #expect(
      NanoToolLoop.error(status: 500, body: #"{"error":{"message":"boom"}}"#) == .other(status: 500, message: "boom"))
  }

  @Test func runsAToolThenAnswers() async throws {
    let transport = ScriptedTransport(bodies: [
      #"{"content":[{"type":"tool_use","id":"t1","name":"read-file","input":{"path":"a.md"}}],"stop_reason":"tool_use"}"#,
      #"{"content":[{"type":"text","text":"It says hi."}],"stop_reason":"end_turn"}"#,
    ])
    let loop = NanoToolLoop(
      provider: NanoProvider(id: "p", name: "A", kind: .anthropic), model: "m", key: "k", transport: transport,
      system: "s", tools: RepoTools.specs)
    var ran: [String] = []
    let outcome = try await loop.run(
      history: [.user("What does a.md say?")],
      execute: { call in
        ran.append(call.name)
        return ("hi", false)
      }, progress: { _, _ in })
    #expect(ran == ["read-file"])
    #expect(outcome.text == "It says hi.")
    #expect(outcome.calls == ["read-file a.md"])
    #expect(outcome.stopReason == .endTurn)
    let second = try #require(await transport.requests.last)
    let json = try #require(try JSONSerialization.jsonObject(with: second.httpBody ?? Data()) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    #expect(messages.count == 3)
    let results = try #require(messages.last?["content"] as? [[String: Any]])
    #expect(results.first?["tool_use_id"] as? String == "t1")
    #expect(results.first?["content"] as? String == "hi")
    // The cache breakpoint is on the last block only (1.146.0).
    #expect((results.last?["cache_control"] as? [String: String]) == ["type": "ephemeral"])
    #expect(messages.first?["content"] as? String == "What does a.md say?")
  }

  @Test func theCacheBreakpointGoesOnTheLastBlockOfTheLastMessage() throws {
    let marked = NanoToolLoop.withCacheBreakpoint([
      ["role": "user", "content": "Hi"], ["role": "assistant", "content": "Hello"],
      ["role": "user", "content": [["type": "text", "text": "a"], ["type": "text", "text": "b"]]],
    ])
    #expect(marked[0]["content"] as? String == "Hi")
    let blocks = try #require(marked[2]["content"] as? [[String: Any]])
    #expect(blocks[0]["cache_control"] == nil)
    #expect((blocks[1]["cache_control"] as? [String: String]) == ["type": "ephemeral"])
    // A text content becomes one block to carry it.
    let text = NanoToolLoop.withCacheBreakpoint([["role": "user", "content": "Hi"]])
    let only = try #require(text[0]["content"] as? [[String: Any]])
    #expect(only.count == 1)
    #expect(only[0]["text"] as? String == "Hi")
    #expect((only[0]["cache_control"] as? [String: String]) == ["type": "ephemeral"])
    #expect(NanoToolLoop.withCacheBreakpoint([]).isEmpty)
  }

  @Test func readsTheCacheCountsAndAddsThemUp() throws {
    let anthropic = try NanoToolLoop.parse(
      #"{"content":[],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":900,"cache_creation_input_tokens":40}}"#,
      kind: .anthropic)
    #expect(anthropic.usage == NanoUsage(inputTokens: 10, outputTokens: 5, cacheReadTokens: 900, cacheWriteTokens: 40))
    let openAI = try NanoToolLoop.parse(
      #"{"choices":[{"message":{"content":"hi"},"finish_reason":"stop"}],"usage":{"prompt_tokens":100,"completion_tokens":7,"prompt_tokens_details":{"cached_tokens":64}}}"#,
      kind: .openAICompatible)
    #expect(openAI.usage == NanoUsage(inputTokens: 100, outputTokens: 7, cacheReadTokens: 64))
    #expect(
      NanoToolLoop.adding(anthropic.usage!, NanoUsage(inputTokens: 1, outputTokens: 2, cacheReadTokens: 100))
        == NanoUsage(inputTokens: 11, outputTokens: 7, cacheReadTokens: 1000, cacheWriteTokens: 40))
    #expect(NanoToolLoop.adding(NanoUsage(), NanoUsage(outputTokens: 3)) == NanoUsage(outputTokens: 3))
  }

  @Test func aMessagesContextGoesAfterItsTextForEitherKindOfProvider() throws {
    let message = NanoMessage.user("Hi", context: "[now: 2026-11-23 19:48:19+08:00 (Mon)]")
    let blocks = try #require(NanoToolLoop.content(message, kind: .anthropic) as? [[String: Any]])
    #expect(blocks.map { $0["type"] as? String } == ["text", "text"])
    #expect(blocks.map { $0["text"] as? String } == message.modelContent.blocks)
    #expect(NanoToolLoop.content(message, kind: .openAICompatible) as? String == message.modelContent.text)
    #expect(message.modelContent.text.hasSuffix("</turn-context>"))
    // With none, the text alone, as before.
    #expect(NanoToolLoop.content(.user("Hi"), kind: .anthropic) as? String == "Hi")
    #expect(NanoToolLoop.content(.user("Hi"), kind: .openAICompatible) as? String == "Hi")
  }

  @Test func aReplyCutOffAtMaxTokensRunsNoneOfItsCalls() async throws {
    let transport = ScriptedTransport(bodies: [
      #"{"content":[{"type":"tool_use","id":"t1","name":"write-file","input":{"path":"a.md"}}],"stop_reason":"max_tokens"}"#,
      #"{"content":[{"type":"text","text":"I'll write it in parts."}],"stop_reason":"end_turn"}"#,
    ])
    let loop = NanoToolLoop(
      provider: NanoProvider(id: "p", name: "A", kind: .anthropic), model: "m", key: "k", transport: transport,
      system: "s", tools: RepoTools.specs)
    var ran: [String] = []
    let outcome = try await loop.run(
      history: [.user("Write a.md")],
      execute: { call in
        ran.append(call.name)
        return ("written", false)
      }, progress: { _, _ in })
    #expect(ran.isEmpty)
    #expect(outcome.calls.isEmpty)
    #expect(outcome.text == "I'll write it in parts.")
    let second = try #require(await transport.requests.last)
    let json = try #require(try JSONSerialization.jsonObject(with: second.httpBody ?? Data()) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    let results = try #require(messages.last?["content"] as? [[String: Any]])
    #expect(results.first?["tool_use_id"] as? String == "t1")
    #expect(results.first?["content"] as? String == NanoToolLoop.cutOffCallResult)
    #expect(results.first?["is_error"] as? Bool == true)
  }

  @Test func theRecordKeepsTheOutcomeSoFarOnAnError() async throws {
    let transport = ScriptedTransport(bodies: [
      #"{"content":[{"type":"text","text":"Looking."},{"type":"tool_use","id":"t1","name":"read-file","input":{"path":"a.md"}}],"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":5}}"#,
      "not json",
    ])
    let loop = NanoToolLoop(
      provider: NanoProvider(id: "p", name: "A", kind: .anthropic), model: "m", key: "k", transport: transport,
      system: "s", tools: RepoTools.specs)
    let record = NanoToolLoop.Record()
    await #expect(throws: NanoError.self) {
      _ = try await loop.run(
        history: [.user("What does a.md say?")], record: record, execute: { _ in ("hi", false) },
        progress: { _, _ in })
    }
    #expect(record.outcome.text == "Looking.")
    #expect(record.outcome.calls == ["read-file a.md"])
    #expect(record.outcome.usage == NanoUsage(inputTokens: 10, outputTokens: 5))
  }
}

/// The question before a push (`PushConfirmation.guarded`): allow, cancel, stop, and no question for a commit.
@MainActor
struct PushConfirmationTests {
  /// Starts a guarded push and waits until its question is up.
  private func push(_ confirmation: PushConfirmation, ran: @escaping @MainActor () -> Void) async -> Task<String, Never> {
    let task = Task { @MainActor in
      await confirmation.guarded(.push, repo: "notes", message: nil) {
        ran()
        return "Done."
      }
    }
    for _ in 0..<100 where confirmation.question == nil { try? await Task.sleep(for: .milliseconds(5)) }
    return task
  }

  @Test func allowRunsThePush() async {
    let confirmation = PushConfirmation()
    var ran = false
    let task = await push(confirmation) { ran = true }
    #expect(confirmation.question?.repo == "notes")
    confirmation.answer(true)
    #expect(await task.value == "Done.")
    #expect(ran)
    #expect(confirmation.question == nil)
  }

  @Test func cancelDeclinesWithAnError() async {
    let confirmation = PushConfirmation()
    var ran = false
    let task = await push(confirmation) { ran = true }
    confirmation.answer(false)
    #expect(await task.value == PushConfirmation.declined)
    #expect(PushConfirmation.declined.hasPrefix("Error"))
    #expect(!ran)
  }

  @Test func aStopWhileAskedCountsAsCancel() async {
    let confirmation = PushConfirmation()
    var ran = false
    let task = await push(confirmation) { ran = true }
    #expect(confirmation.question != nil)
    task.cancel()
    #expect(await task.value == PushConfirmation.declined)
    #expect(!ran)
    #expect(confirmation.question == nil)
  }

  @Test func aCommitGoesAheadAndItsMessageShowsWithThePush() async {
    let confirmation = PushConfirmation()
    let committed = await confirmation.guarded(.commit, repo: "notes", message: "Add the list") { "Done." }
    #expect(committed == "Done.")
    #expect(confirmation.question == nil)
    let task = await push(confirmation) {}
    #expect(confirmation.question?.message == "Add the list")
    confirmation.answer(true)
    #expect(await task.value == "Done.")
  }

  @Test func aFailedCommitsMessageIsntShown() async {
    let confirmation = PushConfirmation()
    _ = await confirmation.guarded(.commit, repo: "notes", message: "Broken") { "Error from Working Copy: no" }
    #expect(confirmation.lastCommitMessage == nil)
  }
}

/// Answers each request with the next canned body.
actor ScriptedTransport: NanoTransport {
  var bodies: [String]
  var requests: [URLRequest] = []

  init(bodies: [String]) { self.bodies = bodies }

  func open(_ request: URLRequest) async throws -> NanoHTTPResponse {
    requests.append(request)
    let body = bodies.isEmpty ? "{}" : bodies.removeFirst()
    return NanoHTTPResponse(
      status: 200,
      lines: AsyncThrowingStream { continuation in
        continuation.yield(body)
        continuation.finish()
      })
  }
}
