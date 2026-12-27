import Foundation
import MacsSharedCore

/// The agents' colours a window's `hello` carries (072443; maha's 072444): `agent_colors`, an
/// object of an agent's start stamp (`2026-11-05-100000+1100`) to a palette name or `none`
/// (160948 of 144913), and `agent_color_default`, `none` or `auto`. Both are absent when
/// nothing is set. Read from the line here, as the hello's other fields the shared
/// `HarnessHelloInfo` doesn't know yet.
enum AgentColors {
  /// What a `hello` says about the agents' colours: the pins by agent start stamp, as the
  /// text the hello carries (scopekit's `AgentColor` ignores a value that is neither a
  /// palette name nor `none`), and the default for an agent with no pin.
  struct Table: Equatable {
    var pins: [String: String] = [:]
    var fallback: AgentColor.Default = .auto
  }

  /// The colours of the `hello` on `line`: its `agent_colors` pins (a non-empty text each;
  /// `none` is kept) and its `agent_color_default` (`none` or `auto`; absent or anything else
  /// is `auto`, the hash). Nil when `line` is not a `hello`; an empty table when it names none.
  static func decode(line: String) -> Table? {
    guard line.contains("\"hello\""), let data = line.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["type"] as? String == "hello"
    else { return nil }
    var table = Table()
    if let text = object["agent_color_default"] as? String,
      let fallback = AgentColor.Default(
        rawValue: text.trimmingCharacters(in: .whitespaces).lowercased())
    {
      table.fallback = fallback
    }
    guard let pins = object["agent_colors"] as? [String: Any] else { return table }
    for (stamp, value) in pins {
      guard !stamp.isEmpty, let text = value as? String, !text.isEmpty else { continue }
      table.pins[stamp] = text
    }
    return table
  }

  /// The agent's colour name (items 091521, 160948): its pin when the hello carries one (a
  /// name, or `none` for no colour), else the default (`none`: no colour; `auto`: the hash of
  /// its start stamp over the core names). It is scopekit's `AgentColor`, so the Mac and the
  /// phone give one agent one name. `conversation` is the summary's, a stamp or a folder name
  /// (stamp and slug); only its stamp counts, so a rename never changes the colour. Nil with
  /// no stamp, or for `none`: no colour, never a guess from the address, as the Mac.
  static func name(conversation: String?, table: Table) -> WindowColor.Name? {
    guard let conversation, !conversation.isEmpty else { return nil }
    let stamp = MailRecipientMark.stamp(of: conversation)
    var pins: [String: String] = [:]
    for (key, text) in table.pins { pins[MailRecipientMark.stamp(of: key)] = text }
    return AgentColor.name(forID: stamp, pins: pins, default: table.fallback)
  }
}
