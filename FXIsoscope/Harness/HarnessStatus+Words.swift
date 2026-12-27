import Foundation
import MacroHarness

extension HarnessConnection.Status {
  /// The words for the status, in the terms the user can act on.
  var explanation: String {
    switch self {
    case .connecting: "Connecting…"
    case .online: "Connected."
    case .reconnecting(let why): "\(why) Reconnecting…"
    case .unauthorized:
      "The harness refused the pairing token. Share the window again on the Mac and scan "
        + "its new QR code."
    case .notHarness:
      "No harness answered there. Is the window still shared?"
    case .incompatible(let version):
      "The harness speaks protocol version \(version); this FXIsoscope doesn't know it. "
        + "Update FXIsoscope."
    case .suspended: "Not connected."
    }
  }

  var isOnline: Bool { self == .online }

  /// Stopped for good: only pairing again (or an update) brings it back.
  var isRefused: Bool {
    switch self {
    case .unauthorized, .notHarness, .incompatible: true
    default: false
    }
  }
}

/// A location as the phone shows it: `$/` for the macrospace root, else `$/ms/`; an
/// anonymous harness's folder (an absolute location) by its folder's name, as the Mac
/// shows the "(no macrospace)" window's folders.
enum HarnessLocation {
  static func display(_ location: String) -> String {
    if location.hasPrefix("/") { return URL(fileURLWithPath: location).lastPathComponent }
    return location == "." || location.isEmpty ? "$/" : "$/\(location)/"
  }

  /// A section's heading on the window's list (10 Nov, arch backlog
  /// 20261110035511): the microspace's icon, then its path from the macrospace's root,
  /// with no `$/` and no trailing `/`, the folders above it grey and its own name bold.
  struct Heading: Equatable, Sendable {
    /// The folders on the way down, outermost first; drawn grey.
    let folders: [String]
    /// The microspace's (or folder's, or the macrospace's) own name; drawn bold.
    let name: String
    /// The Mac sidebar's icon for it (`SidebarSymbols`).
    let icon: Icon

    /// The path as it reads: `scopes / fx-isoscope`.
    var text: String { (folders + [name]).joined(separator: Self.separator) }

    static let separator = " / "

    /// A heading's icon (chunkier icons design, 30 Nov 2026, 020944): an SF Symbol, or
    /// the macrospace's own icon of stacked cubes, outlined, which scki draws.
    enum Icon: Equatable, Sendable {
      case symbol(String)
      case macrospace
    }
  }

  /// The Mac sidebar's icons (FXMacroscope's `SidebarSymbols`).
  static let microspaceSymbol = "cube"
  static let folderSymbol = "folder"

  /// A location's heading: the macrospace root (`.`, where the mover runs) by the
  /// macrospace's name and icon; an anonymous harness's folder (absolute) by its name
  /// alone, with the folder icon for a plain folder; any other location, a microspace,
  /// by its path.
  static func heading(_ location: String, folder: HarnessMicrospace?, macrospace: String)
    -> Heading
  {
    if location.hasPrefix("/") {
      return Heading(
        folders: [], name: folder?.displayName ?? display(location),
        icon: .symbol(folder?.plain == true ? folderSymbol : microspaceSymbol))
    }
    let parts = location.split(separator: "/").map(String.init).filter { $0 != "." }
    guard let name = parts.last else {
      return Heading(folders: [], name: macrospace, icon: .macrospace)
    }
    return Heading(folders: Array(parts.dropLast()), name: name, icon: .symbol(microspaceSymbol))
  }
}
