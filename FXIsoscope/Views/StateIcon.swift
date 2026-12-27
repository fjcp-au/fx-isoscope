import MacroHarness
import MacsShared
import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI
import UIKit

/// A cog's side as a `@ScaledMetric` gives it: a base in points, scaled with a text style.
/// A `@ScaledMetric` is a view's property wrapper and can't be shared as a value, so views
/// that must draw the same size share one of these and each declares its own wrapper from
/// it (item 131522).
struct CogMetric: Equatable {
  let base: CGFloat
  let textStyle: Font.TextStyle

  /// The side at a Dynamic Type size, as UIKit scales the text style.
  func side(at size: UIContentSizeCategory) -> CGFloat {
    let style: UIFont.TextStyle =
      switch textStyle {
      case .largeTitle: .largeTitle
      case .title: .title1
      case .title2: .title2
      case .title3: .title3
      case .headline: .headline
      case .subheadline: .subheadline
      case .body: .body
      case .callout: .callout
      case .footnote: .footnote
      case .caption: .caption1
      case .caption2: .caption2
      // A style iOS lacks (visionOS's extra-large titles) or a new one: map it, rather
      // than give a wrong side silently.
      default: preconditionFailure("CogMetric: unmapped text style \(textStyle)")
      }
    return UIFontMetrics(forTextStyle: style).scaledValue(
      for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
  }
}

/// Where a row's cog reads its kick: a session's last output tick (item 131522), or a
/// shell's, by its worker id (the output ticks' `workers`, isos-1). The cog reads it in
/// `StateIcon`'s own body, so a tick (up to once a second while agents write) re-runs only
/// the cogs, not the screen that built the rows.
struct CogKick: Equatable {
  let harness: HarnessConnection
  let session: HarnessSessionID?
  /// A shell's worker id: its cog reads the shell's ticks, not the session's.
  var worker: String? = nil

  /// The last tick (`HarnessConnection.lastKick`, or `lastWorkerKick` for a shell); nil
  /// never spins.
  @MainActor var time: Double? {
    if let worker { return harness.lastWorkerKick(worker) }
    return session.flatMap { harness.lastKick($0) }
  }
  /// When the session's open tool call was first seen (`HarnessConnection.toolSince`, item
  /// 140832); nil when none is open.
  @MainActor var toolSince: Double? { session.flatMap { harness.toolSince($0) } }

  /// A shell's kick: its worker's ticks; nil (never spins) for a shell with no worker id (an
  /// older maha), which would otherwise turn on its agent's output.
  static func shell(_ shell: HarnessShell, harness: HarnessConnection, session: HarnessSessionID)
    -> CogKick?
  {
    shell.worker.map { CogKick(harness: harness, session: session, worker: $0) }
  }

  static func == (lhs: CogKick, rhs: CogKick) -> Bool {
    lhs.harness === rhs.harness && lhs.session == rhs.session && lhs.worker == rhs.worker
  }
}

/// A conversation's working directory beside its title (`$/`, `$/docs/`), as the Mac's
/// row shows it: small, grey and monospaced, on the title's line. The title truncates
/// first; a directory too long even for the whole line loses its middle.
struct WorkdirLabel: View {
  let workdir: String

