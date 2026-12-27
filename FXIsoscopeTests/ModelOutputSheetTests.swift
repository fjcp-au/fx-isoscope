import Foundation
import MicroProtocol
import Testing

@testable import FXIsoscope

/// The Model Output sheet (item 094510): what it draws is the transcript's `ModelOutput.text`.
@MainActor
struct ModelOutputSheetTests {
  private func transcript() -> MicaTranscript {
    let transcript = MicaTranscript()
    transcript.started()
    var clock = 100.0
    transcript.streamClock = {
      clock += MicaTranscript.streamRedrawInterval + 0.05
      return clock
    }
    return transcript
  }

  private func drawn(_ output: ModelOutput?) -> String {
    String(ModelOutputSheet.attributed(output ?? ModelOutput(), size: 12).characters)
  }

  @Test func theSheetDrawsTheTurnsTextInOrderWithAToolLine() {
    let t = transcript()
    t.apply(.message(.thinkingDelta(text: "Let me see.")))
    t.apply(.message(.toolBanner(name: "run-shell", args: "", attention: .plain)))
    t.apply(.message(.answerDelta(text: "Done.")))
    t.apply(.message(.thinkingDelta(text: " More.")))
    let output = t.modelOutput
    #expect(output?.text == "Let me see.\n→ run-shell\nDone. More.")
    #expect(drawn(output) == output?.text)
  }

  @Test func theSheetDrawsTheCutNoteLikeTheTranscript() {
    let t = transcript()
    t.apply(.message(.thinkingDelta(text: String(repeating: "x", count: ModelOutput.capBytes + 10))))
    t.apply(.message(.toolBanner(name: "edit-file", args: "", attention: .plain)))
    let output = t.modelOutput
    #expect(output?.cut == true)
    #expect(output?.text.hasPrefix(ModelOutput.cutNote + "\n") == true)
    #expect(drawn(output) == output?.text)
  }

  @Test func noOutputDrawsNothing() {
    #expect(drawn(nil) == "")
  }
}
