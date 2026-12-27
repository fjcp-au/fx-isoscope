import Testing

@testable import FXIsoscope

/// The scope commands an agent's composer acts on itself (arch backlog 20261107022606):
/// which lines are one, and what each does. The screen's handling is a switch over these.
struct ScopeCommandTests {
  @Test func theTextSizeCommandTakesSmallerOrLarger() {
    #expect(ScopeCommand.parse("/view-text-size smaller") == .textSize(smaller: true))
    #expect(ScopeCommand.parse("  /View-Text-Size LARGER \n") == .textSize(smaller: false))
  }

  @Test func theTextSizeCommandTypedWrongSaysHow() {
    for line in ["/view-text-size", "/view-text-size bigger", "/view-text-size smaller now"] {
      guard case .usage = ScopeCommand.parse(line) else {
        Issue.record("\(line) should give its usage")
        continue
      }
    }
  }

  @Test func copyTranscriptStandsAlone() {
    #expect(ScopeCommand.parse("/copy-transcript") == .copyTranscript)
    guard case .usage = ScopeCommand.parse("/copy-transcript all") else {
      Issue.record("an argument should give the usage")
      return
    }
  }

  /// The rest of the family never reaches the agent either: the screen says where it's done.
  @Test func theRestOfTheFamilyIsDoneElsewhere() {
    for name in ScopeCommand.family.subtracting(["/view-text-size", "/copy-transcript"]) {
      #expect(ScopeCommand.parse(name + " x") == .elsewhere(name))
    }
    #expect(ScopeCommand.elsewhereNote("/view-home").hasPrefix("/view-home "))
  }

  /// Anything else goes to the agent as before: its own slash commands, words, a command
  /// inside a longer message.
  @Test func otherLinesAreNotScopeCommands() {
    for text in [
      "", "hello", "/stay-awake-on", "/view", "/view-text-sizes larger",
      "please /copy-transcript", "/copy-transcript\nand then this",
    ] {
      #expect(ScopeCommand.parse(text) == nil, "\(text)")
    }
  }

  /// One acted on empties the composer; a note leaves the line there to be fixed.
  @Test func onlyACommandActedOnTakesTheDraft() {
    #expect(ScopeCommand.textSize(smaller: true).acts)
    #expect(ScopeCommand.copyTranscript.acts)
    #expect(ScopeCommand.parse("/view-text-size bigger")?.acts == false)
    #expect(ScopeCommand.parse("/view-home")?.acts == false)
  }

  @Test func theTextSizeStepsByOneWithinItsRange() {
    #expect(ScopeCommand.nextTextSize(15, smaller: true) == 14)
    #expect(ScopeCommand.nextTextSize(15, smaller: false) == 16)
    #expect(ScopeCommand.nextTextSize(11, smaller: true) == 11)
    #expect(ScopeCommand.nextTextSize(22, smaller: false) == 22)
    #expect(ScopeCommand.nextTextSize(30, smaller: true) == 22)
  }
}
