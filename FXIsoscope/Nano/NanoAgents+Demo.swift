import Foundation
import NanoChat

extension NanoAgents {
  /// The demo's nanoagents: the fixture transport (no network), a pretend key in memory,
  /// the conversations in a fresh temporary directory, the settings in memory and the
  /// settings file in a temporary one (`PhoneSettings.demo`). With a
  /// provider and its conversations (the oldest longer than a screen, to open at its
  /// latest message), or with nothing set up (`configured` false: the
  /// `unpaired` scenario), where the window shows its way to Settings.
  static func demo(configured: Bool = true) -> NanoAgents {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("fx-isoscope-nano-demo-\(UUID().uuidString)", isDirectory: true)
    let agents = NanoAgents(
      store: NanoStore(directory: directory), keys: MemoryNanoKeys(), defaults: nil,
      transport: FixtureNanoTransport(), settings: PhoneSettings.demo())
    guard configured else { return agents }
    let provider = NanoProvider(
      id: demoProviderID, name: "Anthropic", kind: .anthropic, baseURL: NanoProvider.anthropicBaseURL,
      defaultModel: "claude-demo-large")
    agents.save(provider: provider, key: "demo-key-not-real")
    let now = Date()
    agents.save(longConversation(ending: now.addingTimeInterval(-86_400)))
    agents.save(
      NanoConversation(
        providerID: demoProviderID, model: "claude-demo-large", created: now.addingTimeInterval(-7200),
        messages: [
          .user("What's a good name for a cat that sleeps all day?", created: now.addingTimeInterval(-7200)),
          NanoMessage(
            role: .assistant, text: "How about **Nap**, **Snooze** or **Dozer**?",
            created: now.addingTimeInterval(-7190), stopReason: .endTurn),
        ]))
    agents.save(
      NanoConversation(
        providerID: demoProviderID, model: "claude-demo-small", created: now.addingTimeInterval(-600),
        messages: [
          .user("Explain a closure in Swift in one paragraph", created: now.addingTimeInterval(-600)),
          NanoMessage(
            role: .assistant, text: "A closure is a self-contained block of code that can capture",
            created: now.addingTimeInterval(-590), cutOff: true),
        ]))
    return agents
  }

  static let demoProviderID = "demo-anthropic"

  /// A conversation of a dozen questions and answers, many screens long, ending with
  /// `demoLastAnswer`.
  private static func longConversation(ending end: Date) -> NanoConversation {
    let count = 12
    let start = end.addingTimeInterval(-Double(count) * 60)
    var messages: [NanoMessage] = []
    for step in 1...count {
      let at = start.addingTimeInterval(Double(step) * 60)
      messages.append(
        .user(step == 1 ? "Walk me through a sourdough bake, a step at a time" : "And then?", created: at))
      let text =
        step == count
        ? demoLastAnswer
        : "Step \(step): give the dough time. Fold it gently, cover it, and let it rest somewhere "
          + "warm until it has grown by about half. Check it by pressing a floured finger in: "
          + "it should spring back slowly, leaving a small dent."
      messages.append(
        NanoMessage(role: .assistant, text: text, created: at.addingTimeInterval(10), stopReason: .endTurn))
    }
    return NanoConversation(
      providerID: demoProviderID, model: "claude-demo-large", created: start, messages: messages)
  }

  /// The long demo conversation's last answer.
  static let demoLastAnswer = "And that's the last step: let the loaf cool for an hour before you cut it."
}
