import Foundation
import MacroHarness
import MacsSharedCore

/// The headless read for Siri and Shortcuts: connect to each paired window, ask for its
/// list, drop (`HTTPHarnessTransport.once`, as an Approve from a notification does). No
/// screen, no `AppState`, no live connection; the pairings and their tokens come from the
/// defaults and the Keychain (readable on a locked phone after the first unlock).
enum SuiteReader {
  /// A paired window and its token.
  struct Target: Sendable {
    var pairing: Pairing
    var token: String
  }

  /// The paired windows that have a token on this phone, and how many are paired.
  @MainActor
  static func targets(
    store: PairingStore = PairingStore(), tokens: TokenStoring = TokenKeychain()
  ) -> (targets: [Target], paired: Int) {
    let pairings = store.load()
    let found = pairings.compactMap { pairing in
      tokens.load(for: pairing.id).map { Target(pairing: pairing, token: $0) }
    }
    return (found, pairings.count)
  }

  /// The suite now: every window asked at once, each within `timeout`; a window that
  /// doesn't answer is listed as unreachable.
  static func read(
    _ targets: [Target], paired: Int? = nil, session: URLSession = .shared,
    timeout: TimeInterval = 8
  ) async -> SuiteSnapshot {
    let windows = await withTaskGroup(of: (Int, SuiteSnapshot.Window).self) { group in
      for (index, target) in targets.enumerated() {
        group.addTask { (index, await window(target, session: session, timeout: timeout)) }
      }
      var found: [(Int, SuiteSnapshot.Window)] = []
      for await one in group { found.append(one) }
      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
    return SuiteSnapshot(windows: windows, pairedCount: paired ?? targets.count)
  }

  static func window(_ target: Target, session: URLSession, timeout: TimeInterval) async
    -> SuiteSnapshot.Window
  {
    let pairing = target.pairing
    let name = name(of: pairing)
    guard
      case .success(.success(let infos)) = await HTTPHarnessTransport.once(
        baseURL: pairing.baseURL, token: target.token, session: session, timeout: timeout,
        { client, _ in await client.sessions() })
    else { return .init(pairingID: pairing.id, name: name, sessions: [], reachable: false) }
    let sessions: [SuiteSnapshot.Session] = infos.compactMap { info in
      guard info.kind == HarnessKinds.agent else { return nil }
      let summary = info.summary
      return SuiteSnapshot.Session(
        pairingID: pairing.id, session: info.session, title: HarnessRowText.title(info, summary),
        status: HarnessRowText.status(summary),
        window: name, root: pairing.root, anonymous: pairing.anonymous ?? false,
        host: pairing.host?.id, conversation: summary?.conversation, location: info.location,
        gate: summary?.gate)
    }
    return .init(pairingID: pairing.id, name: name, sessions: sessions, reachable: true)
  }

  /// What the user calls the window: its macrospace's folder name, else its Mac's.
  static func name(of pairing: Pairing) -> String {
    if let root = pairing.root, let last = root.split(separator: "/").last { return String(last) }
    return pairing.anonymous == true ? "\(pairing.shortName) (no folder)" : pairing.shortName
  }
}
