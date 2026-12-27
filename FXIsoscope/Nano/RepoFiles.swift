import Foundation

/// A nanoagent's files: one repo's folder (a Working Copy clone, reached through its File
/// Provider), and nothing outside it. Every path is relative to the repo's root; one that
/// could reach outside is refused before any file is touched:
/// - an absolute path (`/…`) or a home path (`~…`), or a NUL;
/// - any `..` component (`.` and empty components are dropped);
/// - any `.git` component: git's own files are Working Copy's, never the agent's;
/// - any existing component that is a symlink (checked one by one from the root, without
///   following it), so a link can't lead out, whether it is the file or a folder on the way.
///
/// Its work is synchronous and may wait on the provider, so the app runs it on the folder's
/// `RepoFileQueue`, never on the main actor (214637). Each call takes the `CancelFlag` of that
/// work: every coordination registers with it, so Stop cancels one still waiting.
struct RepoFiles: Sendable {
  /// The repo's folder, with its own symlinks resolved (a link above the root is fine).
  let root: URL

  /// The most of a file `read` returns.
  static let readLimit = 256 * 1024
  /// The most entries a listing returns.
  static let listLimit = 2000

  init(root: URL) {
    self.root = root.standardizedFileURL.resolvingSymlinksInPath()
  }

  enum Failure: Error, Equatable, CustomStringConvertible {
    case outside(String)
    case notFound(String)
    case isDirectory(String)
    case notDirectory(String)
    case notText(String)
    case tooLarge(String, Int)
    case noMatch(String)
    case manyMatches(String, Int)
    case failed(String, String)
    /// Stopped before the work was done (`CancelFlag`).
    case cancelled

    var description: String {
      switch self {
      case .outside(let path):
        "Refused: \(path.isEmpty ? "(empty path)" : path) is outside the repo, or names git's own files. Use a path relative to the repo's root, with no `..`, no `.git` and no symlinks."
      case .notFound(let path): "\(path) doesn't exist."
      case .isDirectory(let path): "\(path) is a folder, not a file."
      case .notDirectory(let path): "\(path) is a file, not a folder."
      case .notText(let path): "\(path) isn't UTF-8 text."
      case .tooLarge(let path, let size): "\(path) is \(size) bytes, over the \(RepoFiles.readLimit)-byte limit."
      case .noMatch(let path): "old_string wasn't found in \(path): read the file again and copy the text exactly."
      case .manyMatches(let path, let count):
        "old_string occurs \(count) times in \(path): give more of the text around it, so it matches once."
      case .failed(let path, let why): "\(path): \(why)"
      case .cancelled: "Stopped: the answer was cancelled before this was done."
      }
    }
  }

  // MARK: Confinement

  /// The path's components, once checked: refused if it is absolute, a home path, or has a `..`,
  /// a `.git` or a NUL. The root itself is no components.
  static func components(of path: String) throws -> [String] {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.contains("\0") {
      throw Failure.outside(path)
    }
    let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
      .filter { $0 != "." }
    for part in parts where part == ".." || part.lowercased() == ".git" {
      throw Failure.outside(path)
    }
    return parts
  }

  /// The item's URL inside the root, and its type (nil when nothing is there), once every
  /// existing component on the way is checked not to be a symlink. Nothing is created. The
  /// checks run in one coordinated read of the root, metadata only, so a provider's writer in
  /// progress finishes first and nothing is downloaded.
  func locate(_ path: String, cancel: CancelFlag = CancelFlag()) throws -> (url: URL, kind: FileAttributeType?) {
    let parts = try Self.components(of: path)
    let kind = try coordinated(.reading(.immediatelyAvailableMetadataOnly), root, path: path, cancel: cancel) {
      top -> FileAttributeType? in
      var url = top
      var kind = Self.kind(of: top)
      for part in parts {
        url = url.appendingPathComponent(part)
        guard let found = Self.kind(of: url) else {
          return nil  // Not there yet: nothing below it exists either, so nothing can be a link.
        }
        if found == .typeSymbolicLink { throw Failure.outside(path) }
        kind = found
      }
      return kind
    }
    let url = parts.reduce(root) { $0.appendingPathComponent($1) }
    // A last check that the result is under the root, whatever the steps above missed.
    let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard url.path == root.path || url.path.hasPrefix(rootPath) else { throw Failure.outside(path) }
    return (url, kind)
  }

  /// The path as the agent sees it, relative to the root.
  static func display(_ parts: [String]) -> String { parts.isEmpty ? "." : parts.joined(separator: "/") }

  // MARK: Operations

  /// A folder's entries, one per line, folders ending in `/` and symlinks in `@` (never followed);
  /// recursive walks the whole tree, checking for a Stop before each folder. `.git` is never
  /// listed. The walk is one coordinated read of the folder, metadata only.
  func list(_ path: String = "", recursive: Bool = false, cancel: CancelFlag = CancelFlag()) throws -> String {
    let (start, kind) = try locate(path, cancel: cancel)
    guard kind == .typeDirectory else {
      throw kind == nil ? Failure.notFound(path) : Failure.notDirectory(path)
    }
    return try coordinated(.reading(.immediatelyAvailableMetadataOnly), start, path: path, cancel: cancel) { top in
      var lines: [String] = []
      var truncated = false
      func walk(_ folder: URL, prefix: String) throws {
        try cancel.check()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
          .sorted(by: NavFileTree.finderPrecedes)
        for name in names where name.lowercased() != ".git" {
          if lines.count >= Self.listLimit {
            truncated = true
            return
          }
          let child = folder.appendingPathComponent(name)
          switch Self.kind(of: child) {
          case .typeDirectory?:
            lines.append(prefix + name + "/")
            if recursive { try walk(child, prefix: prefix + name + "/") }
          case .typeSymbolicLink?:
            lines.append(prefix + name + "@")
          default:
            lines.append(prefix + name)
          }
        }
      }
      try walk(top, prefix: "")
      if lines.isEmpty { return "(empty folder)" }
      if truncated { lines.append("… (cut at \(Self.listLimit) entries: list a subfolder)") }
      return lines.joined(separator: "\n")
    }
  }