  var body: some View {
    Text(workdir)
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .truncationMode(.middle)
      .layoutPriority(1)
      .accessibilityIdentifier("workdir")
  }
}

/// A row's one state indicator: leading an agent's or a shell's row (isos-3 and isos-4,
/// item 184507), in the status column for a file's agent. An agent's or a shell's row
/// (`row`) draws scopekit's row icon (row icons design, item 232958): a sparkle for an
/// agent, a cog for a shell, in its state's tone and badge; a working one pulses, spins on
/// each `lastKick` or `kick`, its session's output tick (item 131522), and slows to a stop,
/// and a working agent ticks once a tool call has run a second (`kick`'s `toolSince`, item
/// 140832). Without a `row` (the window's connection and no harness) it draws `symbol`,
/// which pulses while `active`; a caller that always passes a `row` (a shell's) leaves
/// `symbol` and `color` at their defaults. The palette is flattened over `background` (a
/// list row's cell by default), and a shell's cog turns at half speed
/// (`SpinnerPhysics.shellSpeed`).
struct StateIcon: View {
  var symbol = "circle.dashed"
  var color: Color = .secondary
  var active = false
  /// In the rows' status column (`RowColumns`), under the microspace rows' + (1.33.0,
  /// The user, 12 Nov: "the same diameter as the plus button circles"): drawn at the +'s text
  /// style, `RowColumns.glyphFont`, so every circle symbol has the + circle's diameter, and
  /// the column (`trailingColumn`) gives the width. Elsewhere (the switcher's card), small.
  var inColumn = false
  /// What the row icon stands for, drawn in place of `symbol`; nil keeps the glyph.
  var row: RowIconState? = nil
  /// The icon's kick: its session's last output tick (`HarnessConnection.lastKick`), on
  /// `RowIcon`'s clock; each change spins it. Nil never spins (a shell's row).
  var lastKick: Double? = nil
  /// Or where to read it, here in this body (a row's; see `CogKick`).
  var kick: CogKick? = nil
  /// What the icon sits on, which the palette is flattened over: a list row's cell
  /// (`rowBackground`) unless the place says otherwise (the window switcher's card's label).
  var background: UIColor? = StateIcon.rowBackground

  /// The column icon: the + circle's diameter at `RowColumns.glyphFont` (body). The
  /// transcript's working line draws its sparkle at the same size (item 131522).
  static let columnCog = CogMetric(base: 20, textStyle: .body)

  /// The icon's side: `columnCog` in the column, the subheadline glyph's elsewhere; both
  /// follow Dynamic Type.
  @ScaledMetric(relativeTo: StateIcon.columnCog.textStyle) private var columnCogSide: CGFloat =
    StateIcon.columnCog.base
  @ScaledMetric(relativeTo: .subheadline) private var smallCogSide: CGFloat = 16

  var body: some View {
    if let row {
      let since = row.ticksOnToolCalls ? kick?.toolSince : nil
      // Still under the UI tests, so a pulse or a tick never keeps the app from idling,
      // as the glyphs' pulse is off there too.
      let icon = { (now: Double) in
        RowIcon(
          look: Self.look(row, toolSince: since, now: now),
          lastKick: lastKick ?? kick?.time,
          size: inColumn ? columnCogSide : smallCogSide, still: DemoScenario.uiTesting,
          background: background, topSpeed: Self.topSpeed(row))
      }
      // Drawn again when a call reaches the threshold, so a long call starts ticking. The
      // icon is one view whatever `since` is, so its spin never restarts; a row with no call
      // open books nothing.
      ToolLookRedraw(toolStartedAt: since, content: icon)
        .frame(width: inColumn ? nil : 20)
      .accessibilityHidden(true)  // the state words beside it say the same
    } else {
      Image(systemName: Self.shown(symbol, inColumn: inColumn))
        .font(inColumn ? RowColumns.glyphFont : .subheadline)
        .foregroundStyle(color)
        .symbolEffect(.pulse, options: .repeating, isActive: active && !DemoScenario.uiTesting)
        .frame(width: inColumn ? nil : 20)
        .accessibilityHidden(true)  // the state words beside it say the same
    }
  }

  /// The symbol drawn: in the column, idle's solid dot would be heavy at the +'s diameter,
  /// so it's a ring of that diameter with the dot inside.
  nonisolated static func shown(_ symbol: String, inColumn: Bool) -> String {
    inColumn && symbol == "circle.fill" ? "circle.inset.filled" : symbol
  }

  /// The background the palette is flattened over: an inset grouped list's row.
  static let rowBackground: UIColor = .secondarySystemGroupedBackground

  /// How fast its motion turns at most: a shell's cog at half speed (item 043152), an
  /// agent's sparkle at full.
  nonisolated static func topSpeed(_ row: RowIconState) -> Double {
    row.isShell ? SpinnerPhysics.shellSpeed : SpinnerPhysics.fullSpeed
  }

  /// A row's look: Holding after turn ticks once its tool call has run
  /// `WorkingToolLook.threshold` (`.tool`); every other look is as its state gives it.
  nonisolated static func look(_ row: RowIconState, toolSince: Double?, now: Double) -> RowIconLook {
    let since = row.ticksOnToolCalls ? toolSince : nil
    return row.look(inToolCall: WorkingToolLook.look(toolStartedAt: since, now: now) == .tool)
  }
}
