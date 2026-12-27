import Foundation
import UIKit

/// Working Copy's git commands, by its x-callback-url scheme (workingcopy.app/url-schemes):
/// FXIsoscope opens `working-copy://x-callback-url/<command>/?key=…&repo=…&x-success=…&x-error=…`,
/// Working Copy does the git and opens FXIsoscope again on one of the two callbacks.
enum WorkingCopyCommand: String, CaseIterable, Sendable {
  case commit, pull, push
}

enum WorkingCopyURL {
  static let scheme = "working-copy"
  /// The callback's host and paths in FXIsoscope's own scheme.
  static let callbackHost = "x-callback-url"
  static let successPath = "/wc-success"
  static let errorPath = "/wc-error"
  /// The Keychain id of Working Copy's URL key (beside the providers' keys).
  static let keyID = "workingcopy.key"

  /// Unreserved characters only: everything else is percent-encoded (a space as `%20`, `&`,
  /// `=`, `+`, `/` and `?` too), so a commit message can't break the query.
  static let allowed = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  static func encode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
  }

  /// The callback FXIsoscope is opened with, for the request `id`. A success that brings a
  /// result (a `log`'s JSON) ends in `&result=`: Working Copy appends the result to it.
  static func callback(success: Bool, id: String, result: Bool = false) -> String {
    "fxisoscope://\(callbackHost)\(success ? successPath : errorPath)?id=\(encode(id))"
      + (success && result ? "&result=" : "")
  }

  /// The newest `limit` commits of `repo` (Working Copy's `log`), as JSON on the callback.
  static func log(key: String, repo: String, limit: Int, id: String) -> URL {
    url("log", shared: [("key", key), ("repo", repo), ("limit", String(limit))], id: id)
  }

  /// A pull, then the newest `limit` commits (Working Copy's `chain`: the parameters before the
  /// first `command` are shared, so `x-error` goes there to cover the pull too; `x-success` is
  /// the last command's, as only it calls back), in one trip.
  static func pullThenLog(key: String, repo: String, limit: Int, id: String) -> URL {
    url(
      "chain",
      shared: [("key", key), ("repo", repo)],
      commands: [("command", "pull"), ("command", "log"), ("limit", String(limit))],
      id: id)
  }

  /// `shared`, then `x-error`, then `commands`, then `x-success` (with the result).
  private static func url(
    _ command: String, shared: [(String, String)], commands: [(String, String)] = [], id: String
  ) -> URL {
    var query = shared
    query.append(("x-error", callback(success: false, id: id)))
    query += commands
    query.append(("x-success", callback(success: true, id: id, result: true)))
    let text = query.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
    return URL(string: "\(scheme)://x-callback-url/\(command)/?\(text)")!
  }

  /// The URL that asks Working Copy to run `command` on `repo` (its name as Working Copy lists it).
  /// A commit takes every changed file (`limit=999`) with the message.
  static func make(
    _ command: WorkingCopyCommand, key: String, repo: String, message: String? = nil, id: String
  ) -> URL {
    var query: [(String, String)] = [("key", key), ("repo", repo)]
    if command == .commit {
      query.append(("limit", "999"))
      query.append(("message", message ?? "Changes from FXIsoscope"))
    }
    query.append(("x-success", callback(success: true, id: id)))
    query.append(("x-error", callback(success: false, id: id)))
    let text = query.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
    return URL(string: "\(scheme)://x-callback-url/\(command.rawValue)/?\(text)")!
  }

  /// What a callback URL says: the request's id, whether it worked, and Working Copy's error message.
  struct Callback: Equatable {
    var id: String
    var succeeded: Bool
    var errorMessage: String?
    /// What a command that returns something (`log`) sent back.
    var result: String? = nil
  }

  /// A Working Copy callback, or nil for any other URL.
  static func parse(_ url: URL) -> Callback? {
    guard url.scheme == "fxisoscope", url.host == callbackHost,
      url.path == successPath || url.path == errorPath,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let id = items.first(where: { $0.name == "id" })?.value
    else { return nil }
    let message = items.first(where: { $0.name == "errorMessage" })?.value
    let result = items.first(where: { $0.name == "result" })?.value.flatMap { $0.isEmpty ? nil : $0 }
    return Callback(id: id, succeeded: url.path == successPath, errorMessage: message, result: result)
  }
}

