import Foundation
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// Item 072443: the `hello`'s `agent_colors`, an object of agent start stamp to palette name.
struct AgentColorsTests {
  private func hello(_ extra: String = "") -> String {
    #"{"type":"hello","protocol":1\#(extra)}"#
  }

  @Test func aHelloNamesEachPinnedAgentsColourByItsStamp() throws {
    let line = hello(
      ##","agent_colors":{"2026-11-05-100000+1100":"navy","2026-11-06-090000+1100":"#ff8800"}"##)
    let table = try #require(AgentColors.decode(line: line))
    #expect(table.pins == ["2026-11-05-100000+1100": "navy", "2026-11-06-090000+1100": "#ff8800"])
  }

  @Test func aHelloWithoutThemClearsThem() {
    #expect(AgentColors.decode(line: hello()) == .init())
  }

  @Test func aNonTextOrEmptyValueIsLeftOutAndNoneIsKept() throws {
    let line = hello(
      #","agent_colors":{"a":"none","b":"","c":"nonsense","d":7,"e":"navy"}"#)
    let table = try #require(AgentColors.decode(line: line))
    #expect(Set(table.pins.keys) == ["a", "c", "e"])
    #expect(table.pins["a"] == "none")
  }

  @Test func theDefaultIsNoneOrAutoAndAnythingElseIsAuto() throws {
    func fallback(_ value: String) throws -> AgentColor.Default {
      try #require(AgentColors.decode(line: hello(#","agent_color_default":"\#(value)""#))).fallback
    }
    #expect(try fallback("none") == .none)
    #expect(try fallback(" None ") == .none)
    #expect(try fallback("auto") == .auto)
    #expect(try fallback("blue") == .auto)
    #expect(AgentColors.decode(line: hello())?.fallback == .auto)
  }

  @Test func aWrongShapeOrAnotherLineIsNotAColourTable() {
    #expect(AgentColors.decode(line: hello(#","agent_colors":["navy"]"#)) == .init())
    #expect(AgentColors.decode(line: #"{"type":"pong"}"#) == nil)
    #expect(AgentColors.decode(line: "not json") == nil)
  }
}
