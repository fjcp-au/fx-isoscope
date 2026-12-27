import AppIntents
import Foundation

/// An agent session as Siri and Shortcuts name it: by its conversation's short name, in its
/// window. Intent 4 (`OpenSessionIntent`) takes one now; summarising one and sending to
/// one will later (`docs/siri-proposal.md`). The identity is the snapshot's
/// (`SuiteSnapshot.Session.id`: window, session and conversation), so a number a restarted
/// harness gave to another conversation can't open the wrong one.
struct SessionEntity: AppEntity, Equatable {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(
    name: "Agent", numericFormat: "\(placeholder: .int) agents")
  static let defaultQuery = SessionQuery()

  var id: String
  var title: String
  var window: String
  var statusWords: String
  /// What opens it: the notification tap's payload for its window and session.
  var tap: PushPayload?

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: "\(title)", subtitle: "\(window) · \(statusWords)",
      image: .init(systemName: "bubble.left.and.bubble.right"))
  }

  init(_ session: SuiteSnapshot.Session) {
    id = session.id
    title = session.title
    window = session.window
    statusWords = session.status.words
    tap = Self.tapPayload(session)
  }

  /// The payload a tap on this session's notification would carry, so the app opens it
  /// through the same path (`AppState.tapRoute`); nil when the window's macrospace isn't
  /// known yet (no `hello` was ever kept), as a push couldn't name it either.
  static func tapPayload(_ session: SuiteSnapshot.Session) -> PushPayload? {
    var harness: [String: Any] = ["anonymous": session.anonymous]
    if let root = session.root { harness["root"] = root }
    if let host = session.host { harness["host"] = host }
    var fx: [String: Any] = [
      "harness": harness, "session": session.session, "kind": "agent",
    ]
    if let conversation = session.conversation { fx["conversation"] = conversation }
    return PushPayload(userInfo: ["fx": fx])
  }
}

/// Finds sessions for Siri: reads the suite headless each time, so a spoken name matches
/// what is running now.
struct SessionQuery: EntityStringQuery {
  func entities(for identifiers: [String]) async throws -> [SessionEntity] {
    let wanted = Set(identifiers)
    return await Self.all().filter { wanted.contains($0.id) }
  }

  func suggestedEntities() async throws -> [SessionEntity] {
    await Self.all()
  }

  func entities(matching string: String) async throws -> [SessionEntity] {
    let needle = string.lowercased()
    return await Self.all().filter {
      $0.title.lowercased().contains(needle) || $0.window.lowercased().contains(needle)
    }
  }

  /// Every agent session of every reachable window, those waiting on the user first.
  static func all() async -> [SessionEntity] {
    let (targets, paired) = await SuiteReader.targets()
    let snapshot = await SuiteReader.read(targets, paired: paired)
    return entities(in: snapshot)
  }

  static func entities(in snapshot: SuiteSnapshot) -> [SessionEntity] {
    let sessions = snapshot.sessions
    return (sessions.filter(\.needsAttention) + sessions.filter { !$0.needsAttention })
      .map(SessionEntity.init)
  }
}