/// Working Copy's `log` and what a pull brought down, in words for the agent.
enum WorkingCopyLog {
  /// One commit as `log` lists it (it sends more: author, timestamp, parents).
  struct Commit: Decodable, Equatable {
    var id: String
    var summary: String

    /// `abc1234 "summary"`.
    var shown: String { "\(id.prefix(7)) \"\(summary)\"" }
  }

  /// How many commits the log after a pull asks for: the new ones are those above the old head.
  static let limit = 20

  /// The commits in a `log` result, newest first; nil when there is none, or it isn't the JSON.
  static func commits(_ result: String?) -> [Commit]? {
    guard let data = result?.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode([Commit].self, from: data)
  }

  /// What the pull brought down: the new commits, and the latest commit before and after.
  /// `before` is nil when the first log didn't come; `after` when the log after the pull didn't.
  static func pullReport(before: Commit?, after: [Commit]?) -> String {
    guard let after, let latest = after.first else {
      return "Pulled, but Working Copy sent no log, so what came down isn't known"
        + (before.map { " (the latest commit before was \($0.shown))" } ?? "") + "."
    }
    guard let before else {
      return "Pulled. The latest commit is now \(latest.shown); what it was before isn't known."
    }
    if latest.id == before.id {
      return "Already up to date: the latest commit is still \(before.shown)."
    }
    let index = after.firstIndex { $0.id == before.id }
    let new = after.prefix(upTo: index ?? after.endIndex)
    let list = new.map { "- \($0.shown)" }.joined(separator: "\n")
    let head =
      index == nil
      ? "Pulled more than \(after.count) new commits; the newest \(after.count):"
      : "Pulled \(new.count) new commit\(new.count == 1 ? "" : "s"):"
    return "\(head)\n\(list)\nWas \(before.shown); now \(latest.shown)."
  }
}

/// Runs a Working Copy command and waits for its callback: the bridge between the nanoagent's
/// tool loop and the app's `onOpenURL`. One request at a time is the usual case, but each has
/// its own id.
@MainActor
final class WorkingCopyBridge {
  static let shared = WorkingCopyBridge()

  /// How long to wait for Working Copy to call back (it shows key errors itself, and then never does),
  /// counting only the time FXIsoscope is in front: the time spent in Working Copy (a sign-in, a slow
  /// push) never counts, so coming back after a long while there never beats the callback. Kept at
  /// 120 s: on the iPad (Split View, Slide Over, Stage Manager) FXIsoscope stays active beside
  /// Working Copy, so there all of Working Copy's time counts.
  var timeout: Duration = .seconds(120)
  /// How often the wait checks whether FXIsoscope is in front; a slice that spans a suspension counts
  /// at most once, so the callback that arrives on the way back is always heard first.
  var tick: Duration = .seconds(1)
  /// Whether FXIsoscope is in front (active), so the timeout counts.
  var isInFront: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
  /// Opens a URL; false when it couldn't (no Working Copy, or FXIsoscope not in front).
  var open: @MainActor (URL) async -> Bool = { url in await UIApplication.shared.open(url) }

  /// What came back for one request: success (with a result, for `log`), or the words of what
  /// went wrong (a Stop, the open failing, the timeout, Working Copy's error).
  enum Reply: Equatable {
    case done(result: String?)
    case failed(String)
  }

  /// Opening Working Copy failed.
  static let unopened = "Error: Working Copy couldn't be opened (is it installed, and FXIsoscope on screen?)."
  /// The start of what a commit gets when Working Copy can't be opened: the commit waits.
  static let commitWaitingPrefix = "Error: not committed yet"
  /// What a commit gets when Working Copy can't be opened: the edits stay, and go in with the
  /// next commit (Working Copy commits every changed file).
  static let commitWaiting =
    commitWaitingPrefix
    + ": Working Copy couldn't be opened (is it installed, and FXIsoscope on screen?). The commit waits: the edits stay in the files and go in with the next git-commit, so nothing is lost. Tell the user the commit is waiting."
  static let stopped = "Stopped."

  private var pending: [String: CheckedContinuation<Reply, Never>] = [:]

  /// Whether any request is out (each conversation keeps its own flag for its background time).
  var isWaiting: Bool { !pending.isEmpty }

