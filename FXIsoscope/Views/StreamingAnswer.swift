import MacsSharedSwiftUI
import MacsSharedCore
import SwiftUI

/// The reply as it streams in (MicroProtocol's `MicaTranscript.streamingText`, the
/// harness path's `answer-delta` runs, FXMacroscope v1.30.31): plain text as it grows,
/// cheap to lay out on every redraw, until its `answer` lands and replaces it with the
/// rendered row.
struct StreamingAnswer: View {
  let text: String
  /// The transcript's body size, from the environment's shared style (scopekit 6.3.0).
  @Environment(\.transcriptStyle) private var style

  var body: some View {
    // The lines already ended are their own `Text`, unchanged while the newest line grows,
    // so a chunk lays out the last line only (item 231937).
    let parts = Self.split(text)
    VStack(alignment: .leading, spacing: 0) {
      // An empty `Text` has no height, so a blank first line is a space.
      if let settled = parts.settled { Text(settled.isEmpty ? " " : settled).font(style.body) }
      if parts.settled == nil || !parts.tail.isEmpty { Text(parts.tail).font(style.body) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("streaming-answer")
  }

  /// The text before its last newline (nil with no newline) and the text after it. The
  /// newline itself is left out: a `Text` ending in one lays out an empty last line.
  nonisolated static func split(_ text: String) -> (settled: String?, tail: String) {
    guard let newline = text.lastIndex(of: "\n") else { return (nil, text) }
    return (String(text[..<newline]), String(text[text.index(after: newline)...]))
  }

  /// "≈ 42 tok/s", the Mac's words: an estimate from the characters streamed, so marked
  /// as one.
  nonisolated static func rateLabel(_ rate: Double) -> String {
    "≈ \(Int(rate.rounded())) tok/s"
  }
}
