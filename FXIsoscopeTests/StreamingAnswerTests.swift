import Testing

@testable import FXIsoscope

struct StreamingAnswerTests {
  /// 231937: the lines already ended are drawn apart from the newest, which alone grows.
  @Test func splitsAtTheLastNewline() {
    #expect(StreamingAnswer.split("one line").settled == nil)
    #expect(StreamingAnswer.split("one line").tail == "one line")
    let two = StreamingAnswer.split("first\nsecond, growing")
    #expect(two.settled == "first")
    #expect(two.tail == "second, growing")
    let ended = StreamingAnswer.split("first\nsecond\n")
    #expect(ended.settled == "first\nsecond")
    #expect(ended.tail == "")
    #expect(StreamingAnswer.split("\nfoo").settled == "")
  }

  @Test func thePartsJoinToTheText() {
    for text in ["a\n\nb\nc d", "x\n", "\nfoo", "plain"] {
      let parts = StreamingAnswer.split(text)
      let joined = parts.settled.map { $0 + "\n" + parts.tail } ?? parts.tail
      #expect(joined == text)
    }
  }
}
