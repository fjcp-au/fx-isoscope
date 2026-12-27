import Foundation

/// A scope command typed in an agent's composer (arch backlog 20261107022606): the app acts
/// on it itself, and it never reaches the agent, so no agent can run one. The family is the
/// suite's, shared with FXMacroscope; the phone acts on the ones its agent screen has a
/// place for, and says so for the rest.
enum ScopeCommand: Equatable, Sendable {
  /// `/view-text-size smaller` or `larger`: the transcript's text size, as Options › Smaller
  /// and Larger.
  case textSize(smaller: Bool)
  /// `/copy-transcript`: as Options › Copy Whole Transcript.
  case copyTranscript
  /// A scope command this screen doesn't act on (FXMacroscope's, or a row's on the phone).
  case elsewhere(String)
  /// One it acts on, typed wrong: what to type instead.
  case usage(String)

  /// Whether the screen acts on it (and the composer empties); a note leaves the text there.
  var acts: Bool {
    switch self {
    case .textSize, .copyTranscript: true
    case .elsewhere, .usage: false
    }
  }

  /// Every scope command, as the suite names them.
  static let family: Set<String> = [
    "/view-column", "/view-side", "/view-reveal", "/view-side-close", "/view-close",
    "/view-layout", "/view-transcript", "/view-wrap-on", "/view-wrap-off", "/view-text-size",
    "/view-window", "/view-home", "/view-remove", "/view-scratch",
    "/copy-transcript", "/copy-address", "/copy-command",
    "/file-open-with", "/file-show-in-finder", "/shell-open-terminal",
    "/macrospace-open-remote", "/favorite-on", "/favorite-off",
  ]

  /// The command `text` is, if it is one: a single line whose first word is in the family
  /// (any case). Nil sends the text to the agent as before.
  static func parse(_ text: String) -> ScopeCommand? {
    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard line.hasPrefix("/"), !line.contains(where: \.isNewline) else { return nil }
    let words = line.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
    guard let name = words.first, family.contains(name) else { return nil }
    let arguments = Array(words.dropFirst())
    switch name {
    case "/view-text-size":
      switch arguments {
      case ["smaller"]: return .textSize(smaller: true)
      case ["larger"]: return .textSize(smaller: false)
      default: return .usage("Type /view-text-size smaller or /view-text-size larger.")
      }
    case "/copy-transcript":
      return arguments.isEmpty ? .copyTranscript : .usage("Type /copy-transcript on its own.")
    default:
      return .elsewhere(name)
    }
  }

  /// What the screen says for a command it doesn't act on.
  static func elsewhereNote(_ name: String) -> String {
    "\(name) isn't done from the phone's composer. Here it takes /view-text-size and /copy-transcript."
  }

  /// The transcript's text sizes, in points.
  static let textSizes: ClosedRange<Double> = 11...22

  /// The text size one step from `size`, kept within `textSizes`.
  static func nextTextSize(_ size: Double, smaller: Bool) -> Double {
    min(textSizes.upperBound, max(textSizes.lowerBound, size + (smaller ? -1 : 1)))
  }
}