  /// A text file's contents.
  func read(_ path: String, cancel: CancelFlag = CancelFlag()) throws -> String {
    let (url, kind) = try locate(path, cancel: cancel)
    switch kind {
    case nil: throw Failure.notFound(path)
    case .typeDirectory?: throw Failure.isDirectory(path)
    default: break
    }
    // Refuse a large file by its size first, before loading it (and before the File Provider fetches it).
    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.readLimit {
      throw Failure.tooLarge(path, size)
    }
    let data = try coordinated(.reading([]), url, path: path, cancel: cancel) { try Data(contentsOf: $0) }
    guard data.count <= Self.readLimit else { throw Failure.tooLarge(path, data.count) }
    guard let text = String(data: data, encoding: .utf8) else { throw Failure.notText(path) }
    return text
  }

  /// Writes a whole file, creating it and any folders on the way.
  func write(_ path: String, content: String, cancel: CancelFlag = CancelFlag()) throws {
    let parts = try Self.components(of: path)
    guard !parts.isEmpty else { throw Failure.outside(path) }
    let (url, kind) = try locate(path, cancel: cancel)
    if kind == .typeDirectory { throw Failure.isDirectory(path) }
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    } catch {
      throw Failure.failed(path, error.localizedDescription)
    }
    // The folders just made can't be links, but check again before writing.
    _ = try locate(path, cancel: cancel)
    let data = Data(content.utf8)
    try coordinated(.writing(.forReplacing), url, path: path, cancel: cancel) { try data.write(to: $0, options: .atomic) }
  }

  /// Replaces the one occurrence of `old` with `new`. Refused when it occurs no times or more than once.
  func edit(_ path: String, old: String, new: String, cancel: CancelFlag = CancelFlag()) throws {
    let text = try read(path, cancel: cancel)
    guard !old.isEmpty else { throw Failure.noMatch(path) }
    let count = text.components(separatedBy: old).count - 1
    if count == 0 { throw Failure.noMatch(path) }
    if count > 1 { throw Failure.manyMatches(path, count) }
    try write(path, content: text.replacingOccurrences(of: old, with: new), cancel: cancel)
  }

  /// Deletes a file (a folder only when empty).
  func delete(_ path: String, cancel: CancelFlag = CancelFlag()) throws {
    let parts = try Self.components(of: path)
    guard !parts.isEmpty else { throw Failure.outside(path) }
    let (url, kind) = try locate(path, cancel: cancel)
    switch kind {
    case nil: throw Failure.notFound(path)
    case .typeDirectory?:
      let empty = try coordinated(.reading(.immediatelyAvailableMetadataOnly), url, path: path, cancel: cancel) {
        ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).isEmpty
      }
      if !empty { throw Failure.failed(path, "the folder isn't empty: delete its files first.") }
    default: break
    }
    try coordinated(.writing(.forDeleting), url, path: path, cancel: cancel) { try FileManager.default.removeItem(at: $0) }
  }

  /// Whether the path is an existing file (not a folder), for the instructions loader.
  func isFile(_ path: String, cancel: CancelFlag = CancelFlag()) -> Bool {
    guard let kind = (try? locate(path, cancel: cancel))?.kind else { return false }
    return kind != .typeDirectory
  }

  func isDirectory(_ path: String, cancel: CancelFlag = CancelFlag()) -> Bool {
    (try? locate(path, cancel: cancel))?.kind == .typeDirectory
  }

  // MARK: Helpers

  /// The item's type, without following a link; nil when there is nothing there.
  static func kind(of url: URL) -> FileAttributeType? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
    return attributes[.type] as? FileAttributeType
  }

  private enum Coordination {
    case reading(NSFileCoordinator.ReadingOptions)
    case writing(NSFileCoordinator.WritingOptions)
  }

  /// One coordinated access, so a File Provider (Working Copy) hands the item over; `body` gets
  /// the URL the coordinator gives. A Stop shows as `.cancelled`, any other failure as `.failed`
  /// (a `Failure` thrown by `body` stays as it is).
  private func coordinated<T>(
    _ coordination: Coordination, _ url: URL, path: String, cancel: CancelFlag, _ body: (URL) throws -> T
  ) throws -> T {
    try cancel.coordinate { coordinator in
      var result: Result<T, Error>?
      var coordinationError: NSError?
      switch coordination {
      case .reading(let options):
        coordinator.coordinate(readingItemAt: url, options: options, error: &coordinationError) { url in
          result = Result { try body(url) }
        }
      case .writing(let options):
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { url in
          result = Result { try body(url) }
        }
      }
      if let coordinationError {
        let userCancelled = coordinationError.domain == NSCocoaErrorDomain && coordinationError.code == NSUserCancelledError
        if userCancelled || cancel.isCancelled { throw Failure.cancelled }
        throw Failure.failed(path, coordinationError.localizedDescription)
      }
      guard let result else { throw Failure.failed(path, "the file coordinator didn't run.") }
      do { return try result.get() } catch let failure as Failure { throw failure } catch {
        throw Failure.failed(path, error.localizedDescription)
      }
    }
  }
}
