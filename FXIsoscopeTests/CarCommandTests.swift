import Foundation
import Testing

@testable import FXIsoscope

/// What a spoken turn in the car means: the note, scratch and stop commands, and everything
/// else going to the model as heard.
struct CarCommandTests {
  @Test(arguments: [
    ("Note that the meeting moved to 3", "the meeting moved to 3"),
    ("note that the meeting moved to 3.", "the meeting moved to 3."),
    ("NOTE THAT Sam is away", "Sam is away"),
    ("Make a note that I parked on level two", "I parked on level two"),
    ("make a note to call Sam", "to call Sam"),
    ("Take a note: buy milk", "buy milk"),
    ("take a note, buy milk", "buy milk"),
    ("Remember that Sam is away", "Sam is away"),
    ("remember to call Sam", "call Sam"),
    ("please note that the gate code is 4471", "the gate code is 4471"),
    ("  note that   spaced out  ", "spaced out"),
  ])
  func aNoteIsTheRestAfterItsOpener(said: String, text: String) {
    #expect(CarCommand.parse(said) == .note(text))
  }

  @Test(arguments: [
    "I want you to note that Paris is big",
    "do you remember when we met?",
    "remember when we met",
    "remembering to call Sam is hard",
    "note thatcher was a prime minister",
    "notes that I made",
    "make a notebook",
    "note that",
    "make a note",
    "make a note that",
    "remember to",
    "what should I note that for",
  ])
  func nearMissesAreQuestions(said: String) {
    #expect(CarCommand.parse(said) == .ask(said))
  }

  @Test(arguments: [
    "scratch that", "Scratch that.", "scratch that note", "Delete that note", "remove that note!",
    "forget that note",
  ])
  func scratchThatTakesBackTheNote(said: String) {
    #expect(CarCommand.parse(said) == .scratchNote)
  }

  @Test(arguments: ["scratch that idea", "scratch that, I mean the other one", "delete the note"])
  func scratchInsideASentenceIsAQuestion(said: String) {
    #expect(CarCommand.parse(said) == .ask(said))
  }

  @Test(arguments: ["stop", "Stop.", "STOP!", "stop talking"])
  func stopAloneIsACommand(said: String) {
    #expect(CarCommand.parse(said) == .stop)
  }

  @Test(arguments: ["stop the car", "don't stop", "bus stop times", "stop and think about it"])
  func stopInsideASentenceIsAQuestion(said: String) {
    #expect(CarCommand.parse(said) == .ask(said))
  }

  @Test func anythingElseIsAskedAsHeardWithTheEdgesTrimmed() {
    #expect(CarCommand.parse("  what is the capital of Peru?  ") == .ask("what is the capital of Peru?"))
    #expect(CarCommand.parse("") == .ask(""))
  }
}
