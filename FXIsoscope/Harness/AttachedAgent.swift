import MacroHarness

/// Pairs a file's screen with the agent attached to the file (item 084222, fx-agents-arch
/// `docs/2026-12-02-one-kind-of-agent-design.md`): every agent is a folder agent, and one
/// whose package sits beside a file and names it in `about` is that file's. A viewer or an
/// editor is a plain view (maha-7), so the file's screen finds the agent's own session and
/// shows it as any agent's screen does.
enum AttachedAgent {
  /// Whether a session's location is the microspace a file's screen names (its summary's
  /// `microspace`, a path that may run deeper than the location). "." is the window's root
  /// microspace, whose sessions list at location "." alone: never a wildcard, so a root file
  /// never pairs with an agent of a nested microspace whose package has the same path.
  static func sameMicrospace(_ location: String, _ microspace: String) -> Bool {
    if microspace == "." || location == "." { return location == microspace }
    return location == microspace || microspace.hasSuffix("/" + location)
  }

  /// The agent session attached to `path` (from the microspace's root) in `microspace`: the
  /// one whose summary's `attachedFilePath` is the path; nil when no running agent is.
  static func session(
    forFile path: String, microspace: String, among sessions: [HarnessSessionInfo],
    summary: (HarnessSessionID) -> HarnessSessionSummary?
  ) -> HarnessSessionID? {
    sessions.first { info in
      info.kind == HarnessKinds.agent && sameMicrospace(info.location, microspace)
        && summary(info.session)?.attachedFilePath == path
    }?.session
  }

  /// The file an attached agent that isn't running names (an inactive conversation's
  /// `about`, its path from the microspace's root); nil when it is detached, or lost (its file
  /// gone: it keeps a row of its own).
  static func file(of conversation: HarnessConversation) -> String? {
    guard conversation.about?.kind == "file", let path = conversation.about?.path, !path.isEmpty,
      !conversation.lost, conversation.about?.orphaned != true
    else { return nil }
    return path
  }

  /// What a file's Conversation button opens (034800): the running agent's own session, else
  /// the attached agent not running, which the button resumes.
  enum Target: Equatable {
    case running(HarnessSessionID)
    case inactive(HarnessConversation)
  }

  /// The file's agent for its Conversation button: `running` (`session(forFile:)`) first,
  /// else the inactive conversation attached to `path` in `microspace`; nil with neither.
  static func target(
    forFile path: String, microspace: String, running: HarnessSessionID?,
    inactive: [HarnessConversation]
  ) -> Target? {
    if let running { return .running(running) }
    return inactive.first { file(of: $0) == path && sameMicrospace($0.location, microspace) }
      .map(Target.inactive)
  }
}

extension HarnessConnection {
  /// The running agent attached to a file of this window (`AttachedAgent`).
  func attachedAgent(toFile path: String, microspace: String) -> HarnessSessionID? {
    AttachedAgent.session(
      forFile: path, microspace: microspace, among: sessions, summary: { summary($0) })
  }
}
