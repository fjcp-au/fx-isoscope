import EditorCore
import Foundation

/// A link tapped in an agent's transcript, and what following it does: the Mac's
/// (FXMacroscope's `TranscriptFileLinks`), on the phone's viewer route. A web address goes
/// to the browser; any other link goes to fx-scopekit's `FileLinks.resolve`, which holds the
/// rule for which file it names (relative, `$/…`, `file:` URL, an absolute path or
/// `$(macrospace)/…` under the window's macrospace `root`, a `..` that stays inside the
/// macrospace). This wraps its answer in a viewer route, read from the macrospace root, as
/// MICA's paths are. A file outside the macrospace (or any, with no root) opens nothing, as
/// on the Mac. A place after the path (`a.swift:42`, `a.md#L42`) is dropped: a viewer opens at the top.
enum TranscriptLink {
  /// What `url`, written in an answer of an agent in `microspace`, opens; nil for nothing.
  /// `root` is the window's macrospace root (from `hello`); nil or empty for none.
  static func target(
    _ url: URL, microspace: String, root: String?, anonymous: Bool
  ) -> ViewerLink.Target? {
    target(url.absoluteString, microspace: microspace, root: root, anonymous: anonymous)
  }

  /// As `target(_:microspace:root:anonymous:)`, from the link as written.
  static func target(
    _ link: String, microspace: String, root: String?, anonymous: Bool
  ) -> ViewerLink.Target? {
    var spec = link.trimmingCharacters(in: .whitespaces)
    guard !spec.isEmpty, !spec.contains("\n") else { return nil }
    if spec.lowercased().hasPrefix("file:") { spec = "file:" + spec.dropFirst("file:".count) }
    if let url = URL(string: spec), let scheme = url.scheme?.lowercased(),
      ["http", "https", "mailto"].contains(scheme)
    {
      return .web(url)
    }
    let base: FileLinks.Base
    if anonymous {
      base = FileLinks.Base(microspace: microspace)
    } else {
      guard let root, !root.isEmpty else { return nil }
      let inRoot = microspace.isEmpty || microspace == "." ? "" : "/" + microspace
      base = FileLinks.Base(microspace: root + inRoot, macrospace: root)
    }
    guard let resolved = FileLinks.resolve(spec, base: base), resolved.inside else { return nil }
    let bound = base.macrospace ?? base.microspace
    let path = String(resolved.path.dropFirst(bound.count + 1))
    return .file(location: anonymous ? microspace : ".", path: path)
  }
}
