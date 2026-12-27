import FXLog
import Foundation
import SwiftUI

/// The Settings section with the switches (145432); the next release removes it.
struct TitleJudderDiagnosticsSection: View {
  @AppStorage(TitleJudderDiagnostics.flagFrozenKey) private var flagFrozen = false
  @AppStorage(TitleJudderDiagnostics.noSafeAreaBarKey) private var noSafeAreaBar = false
  @AppStorage(TitleJudderDiagnostics.pullHeldAtZeroKey) private var pullHeldAtZero = false

  var body: some View {
    Section {
      Toggle("E: title flag never changes", isOn: $flagFrozen)
      Toggle("C: no safe-area bar", isOn: $noSafeAreaBar)
      Toggle("D: strip pull held at 0", isOn: $pullHeldAtZero)
    } header: {
      Text("Diagnostics (145432)")
    } footer: {
      Text(
        "Read when a screen shows: leave it and come back after a change. "
          + "The log is in Files, FXIsoscope, logs.")
    }
  }
}

extension View {
  /// The top `safeAreaBar`, or with `applies` false (switch C) none at all, not an empty one.
  @ViewBuilder func diagnosticSafeAreaBar<Bar: View>(
    applies: Bool, @ViewBuilder bar: () -> Bar
  ) -> some View {
    if applies {
      safeAreaBar(edge: .top, spacing: 0, content: bar)
    } else {
      self
    }
  }
}

/// Switches and a log to find the cause of the macrospace title's judder (145432, design
/// `2026-12-22-145432-isos-title-judder-design-2.md`). All off by default; the screen reads
/// them when it shows. The next release removes them once the log names the cause.
enum TitleJudderDiagnostics {
  /// E: the title flag (and so the strip's fill and its hysteresis) never changes. A and B
  /// (fill, bar colour) are dropped: The user's macrospace has no window colour (145432).
  static let flagFrozenKey = "judder.flagFrozen"
  /// C: no `safeAreaBar`; the strip is the list's first row.
  static let noSafeAreaBarKey = "judder.noSafeAreaBar"
  /// D: the strip's pull offset is held at 0.
  static let pullHeldAtZeroKey = "judder.pullHeldAtZero"

  static let log = FXLog.Logger(category: "title-judder")

  struct Switches: Equatable {
    var flagFrozen = false
    var noSafeAreaBar = false
    var pullHeldAtZero = false

    /// The switches that are on, for the log line: `-` with none.
    var word: String {
      let on = [
        noSafeAreaBar ? "C" : nil, pullHeldAtZero ? "D" : nil, flagFrozen ? "E" : nil,
      ].compactMap { $0 }
      return on.isEmpty ? "-" : on.joined()
    }
  }

  static func current(_ defaults: UserDefaults = .standard) -> Switches {
    Switches(
      flagFrozen: defaults.bool(forKey: flagFrozenKey),
      noSafeAreaBar: defaults.bool(forKey: noSafeAreaBarKey),
      pullHeldAtZero: defaults.bool(forKey: pullHeldAtZeroKey))
  }

  /// One line per scroll change; `direction` is `down` (the offset grew), `up` or `-`.
  static func line(
    screen: String, previousOffset: CGFloat?, offset: CGFloat, liveInset: CGFloat, restInset: CGFloat?,
    collapsed: Bool, filterPull: CGFloat, switches: Switches
  ) -> String {
    let direction = previousOffset.map { offset > $0 ? "down" : offset < $0 ? "up" : "-" } ?? "-"
    return "\(screen) scroll \(direction) offset \(Int(offset)) inset \(Int(liveInset)) rest "
      + "\(restInset.map { String(Int($0)) } ?? "nil") collapsed \(collapsed) "
      + "pull \(Int(filterPull)) switches \(switches.word)"
  }
}
