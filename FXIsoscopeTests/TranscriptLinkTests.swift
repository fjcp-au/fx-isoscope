import Foundation
import Testing

@testable import FXIsoscope

/// A link tapped in an agent's transcript: the browser's, a viewer's, or nothing. The rule for
/// which file a link names is fx-scopekit's `FileLinks` (its own tests); these cover the wrapping.
struct TranscriptLinkTests {
  private static let root = "/Users/me/Development/fx-agents"

  private func target(_ link: String) -> ViewerLink.Target? {
    TranscriptLink.target(
      link, microspace: "scopes/fx-isoscope", root: Self.root, anonymous: false)
  }

  @Test func aWebLinkIsTheBrowsers() {
    #expect(target("https://example.com/a?b=1") == .web(URL(string: "https://example.com/a?b=1")!))
    #expect(target("http://example.com") == .web(URL(string: "http://example.com")!))
    #expect(target("mailto:a@example.com") == .web(URL(string: "mailto:a@example.com")!))
  }

  @Test func aFileOfTheMicrospaceOpensFromTheMacrospaceRoot() {
    #expect(
      target("docs/a.md") == .file(location: ".", path: "scopes/fx-isoscope/docs/a.md"))
    #expect(
      target("$/docs/a.md:42") == .file(location: ".", path: "scopes/fx-isoscope/docs/a.md"))
    #expect(
      target("file:docs/a.md#L3") == .file(location: ".", path: "scopes/fx-isoscope/docs/a.md"))
  }

  @Test func aFileOfAnotherMicrospaceOpens() {
    let file = ViewerLink.Target.file(location: ".", path: "fx-agents-arch/docs/a.svg")
    #expect(target("\(Self.root)/fx-agents-arch/docs/a.svg") == file)
    #expect(target("$(macrospace)/fx-agents-arch/docs/a.svg") == file)
    #expect(target("../../fx-agents-arch/docs/a.svg") == file)
  }

  @Test func aLinkTheRuleRefusesOpensNothing() {
    #expect(target("/elsewhere/a.svg") == nil)
    #expect(target("../../../outside.md") == nil)
    #expect(target("~/a.svg") == nil)
  }

  /// Cases not in scopekit's `FileLinksTests` (v29.10.0), kept here.
  @Test func aRawSpaceAnAnchorAndATmpPathBehave() {
    #expect(
      target("$/docs/with space.md")
        == .file(location: ".", path: "scopes/fx-isoscope/docs/with space.md"))
    #expect(target("$(tmp)/a.md") == nil)
    #expect(target("") == nil)
  }

  @Test func anotherAppsOrSchemesLinkOpensNothing() {
    #expect(target("javascript:alert(1)") == nil)
    #expect(target("tel:123") == nil)
    #expect(target("sms:1") == nil)
    #expect(target("working-copy://x-callback-url/push?key=k") == nil)
    #expect(target("fxisoscope://x-callback-url/wc-success?id=x") == nil)
    #expect(target("ftp://example.com/a") == nil)
  }

  @Test func aWindowWithNoRootOpensNoFile() {
    #expect(
      TranscriptLink.target(
        "docs/a.md", microspace: "scopes/fx-isoscope", root: nil, anonymous: false) == nil)
    #expect(
      TranscriptLink.target(
        "$(macrospace)/a.svg", microspace: "scopes/fx-isoscope", root: nil, anonymous: false)
        == nil)
  }

  @Test func inANoMacrospaceWindowTheFileStaysInTheAgentsFolder() {
    func anonymous(_ link: String) -> ViewerLink.Target? {
      TranscriptLink.target(link, microspace: "/Users/me/notes", root: nil, anonymous: true)
    }
    #expect(anonymous("docs/a.md") == .file(location: "/Users/me/notes", path: "docs/a.md"))
    #expect(anonymous("../a.md") == nil)
    #expect(
      TranscriptLink.target(
        "\(Self.root)/a.svg", microspace: "/x", root: Self.root, anonymous: true) == nil)
  }

  @Test func aURLIsReadAsItsLink() {
    #expect(
      TranscriptLink.target(
        URL(string: "docs/a%20b.md")!, microspace: "ms", root: Self.root, anonymous: false)
        == .file(location: ".", path: "ms/docs/a b.md"))
  }

  /// The Claude core's file tools pass absolute paths, which `target` takes as they are.
  @Test func aFileToolsAbsolutePathOpens() {
    func tool(_ path: String, _ microspace: String, root: String?, anonymous: Bool)
      -> ViewerLink.Target?
    {
      TranscriptLink.target(path, microspace: microspace, root: root, anonymous: anonymous)
    }
    #expect(
      tool("/Users/me/ms/docs/a.md", "ms", root: "/Users/me", anonymous: false)
        == .file(location: ".", path: "ms/docs/a.md"))
    #expect(
      tool("/Users/me/ms/docs/a.md", "/Users/me/ms", root: nil, anonymous: true)
        == .file(location: "/Users/me/ms", path: "docs/a.md"))
    #expect(tool("/Users/me/msx/a.md", "/Users/me/ms", root: nil, anonymous: true) == nil)
    #expect(tool("/etc/hosts", "ms", root: "/Users/me", anonymous: false) == nil)
  }
}
