import MacsSharedCore
import MicroProtocol
import SwiftUI

/// What the model is sending back this turn (arch design
/// `2026-12-10-074312-working-indicator-shows-model-stream-design.md`), in a sheet from a tap
/// on the work line or Options' Show Model Output, as the Details screen shows a call's output.
/// It follows `MicaTranscript.modelOutput` live; read-only and selectable.
///
/// - **Its parts:** a heading line (`Model — thinking`, `answering`, …), then the turn's text in
///   order: thinking in the secondary colour, the reply in the primary colour, and a dimmed
///   `→ tool-name` line where each tool call came.
/// - **Following:** it stays at the end as text arrives, until scrolled up.
struct ModelOutputSheet: View {
  let transcript: MicaTranscript?
  let style: TranscriptStyle
  @Environment(\.dismiss) private var dismiss

  /// What the sheet says with no output yet.
  static let emptyWords = "No model output yet"

  var body: some View {
    NavigationStack {
      Group {
        if let output = transcript?.modelOutput, !output.isEmpty {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Text(output.state.heading)
                .font(.system(size: style.secondarySize, design: .monospaced).weight(.semibold))
                .accessibilityIdentifier("model-output.heading")
              Self.body(output, size: style.secondarySize)
                .accessibilityIdentifier("model-output.text")
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
          }
          .defaultScrollAnchor(.bottom)
        } else {
          ContentUnavailableView(
            Self.emptyWords, systemImage: "ellipsis.bubble",
            description: Text("The model's thinking and reply show here while it works."))
        }
      }
      .navigationTitle("Model Output")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
      }
    }
  }

  /// The turn's text, one `Text`: thinking secondary, reply primary, a tool as a dimmed
  /// `→ name` line; the cut note first when the cap cut the start off.
  static func body(_ output: ModelOutput, size: CGFloat) -> Text {
    Text(attributed(output, size: size))
  }

  /// The same, as attributed text: its characters equal `ModelOutput.text` (a test holds it).
  static func attributed(_ output: ModelOutput, size: CGFloat) -> AttributedString {
    let font = Font.system(size: size, design: .monospaced)
    var result = AttributedString()
    func add(_ text: String, _ color: Color) {
      var piece = AttributedString(text)
      piece.font = font
      piece.foregroundColor = color
      result.append(piece)
    }
    let dim = Color(uiColor: .tertiaryLabel)
    if output.cut { add(ModelOutput.cutNote + "\n", dim) }
    var atLineStart = true
    for part in output.parts {
      switch part.kind {
      case .thinking:
        add(part.text, .secondary)
        atLineStart = part.text.hasSuffix("\n")
      case .reply:
        add(part.text, .primary)
        atLineStart = part.text.hasSuffix("\n")
      case .tool:
        let lead = atLineStart ? "" : "\n"
        add(lead + "→ " + part.text + "\n", dim)
        atLineStart = true
      }
    }
    return result
  }
}
