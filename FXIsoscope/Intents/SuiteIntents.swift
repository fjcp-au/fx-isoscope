import AppIntents
import MacsSharedSwiftUI
import MacsSharedCore
import SwiftUI

/// Intent 1: "what's the status?" Speaks counts and states, shows the list, never any
/// content. `alwaysAllowed`, so it works on a locked phone and over AirPods; the pairing
/// token is readable after the first unlock (`TokenKeychain`).
struct SuiteStatusIntent: AppIntent {
  static let title: LocalizedStringResource = "Suite status"
  static let description = IntentDescription(
    "Says how many active agents are working, waiting on you and idle, and shows them.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
    let (targets, paired) = await SuiteReader.targets()
    let snapshot = await SuiteReader.read(targets, paired: paired)
    let sentence = snapshot.sentence(usage: UsageMemory.recall())
    return .result(dialog: IntentDialog(stringLiteral: sentence), view: SuiteStatusCard(snapshot: snapshot))
  }
}

/// The card under Siri's answer: each window and its sessions with their states.
struct SuiteStatusCard: View {
  let snapshot: SuiteSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(snapshot.windows) { window in
        VStack(alignment: .leading, spacing: 4) {
          Text(window.name).font(.headline)
          if !window.reachable {
            Text("Couldn't be reached").font(.subheadline).foregroundStyle(.secondary)
          } else if window.sessions.isEmpty {
            Text("No active agents").font(.subheadline).foregroundStyle(.secondary)
          }
          ForEach(window.sessions) { session in
            Label {
              Text("\(session.title) · \(session.status.words)")
            } icon: {
              Image(systemName: session.status.glyph).foregroundStyle(session.status.color)
            }
            .font(.subheadline)
          }
        }
      }
      if snapshot.windows.isEmpty {
        Text(snapshot.sentence()).font(.subheadline)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
  }
}

/// Intent 4: open the app on a session, through the notification tap's path
/// (`PushCenter.pendingTap`, `RootView.openTapped`, `AppState.tapRoute`). Opens the app, so
/// it needs no authentication of its own: the phone is unlocked to show it.
struct OpenSessionIntent: AppIntent {
  static let title: LocalizedStringResource = "Open an agent"
  static let description = IntentDescription("Opens FXIsoscope on an active agent.")
  static let openAppWhenRun = true

  @Parameter(title: "Agent")
  var session: SessionEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Open \(\.$session)")
  }

  init() {}

  init(session: SessionEntity) {
    self.session = session
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    if let tap = session.tap { PushCenter.shared.pendingTap = tap }
    return .result()
  }
}

/// Intent 2: hear an agent's latest reply. Needs the phone unlocked (a reply is content).
/// Speaks a short summary, shows the full reply, and offers to open the agent.
struct LatestReplyIntent: AppIntent {
  static let title: LocalizedStringResource = "Latest reply"
  static let description = IntentDescription(
    "Says the start of an agent's latest reply and shows all of it.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Agent")
  var session: SessionEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Read the latest reply of \(\.$session)")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
    let (targets, _) = await SuiteReader.targets()
    guard let found = await SuiteReader.find(id: session.id, targets: targets) else {
      return Self.answer("I couldn't find \(session.title); its window may be off.", session: session)
    }
    let working = found.session.status == .working || found.session.status == .starting
    switch await LatestReply.read(found.session, target: found.target) {
    case .failed(let why):
      return Self.answer("I couldn't read it: \(why)", session: session)
    case .none:
      return Self.answer(
        working ? "\(session.title) is working and has no reply yet." : "\(session.title) has no reply yet.",
        session: session)
    case .reply(let text):
      let said = LatestReply.summary(of: text)
      let lead = working ? "\(session.title) is still working. Its last finished reply: " : ""
      return Self.answer(lead + (said.isEmpty ? "It's mostly code; see the full reply." : said), full: text, session: session)
    }
  }

  private static func answer(_ said: String, full: String? = nil, session: SessionEntity)
    -> some IntentResult & ProvidesDialog & ShowsSnippetView
  {
    .result(
      dialog: IntentDialog(stringLiteral: said),
      view: LatestReplyCard(title: session.title, text: full ?? said, session: session))
  }
}

/// The card under the spoken summary: the whole reply as plain text, and a way into the session.
struct LatestReplyCard: View {
  let title: String
  let text: String
  let session: SessionEntity

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title).font(.headline)
      Text(text).font(.subheadline)
      Button(intent: OpenSessionIntent(session: session)) {
        Label("Open Agent", systemImage: "bubble.left.and.bubble.right")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
  }
}

/// Intent 3: tell a session something. Needs the phone unlocked, and always reads the
/// message back and waits for a yes before sending.
struct TellSessionIntent: AppIntent {
  static let title: LocalizedStringResource = "Tell an agent"
  static let description = IntentDescription(
    "Sends a message to an active agent: queued while it works, otherwise sent at its prompt.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Agent")
  var session: SessionEntity

  @Parameter(title: "Message", requestValueDialog: "What should I tell it?")
  var message: String

  static var parameterSummary: some ParameterSummary {
    Summary("Tell \(\.$session) \(\.$message)")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    try await requestConfirmation(
      actionName: .send, dialog: IntentDialog(stringLiteral: Self.readBack(message, to: session.title)))
    let (targets, _) = await SuiteReader.targets()
    guard let found = await SuiteReader.find(id: session.id, targets: targets) else {
      return .result(dialog: "Not sent: I couldn't find \(session.title); its window may be off.")
    }
    switch await SessionMessage.send(message, to: found.session, target: found.target) {
    case .sent: return .result(dialog: "Sent.")
    case .queued: return .result(dialog: "Sent: queued for when it's ready.")
    case .notSent(let why): return .result(dialog: IntentDialog(stringLiteral: "Not sent: \(why)"))
    }
  }

  /// The question before sending, naming the session.
  static func readBack(_ message: String, to title: String) -> String {
    "Send '\(message)' to \(title)?"
  }
}

/// What Siri and Shortcuts offer without setup: a phrase must name the app.
struct FXIsoscopeShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: SuiteStatusIntent(),
      phrases: [
        "What's the status in \(.applicationName)",
        "How are my agents in \(.applicationName)",
        "\(.applicationName) status",
      ],
      shortTitle: "Suite status", systemImageName: "gauge.with.dots.needle.33percent")
    AppShortcut(
      intent: OpenSessionIntent(),
      phrases: [
        "Open \(\.$session) in \(.applicationName)",
        "Open an agent in \(.applicationName)",
      ],
      shortTitle: "Open an agent", systemImageName: "bubble.left.and.bubble.right")
    AppShortcut(
      intent: LatestReplyIntent(),
      phrases: [
        "What did my agent say in \(.applicationName)",
        "Read the last reply in \(.applicationName)",
        "What did \(\.$session) say in \(.applicationName)",
      ],
      shortTitle: "Latest reply", systemImageName: "text.bubble")
    AppShortcut(
      intent: TellSessionIntent(),
      phrases: [
        "Tell an agent in \(.applicationName)",
        "Send a message in \(.applicationName)",
        "Tell \(\.$session) in \(.applicationName)",
      ],
      shortTitle: "Tell an agent", systemImageName: "paperplane")
  }
}
