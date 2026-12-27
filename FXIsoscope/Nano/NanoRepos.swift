import Foundation
import Observation

/// Which repo each nanoagent conversation has attached: a folder Working Copy shares through its
/// File Provider, picked once in the folder picker and kept as a security-scoped bookmark (in the
/// defaults, by conversation id), so it opens again after a relaunch.
@MainActor
@Observable
final class NanoRepos {
  struct Link: Codable, Equatable {
    /// The folder's name: the repo's name as Working Copy lists it, for its URL commands.
    var name: String
    var bookmark: Data
  }

  private(set) var links: [String: Link]
  @ObservationIgnored private let defaults: UserDefaults?
  /// Each folder's file work, by its resolved root path: shared by every conversation and
  /// answer on that folder, so their work runs in order (214637).
  @ObservationIgnored private var fileQueues: [String: RepoFileQueue] = [:]
  /// Opening a repo (resolving its bookmark, the checks), off main: shared by every folder,
  /// since a folder's queue is known only once its bookmark resolves.
  @ObservationIgnored private let openQueue = DispatchQueue(label: "au.fjcp.fx-isoscope.repo-open", qos: .userInitiated)

  static let defaultsKey = "nano.repos"

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    links =
      defaults?.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([String: Link].self, from: $0) }
      ?? [:]
  }

  func name(for conversationID: String) -> String? { links[conversationID]?.name }

  /// Attaches the folder the picker gave (its security scope is opened just long enough to bookmark it).
  func attach(_ folder: URL, to conversationID: String) throws {
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    links[conversationID] = Link(name: folder.lastPathComponent, bookmark: bookmark)
    persist()
  }

  /// Attaches a folder by its link alone (the tests, with a plain temporary folder).
  func attach(link: Link, to conversationID: String) {
    links[conversationID] = link
    persist()
  }

  func detach(_ conversationID: String) {
    guard links.removeValue(forKey: conversationID) != nil else { return }
    persist()
  }

  /// An open repo: its folder, in scope until `close()`, and the folder's queue for its file work.
  struct Access: Sendable {
    let name: String
    let root: URL
    let scoped: Bool
    let queue: RepoFileQueue

    /// Closes the scope on the folder's queue, after any work in flight: a Stop never closes it
    /// under a running write.
    func close() {
      guard scoped else { return }
      let root = root
      queue.enqueue { root.stopAccessingSecurityScopedResource() }
    }
  }

  enum OpenFailure: Error, CustomStringConvertible {
    case unreadable(String)

    var description: String {
      switch self {
      case .unreadable(let name):
        "FXIsoscope can't open the repo \(name) any more (moved, deleted, or Working Copy's access lapsed). Attach it again from the conversation's menu."
      }
    }
  }

  /// Opens the conversation's repo; nil when it has none. The bookmark resolves and the checks
  /// run off main (214637); a stale bookmark is renewed, and saved here. A cancel before the
  /// open starts throws `RepoFiles.Failure.cancelled`.
  func open(for conversationID: String) async throws -> Access? {
    guard let link = links[conversationID] else { return nil }
    let resolved = try await RepoFileQueue.perform(on: openQueue) { _ in try NanoRepos.resolve(link) }
    if let renewed = resolved.renewed, links[conversationID] == link {
      links[conversationID] = Link(name: link.name, bookmark: renewed)
      persist()
    }
    return Access(name: link.name, root: resolved.url, scoped: resolved.scoped, queue: fileQueue(for: resolved.files))
  }

  /// What an open finds: the folder, whether its scope opened, a renewed bookmark, its files.
  private struct Resolved: Sendable {
    let url: URL
    let scoped: Bool
    let renewed: Data?
    let files: RepoFiles
  }

  /// Resolves the bookmark, opens the scope and checks the folder is there (on the open queue).
  nonisolated private static func resolve(_ link: Link) throws -> Resolved {
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: link.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    else { throw OpenFailure.unreadable(link.name) }
    let scoped = url.startAccessingSecurityScopedResource()
    var renewed: Data?
    if stale { renewed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      if scoped { url.stopAccessingSecurityScopedResource() }
      throw OpenFailure.unreadable(link.name)
    }
    return Resolved(url: url, scoped: scoped, renewed: renewed, files: RepoFiles(root: url))
  }

  /// The folder's queue, made on its first open.
  private func fileQueue(for files: RepoFiles) -> RepoFileQueue {
    if let queue = fileQueues[files.root.path] { return queue }
    let queue = RepoFileQueue(files: files)
    fileQueues[files.root.path] = queue
    return queue
  }

  private func persist() {
    defaults?.set(try? JSONEncoder().encode(links), forKey: Self.defaultsKey)
  }
}
