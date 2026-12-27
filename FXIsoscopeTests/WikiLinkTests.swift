import MacsShared
import MicroProtocol
import Testing

@testable import FXIsoscope

/// A `[[wiki link]]` tapped in a viewer's document: the viewer process says which file
/// ends as written, and the link opens it, or shows why not.
@MainActor
struct WikiLinkTests {
  private func outcome(_ answer: WikiAnswer, anonymous: Bool = false) -> ViewerLink.WikiOutcome {
    ViewerLink.target(
      wiki: answer, file: "z/AAA.md", document: "docs/notes.md", microspace: "scopes/fx-isoscope",
      anonymous: anonymous)
  }

  @Test func aFoundFileOpensFromTheMicrospaceRoot() {
    #expect(
      outcome(.file("x/y/z/AAA.md"))
        == .open(.file(location: ".", path: "scopes/fx-isoscope/x/y/z/AAA.md")))
  }

  @Test func aFoundFileInAWindowWithNoMacrospaceOpensInTheMicrospace() {
    #expect(
      outcome(.file("x/y/z/AAA.md"), anonymous: true)
        == .open(.file(location: "scopes/fx-isoscope", path: "x/y/z/AAA.md")))
  }

  @Test func noFileAndSeveralFilesShowTheirSentence() {
    #expect(
      outcome(.missing) == .problem(WikiAnswer.missing.problem(target: "z/AAA.md") ?? ""))
    let several = WikiAnswer.ambiguous(["a/z/AAA.md", "b/z/AAA.md"])
    #expect(outcome(several) == .problem(several.problem(target: "z/AAA.md") ?? ""))
    #expect(WikiAnswer.missing.problem(target: "z/AAA.md") != nil)
  }

  @Test func noAnswerReadsTheTargetBesideTheDocument() {
    #expect(
      outcome(.unanswered)
        == .open(.file(location: ".", path: "scopes/fx-isoscope/docs/z/AAA.md")))
  }

  @Test func aWikiDestinationParses() {
    #expect(WikiLink.parse(WikiLink.destination(file: "z/AAA.md"))?.file == "z/AAA.md")
    #expect(WikiLink.parse("docs/a.md") == nil)
  }
}
