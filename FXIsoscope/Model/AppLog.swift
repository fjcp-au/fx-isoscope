import FXLog
import Foundation
import MacroHarness

/// The app's log files (arch's `docs/2026-12-05-better-logging-design.md`, scki's `FXLog`):
/// one file a day in `Documents/logs/fx-isoscope/`, which the Files app shows (On My iPhone →
/// FXIsoscope → logs), so the user can share one; each line also goes to the system log.
///
/// - The level is info, or the `--log-level` launch argument (the Xcode scheme's, off by
///   default, sets debug); an unknown word logs at info and says so in an error line.
/// - At info: the app started, connected to a Mac and lost it (`ConnectionLog`), pushes received.
/// - Never a secret, a token or where the user is; contents only at debug or trace.
enum AppLog {
  static let program = "fx-isoscope"
  static let subsystem = "au.fjcp.fx-isoscope"

  /// The app's own start and its push lines.
  static let app = FXLog.Logger(category: "app")
  static let push = FXLog.Logger(category: "push")

  /// The info line for an approval click (backlog 110916, design 051041): `source` is `banner`
  /// (a notification's button) or `card` (the agent screen's buttons and keys), `verdict` what was
  /// asked, the ask's id (`-` when the gate has none) and the agent's session; never a secret.
  static func approvalAction(source: String, verdict: String, ask: String?, agent: String) -> String {
    "\(source) action \(verdict): ask \(ask ?? "-") agent \(agent)"
  }

  /// How a click ended: `sent`, or `refused: <reason>` when the harness refused it.
  static func approvalOutcome(ask: String?, verdict: String, refusal: String?) -> String {
    if let refusal { return "decide refused: ask \(ask ?? "-") \(verdict): \(refusal)" }
    return "decide sent: ask \(ask ?? "-") \(verdict)"
  }

  /// The debug line for the Agents list (backlog 111451): how many conversations each location
  /// has, and each id that comes more than once (with its count and the locations it is at), so
  /// a wrong list can be explained from the log. Locations and ids only; no contents.
  static func agentListCounts(_ conversations: [HarnessConversation]) -> String {
    var perLocation: [String: Int] = [:]
    var perID: [String: [String]] = [:]
    for conversation in conversations {
      perLocation[conversation.location, default: 0] += 1
      perID[conversation.id, default: []].append(conversation.location)
    }
    let locations = perLocation.sorted { $0.key < $1.key }
      .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    let repeated = perID.filter { $0.value.count > 1 }.sorted { $0.key < $1.key }
      .map { "\($0.key)x\($0.value.count)@\($0.value.sorted().joined(separator: ","))" }
    return "agents list: \(conversations.count) conversations in \(perLocation.count) locations"
      + (locations.isEmpty ? "" : " [\(locations)]")
      + (repeated.isEmpty ? "" : "; repeated ids: \(repeated.joined(separator: " "))")
  }

  /// The last agents-list line logged: the list is built on every redraw, so a line is
  /// written only when it changes.
  nonisolated(unsafe) private static var lastAgentList = ""

  /// Logs `agentListCounts` at debug, once per change.
  static func logAgentList(_ conversations: [HarnessConversation]) {
    let line = agentListCounts(conversations)
    guard line != lastAgentList else { return }
    lastAgentList = line
    app.debug(line)
  }

  /// The `--log-level` argument's word: `--log-level debug` or `--log-level=debug`; nil when absent.
  static func flagValue(_ arguments: [String]) -> String? {
    for (index, argument) in arguments.enumerated() {
      if argument == "--log-level" {
        return index + 1 < arguments.count ? arguments[index + 1] : ""
      }
      if argument.hasPrefix("--log-level=") {
        return String(argument.dropFirst("--log-level=".count))
      }
    }
    return nil
  }

  /// The level to log at, and the unknown word when the argument names no level (info then).
  static func level(_ arguments: [String]) -> (level: LogLevel, unknown: String?) {
    do {
      return (try LogLevel.resolve(flag: flagValue(arguments), config: nil), nil)
    } catch let error as UnknownLogLevel {
      return (.default, error.value)
    } catch {
      return (.default, nil)
    }
  }

  /// `Documents/logs/fx-isoscope/`.
  static func folder(documents: URL = URL.documentsDirectory) throws -> URL {
    try LogFolder.documents(program: program, documents: documents)
  }

  /// Starts the files; called first at launch. A folder that can't be named leaves the app
  /// unlogged rather than stopping it.
  static func start(arguments: [String] = ProcessInfo.processInfo.arguments) {
    let chosen = Self.level(arguments)
    guard let directory = try? Self.folder() else { return }
    _ = try? LogCenter.start(
      program: program, level: chosen.level, directory: directory, subsystem: subsystem)
    app.info("started \(AppVersion.current), logging at \(chosen.level.word)")
    if let unknown = chosen.unknown {
      app.error("unknown log level `\(unknown)`; logging at \(chosen.level.word)")
    }
  }
}
