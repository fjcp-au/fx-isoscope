import XCTest

/// Each agent's own background colour (item 091521, the isos part of 073538): a tint behind
/// the transcript and the composer, so the user knows who he is writing to before he sends. The
/// tint says its colour's name as an element (`agent-colour`, and `agent-colour-composer`), and
/// the screenshots of three agents are kept with the run.
@MainActor
final class AgentColorUITests: DemoUITestCase {
  private static let core = ["navy", "steel", "violet", "vermilion", "yellow", "stone", "ink"]

  private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

  /// Opens `title`, keeps a screenshot, and returns its transcript's and composer's colours.
  private func colours(of title: String) -> (transcript: String, composer: String) {
    openAgent(title)
    waitFor(element("agent-colour"))
    waitFor(element("agent-colour-composer"))
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "agent-colour-\(title)"
    shot.lifetime = .keepAlways
    add(shot)
    let result = (
      element("agent-colour").value as? String ?? "",
      element("agent-colour-composer").value as? String ?? ""
    )
    backToWindow()
    return result
  }

  func testEachAgentsPaneHasItsOwnTint() {
    launch()
    let titles = ["Phone notifications", "Release notes", "Rust port"]
    let seen = titles.map { colours(of: $0) }
    for (title, pair) in zip(titles, seen) {
      XCTAssertTrue(Self.core.contains(pair.transcript), "\(title): \(pair.transcript) is a core name")
      XCTAssertEqual(pair.composer, pair.transcript, "\(title): the composer has the transcript's tint")
    }
    XCTAssertGreaterThan(
      Set(seen.map(\.transcript)).count, 1, "three agents are not all one colour: \(seen)")
  }

  func testTheSameAgentKeepsItsColourWhenOpenedAgain() {
    launch()
    let first = colours(of: "Phone notifications")
    _ = colours(of: "Release notes")
    XCTAssertEqual(colours(of: "Phone notifications").transcript, first.transcript)
  }
}
