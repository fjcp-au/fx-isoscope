import EditorCore
import Foundation
import MacsShared
import MicroProtocol

/// How a viewer session is named and worded, as FXMacroscope has it (its
/// `ViewerPresentation`; fx-agents-arch's viewer sessions design).
enum ViewerPresentation {
  /// A viewer row's icon, by its file's format.
  static func symbol(_ format: ViewerFormat) -> String {
    switch format {
    case .pdf: "doc.richtext"
    case .image: "photo"
    case .svg: "scribble"
    case .html: "globe"
    case .markdown: "doc.plaintext"
    case .other: "doc"
    }
  }

  /// A file with no viewer format of its own is drawn as plain text when it is text
  /// (`.swift`, `.toml`: `EditorRouting.isText`), else by Quick Look (harmonise isos-8:
  /// every file opens in a viewer now, so source must read as source).
  static func showsPlainText(_ format: ViewerFormat, fileName: String) -> Bool {
    format == .other && EditorRouting.isText(fileName: fileName)
  }

  /// The viewer's Edit item (harmonise isos-8): nil, not shown, where the hub offers no
  /// editors; else whether it is live (greyed for a file an editor can't take).
  static func editEnabled(offersEditors: Bool, fileName: String) -> Bool? {
    guard offersEditors else { return nil }
    return EditorRouting.isText(fileName: fileName)
  }

  /// A size in bytes, as Files words it.
  static func size(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }

  struct Notice: Equatable {
    var title: String
    var symbol: String
    var text: String
    /// For `refused`: the rule that refused the file, as the sandbox words it.
    var rule: String?
  }

  /// What a viewer says in place of the file, for a state that isn't `ok`: why, in the
  /// viewer process's own wording where it gave any.
  static func notice(_ state: ViewerState, detail: ViewerDetail) -> Notice {
    switch state {
    case .ok:
      return Notice(title: "Opening…", symbol: "doc", text: "")
    case .missing:
      // The process says which: "No such file" for one never shown, "File removed" after.
      return Notice(
        title: detail.message ?? "File removed", symbol: "questionmark.folder",
        text: "It shows here when the file is there.")
    case .refused:
      return Notice(
        title: "Not allowed", symbol: "hand.raised",
        text: detail.message ?? "The microspace's rules don't let this file be read.",
        rule: detail.rule.flatMap { $0.isEmpty ? nil : $0 })
    case .tooLarge:
      let sizes: String
      if let size = detail.size, let cap = detail.cap {
        sizes = "It is \(self.size(size)); a viewer shows files up to \(self.size(cap))."
      } else {
        sizes = detail.message ?? "It is over the size a viewer shows."
      }
      return Notice(
        title: "Too large to show", symbol: "arrow.up.left.and.arrow.down.right", text: sizes)
    case .error:
      return Notice(
        title: "Can't Show This File", symbol: "exclamationmark.triangle",
        text: detail.message ?? "")
    }
  }
}

/// A link in a viewer's document, and what following it does.
enum ViewerLink {
  enum Target: Equatable {
    /// A web address (or a `mailto:`): the browser's.
    case web(URL)
    /// Another file of the window: a viewer on it, started with this `location` and `path`.
    case file(location: String, path: String)
  }

  /// The sentence for a link no viewer can open from here.
  static func cannotOpen(_ name: String) -> String {
    "“\(name)” isn't a file a viewer can open from here."
  }

  /// What a `[[wiki link]]` does once the viewer process has answered: open the file it
  /// found, show the sentence for none or several, or (no answer: an older harness) read
  /// the target beside the document as the link did before.
  enum WikiOutcome: Equatable {
    case open(Target)
    case problem(String)
    case nothing
  }

  static func target(
    wiki answer: WikiAnswer, file: String, document path: String, microspace: String,
    anonymous: Bool
  ) -> WikiOutcome {
    switch answer {
    case .file(let found):
      guard let normal = FileLinks.normalised(found) else { return .nothing }
      if anonymous { return .open(.file(location: microspace, path: normal)) }
      guard let rooted = FileLinks.normalised(microspace + "/" + normal) else { return .nothing }
      return .open(.file(location: ".", path: rooted))
    case .missing, .ambiguous:
      return answer.problem(target: file).map(WikiOutcome.problem) ?? .nothing
    case .unanswered:
      let relative = WikiLink.fallbackPath(file)
      let encoded =
        relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? relative
      return target(encoded, document: path, microspace: microspace, anonymous: anonymous)
        .map(WikiOutcome.open) ?? .nothing
    }
  }

  /// What `link`, as written in the document at `path` of `microspace`, opens; nil for
  /// one that opens nothing (another scheme, an absolute path, a path that climbs out).
  ///
  /// A relative link is read from the document's folder. In a macrospace the viewer is
  /// started from the root (`.`), so a link may cross into another microspace (the
  /// harness finds the one holding the file); in a "(no macrospace)" window, whose
  /// locations are absolute, it stays within the document's folder tree.
  static func target(
    _ link: String, document path: String, microspace: String, anonymous: Bool
  ) -> Target? {
    if let url = URL(string: link), let scheme = url.scheme?.lowercased() {
      return ["http", "https", "mailto"].contains(scheme) ? .web(url) : nil
    }
    let bare = link.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init)
    guard let relative = (bare ?? link).removingPercentEncoding, !relative.isEmpty,
      !relative.hasPrefix("/")
    else { return nil }
    let folder = (path as NSString).deletingLastPathComponent
    let inMicrospace = folder.isEmpty ? relative : folder + "/" + relative
    if anonymous {
      guard let file = FileLinks.normalised(inMicrospace) else { return nil }
      return .file(location: microspace, path: file)
    }
    guard let file = FileLinks.normalised(microspace + "/" + inMicrospace) else { return nil }
    return .file(location: ".", path: file)
  }
}

/// The temporary copies of viewers' files, for Quick Look and the share sheet (Open In…):
/// one folder per viewer under the app's temporary directory, holding the file under its
/// own name. The copy is the bytes the viewer session sent.
@MainActor
enum ViewerCopies {
  /// Where the copies go; a test points it elsewhere.
  static var directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("viewers", isDirectory: true)
  /// Copies a run before this one left are cleared before the first is made.
  private static var cleared = false

  /// Writes a viewer's file and says where; nil when it can't be written.
  static func write(_ data: Data, name: String, for viewer: String) -> URL? {
    let files = FileManager.default
    if !cleared {
      cleared = true
      try? files.removeItem(at: directory)
    }
    let folder = directory.appendingPathComponent(viewer, isDirectory: true)
    do {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appendingPathComponent(name.isEmpty ? "file" : name)
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }

  /// A viewer's screen closed: its copy goes.
  static func remove(for viewer: String) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent(viewer, isDirectory: true))
  }
}
