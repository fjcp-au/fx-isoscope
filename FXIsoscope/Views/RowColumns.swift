import SwiftUI

/// The columns at the right of a harness screen's rows (1.32.0, the user, 12 Nov), so what's
/// there lines up from row to row in every view, on the iPhone and the iPad: the status
/// column (a microspace row's + menu, a file row's agent sparkle; empty on an agent's or a
/// shell's row, which leads with its icon instead) and, after it, the chevron
/// column (a microspace row's fold chevron, a row's › to its screen on the iPhone, empty
/// elsewhere). The system's own › (a `NavigationLink`'s indicator) is hidden, as its place
/// isn't ours to match; `RowChevron` draws it in the chevron column instead. Both widths
/// scale with Dynamic Type alike, and the row's spacing is `RowColumns.spacing`.
enum RowColumns {
  /// The space between the status column and the chevron column, as the rows' `HStack`s.
  static let spacing: CGFloat = 8
  /// The status column's glyphs' text style: the + and the file agents' sparkles alike, so
  /// they're one diameter (1.33.0).
  static let glyphFont = Font.body

  enum Kind {
    case status
    case chevron
  }
}

/// A row's column at the right (`RowColumns`): its content centred in the column's width.
private struct TrailingColumn: ViewModifier {
  let kind: RowColumns.Kind
  @ScaledMetric(relativeTo: .body) private var status: CGFloat = 26
  @ScaledMetric(relativeTo: .body) private var chevron: CGFloat = 14

  func body(content: Content) -> some View {
    content.frame(width: kind == .status ? status : chevron)
  }
}

extension View {
  /// Centres the view in one of the rows' columns at the right (`RowColumns`).
  func trailingColumn(_ kind: RowColumns.Kind) -> some View {
    modifier(TrailingColumn(kind: kind))
  }
}

/// The fixed slots before the status column on an agent's row (item 023946, as the Mac's
/// `RowSlot`): every agent row, a folder's or a file's, draws every slot, in this order and
/// at this width, blank where it has nothing to show, so each mark keeps its column down the
/// list.
///
/// | Slot         | Shows                                                            |
/// | ------------ | ---------------------------------------------------------------- |
/// | `background` | its shells' background commands (gear and count)                 |
/// | `mail`       | mail it hasn't been told about, else its mail-recipient envelope |
/// | `time`       | the idle time                                                    |
enum RowSlot: CaseIterable {
  case background, mail, time

  /// The space between two slots.
  static let spacing: CGFloat = 4
  /// The widest text the time slot shows (`23h`, `now`), in the caption font.
  static let timeSizer = "00m"

  /// The slot's width at the default text size; the time slot's is `timeSizer`'s.
  var width: CGFloat {
    switch self {
    case .background: 28
    case .mail: 18
    case .time: 0
    }
  }
}

/// A slot's width held open whether or not its content draws anything: a clear frame, or for
/// the time slot its widest label, hidden, so a tick never resizes the row. The mail slot is a
/// fixed frame, so neither envelope widens it (the filled one is 17 points wide). Widths scale
/// with Dynamic Type, as `RowColumns`'s do.
private struct RowSlotFrame: ViewModifier {
  let slot: RowSlot
  @ScaledMetric(relativeTo: .body) private var background: CGFloat = RowSlot.background.width
  @ScaledMetric(relativeTo: .body) private var mail: CGFloat = RowSlot.mail.width

  @ViewBuilder func body(content: Content) -> some View {
    switch slot {
    case .time:
      ZStack(alignment: .trailing) {
        Text(RowSlot.timeSizer).font(.caption).monospacedDigit().hidden()
        content
      }
    case .background:
      ZStack {
        Color.clear.frame(width: background, height: 1)
        content
      }
    case .mail:
      content.frame(width: mail)
    }
  }
}

extension View {
  /// The view in its slot (`RowSlot`): centred (the time trailing), at the slot's width
  /// whether or not the view draws anything.
  func rowSlot(_ slot: RowSlot) -> some View {
    modifier(RowSlotFrame(slot: slot))
  }

  /// The slot's laid-out frame, in global coordinates, told to `report` (as it appears and
  /// as it moves): for the tests that check the slots line up. Nil measures nothing.
  @ViewBuilder func reportingFrame(
    of slot: RowSlot, to report: ((RowSlot, CGRect) -> Void)?
  ) -> some View {
    if let report {
      background {
        GeometryReader { geometry in
          Color.clear
            .onAppear { report(slot, geometry.frame(in: .global)) }
            .onChange(of: geometry.frame(in: .global)) { _, frame in report(slot, frame) }
        }
      }
    } else {
      self
    }
  }
}

/// The › of a row that opens a screen on the iPhone, as the system draws a
/// `NavigationLink`'s, in the chevron column. Nothing but the column's space without `shown`.
struct RowChevron: View {
  var shown = true

  var body: some View {
    Image(systemName: "chevron.forward")
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.tertiary)
      .opacity(shown ? 1 : 0)
      .trailingColumn(.chevron)
      .accessibilityHidden(true)
  }
}