  /// Runs the command; the result is the words for the agent: done (for a pull, what came
  /// down), or what went wrong. A commit Working Copy can't be opened for waits (`commitWaiting`).
  func run(_ command: WorkingCopyCommand, key: String?, repo: String, message: String? = nil) async -> String {
    guard let key, !key.isEmpty else {
      return "Error: no Working Copy key is set. The user adds it in FXIsoscope's Settings, under Agents on This iPhone (Working Copy: Settings → App Integrations → URL Key)."
    }
    if command == .pull { return await pull(key: key, repo: repo) }
    let reply = await request(unopened: command == .commit ? Self.commitWaiting : Self.unopened) { id in
      WorkingCopyURL.make(command, key: key, repo: repo, message: message, id: id)
    }
    switch reply {
    case .done: return "Done."
    case .failed(let text): return text
    }
  }

  /// A pull that says what came down: the latest commit first (`log`), then the pull and the
  /// log after it (`chain`), two trips to Working Copy. A first log Working Copy refuses doesn't
  /// stop the pull; the report then says what isn't known.
  private func pull(key: String, repo: String) async -> String {
    var before: WorkingCopyLog.Commit?
    switch await request(unopened: Self.unopened, { WorkingCopyURL.log(key: key, repo: repo, limit: 1, id: $0) }) {
    case .done(let result):
      before = WorkingCopyLog.commits(result)?.first
    case .failed(let text):
      guard text.hasPrefix(Self.fromWorkingCopy) else { return text }
    }
    await waitUntilInFront()
    switch await request(
      unopened: Self.unopened, { WorkingCopyURL.pullThenLog(key: key, repo: repo, limit: WorkingCopyLog.limit, id: $0) })
    {
    case .done(let result):
      return WorkingCopyLog.pullReport(before: before, after: WorkingCopyLog.commits(result))
    case .failed(let text):
      return text
    }
  }

  private static let fromWorkingCopy = "Error from Working Copy: "

  /// Opens the URL made for a fresh request id and waits for its callback (or a Stop, or the
  /// timeout); `unopened` is the words when Working Copy can't be opened.
  private func request(unopened: String, _ make: (String) -> URL) async -> Reply {
    let id = UUID().uuidString
    let url = make(id)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Reply, Never>) in
        guard !Task.isCancelled else {
          continuation.resume(returning: .failed(Self.stopped))
          return
        }
        pending[id] = continuation
        // Unstructured on purpose: a Stop doesn't cancel it, so the wait's `try?` sleeps never return
        // early (a cancelled child would spin); the wait ends through `pending[id]` going nil instead.
        Task { @MainActor in
          // Stopped before this ran (onCancel resumed it): Working Copy is never opened.
          guard self.pending[id] != nil else { return }
          guard await self.open(url) else {
            self.resume(id, with: .failed(unopened))
            return
          }
          guard await self.waitInFront(for: id) else { return }
          self.resume(
            id,
            with: .failed(
              "Error: Working Copy didn't call back in time. Check Working Copy: it may have shown an error (a wrong key, or a repo named differently)."))
        }
      }
    } onCancel: {
      Task { @MainActor in self.resume(id, with: .failed(Self.stopped)) }
    }
  }

  /// Handles a callback URL: true when it was one of Working Copy's (expected or not).
  @discardableResult
  func handle(_ url: URL) -> Bool {
    guard let callback = WorkingCopyURL.parse(url) else { return false }
    if callback.succeeded {
      resume(callback.id, with: .done(result: callback.result))
    } else {
      resume(callback.id, with: .failed(Self.fromWorkingCopy + (callback.errorMessage ?? "(no message)")))
    }
    return true
  }

  /// Between a pull's two trips: the callback has just brought FXIsoscope back, but iOS opens
  /// another app only from the front, so wait (a few ticks at most) until it is there.
  private func waitUntilInFront() async {
    for _ in 0..<5 where !isInFront() {
      try? await Task.sleep(for: tick)
    }
  }

  /// Waits until `timeout` of in-front time has passed: true when the request is still out then,
  /// false when it was answered (or stopped) first.
  private func waitInFront(for id: String) async -> Bool {
    var counted: Duration = .zero
    while pending[id] != nil {
      if counted >= timeout { return true }
      try? await Task.sleep(for: tick)
      if isInFront() { counted += tick }
    }
    return false
  }

  private func resume(_ id: String, with reply: Reply) {
    pending.removeValue(forKey: id)?.resume(returning: reply)
  }
}
