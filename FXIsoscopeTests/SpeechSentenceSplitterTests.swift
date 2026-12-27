import Testing

@testable import FXIsoscope

/// The car's answer, read aloud a whole sentence at a time as it streams in, with the
/// markdown taken out.
struct SpeechSentenceSplitterTests {
  /// Everything the splitter gives for these pieces, then the last sentence.
  func spoken(_ pieces: [String]) -> [String] {
    var splitter = SpeechSentenceSplitter()
    return pieces.flatMap { splitter.push($0) } + splitter.finish()
  }

  @Test func streamedTextComesOutAsWholeSentences() {
    var splitter = SpeechSentenceSplitter()
    #expect(splitter.push("The wea").isEmpty)
    #expect(splitter.push("ther is fine. It will") == ["The weather is fine."])
    #expect(splitter.push(" rain later! Take") == ["It will rain later!"])
    #expect(splitter.finish() == ["Take"])
  }

  @Test func aSentenceWaitsForTheSpaceAfterItsFullStop() {
    var splitter = SpeechSentenceSplitter()
    #expect(splitter.push("It costs 3.").isEmpty)
    #expect(splitter.push("5 dollars. Fine") == ["It costs 3.5 dollars."])
  }

  @Test func cumulativeTextGivesOnlyWhatIsNew() {
    var splitter = SpeechSentenceSplitter()
    #expect(splitter.feed(total: "One. Tw") == ["One."])
    #expect(splitter.feed(total: "One. Tw") == [])
    #expect(splitter.feed(total: "One. Two. Thr") == ["Two."])
    #expect(splitter.finish() == ["Thr"])
  }

  @Test func abbreviationsAndListNumbersEndNoSentence() {
    #expect(spoken(["Ask Dr. Smith, e.g. tomorrow. Then wait."]) == ["Ask Dr. Smith, e.g. tomorrow.", "Then wait."])
    #expect(spoken(["Steps:\n1. Open it.\n2. Close it.\n"]) == ["Steps:", "Open it.", "Close it."])
  }

  @Test func aNewlineEndsASentence() {
    #expect(spoken(["First line\nSecond line"]) == ["First line", "Second line"])
  }

  @Test func closingQuotesStayWithTheirSentence() {
    #expect(spoken(["He said \"go.\" Then left."]) == ["He said \"go.\"", "Then left."])
  }

  @Test func fencedCodeIsNotRead() {
    #expect(spoken(["Run this. ```swift\nlet x = 1.\n``` Then rest."]) == ["Run this.", "Then rest."])
  }

  @Test func aFenceSplitAcrossPiecesIsStillSkipped() {
    #expect(spoken(["Look. ``", "`\nprint(1). ", "Done.\n``", "` After."]) == ["Look.", "After."])
  }

  @Test func markdownIsTakenOut() {
    #expect(SpeechSentenceSplitter.plain("## **Big** news") == "Big news")
    #expect(SpeechSentenceSplitter.plain("- a `code` bit") == "a code bit")
    #expect(SpeechSentenceSplitter.plain("See [the docs](https://example.com/x) now") == "See the docs now")
    #expect(SpeechSentenceSplitter.plain("Go to https://example.com/a?b=1 today") == "Go to a link today")
    #expect(SpeechSentenceSplitter.plain("> quoted ~~old~~ text") == "quoted old text")
    #expect(SpeechSentenceSplitter.plain("snake_case stays, _this_ goes") == "snake_case stays, this goes")
  }

  @Test func tableBarsAndRulesAreNotRead() {
    let rows = spoken(["| a | b |\n|---|---|\n| 1 | 2 |\n"])
    #expect(rows.count == 2)
    #expect(rows.allSatisfy { !$0.contains("|") && !$0.contains("-") })
    #expect(rows[0].contains("a") && rows[1].contains("2"))
  }

  @Test func marksAloneAreNotSpoken() {
    #expect(spoken(["---\n***\n"]).isEmpty)
    #expect(spoken(["   "]).isEmpty)
  }

  @Test func finishGivesTheTailOnce() {
    var splitter = SpeechSentenceSplitter()
    _ = splitter.push("No full stop")
    #expect(splitter.finish() == ["No full stop"])
    #expect(splitter.finish().isEmpty)
  }
}
