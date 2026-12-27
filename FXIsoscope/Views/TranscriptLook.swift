import MicroProtocol
import SwiftUI

// The new look's values (item 142115; backlog 120439's design, FXMacroscope's 020349 values
// adapted to the phone): the palette and sizes the transcript's rows read, in one home. The
// parts with a fill of their own use these colors in light and dark alike, as the Mac does.

enum TranscriptLook {
  // MARK: Palette (020349 "The palette")

  static let cellFill = Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255)
  static let cellStroke = Color.white.opacity(0.15)
  static let tagFill = Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
  static let tagInk = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255)
  static let secondaryInk = Color(red: 0xA0 / 255, green: 0xA0 / 255, blue: 0xA0 / 255)
  static let primaryInk = Color.white
  static let rule = Color.white.opacity(0.15)
  static let yellow = Color(red: 1, green: 0xD6 / 255, blue: 0x0A / 255)
  static let waitingStroke = yellow.opacity(0.6)
  static let humanFill = Color(red: 0x18 / 255, green: 0x3D / 255, blue: 0x62 / 255)
  static let accent = Color(red: 0x0A / 255, green: 0x84 / 255, blue: 1)
  static let clickedFill = Color(red: 0x1A / 255, green: 0x30 / 255, blue: 0x46 / 255)
  static let failedDisc = Color(red: 0xC0 / 255, green: 0, blue: 0x18 / 255)
  static let okDisc = Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255)
  static let spinnerInk = Color(red: 0xC8 / 255, green: 0xC8 / 255, blue: 0xC8 / 255)
  /// The transcript column's background (dark, in both appearances).
  static let columnFill = Color(red: 0x1E / 255, green: 0x1E / 255, blue: 0x1E / 255)

  // MARK: Detail screens' cards (item 142116; 020349's values: cardFill, cardStroke, cardHeadFill)

  static let cardFill = Color(red: 0x2A / 255, green: 0x2F / 255, blue: 0x37 / 255)
  static let cardStroke = Color.white.opacity(0.10)
  static let cardHeadFill = Color(red: 0x34 / 255, green: 0x40 / 255, blue: 0x4E / 255)
  /// A card's head band, and the space between cards.
  static let cardHeadHeight = 32.0
  static let cardGap = 16.0

  // MARK: Metrics

  /// Every cell's corner radius.
  static let cellRadius = 10.0
  /// The space between cells (the Mac's `entryGap`).
  static let entryGap = 8.0
  /// A text cell's padding inside its box (agent's text, bubble).
  static let cellPadding = 12.0
  /// A one-line call's height.
  static let lineHeight = 38.0
  /// The tag's width (the Mac's 118, less for the 390-wide phone).
  static let tagWidth = 110.0
  /// The outline's width.
  static let strokeWidth = 1.0
  /// The column's side padding (the Mac's 16, less for the phone).
  static let columnPadding = 12.0
  /// Baseline to baseline in the agent's text, at the Mac's 13-point text.
  static let lineSpacing = 18.0

  /// The extra space between lines that makes `lineSpacing` at 13 points, scaled with the text
  /// size (the system font's own line height is about 1.19 times its size).
  static func lineSpacingExtra(bodySize: Double) -> Double {
    max(bodySize * (lineSpacing / 13 - 1.19), 0)
  }

  /// A call's result mark: the Mac's tick, cross and spinner. A denied call's mark needs
  /// data the phone's row doesn't carry (`CallDetail` has no denied flag).
  enum ResultMark: Equatable {
    case ok, failed, running, waiting

    /// The call waiting for his answer, as the Mac's `StaticSharedRows.waiting`: running,
    /// an approval open, and the latest call (in a block of several the asking one may
    /// not be, so one call shows the outline and the question mark).
    static func isWaiting(_ call: CallDetail?, approving: Bool, latestEntry: Int?) -> Bool {
      guard let call else { return false }
      return call.running && approving && latestEntry == call.entryID
    }

    /// `failed`: the line says it failed (scopekit's `failure`); `call`: the call's state;
    /// `waiting`: it is the call the open approval is about (`isWaiting`).
    static func of(failed: Bool, call: CallDetail?, waiting: Bool = false) -> ResultMark? {
      if failed || call?.ok == false { return .failed }
      if waiting { return .waiting }
      if call?.running == true { return .running }
      if call?.ok == true { return .ok }
      return nil
    }
  }

  /// The SF Symbol for a call's label (the Mac's `terminal`, `pencil`, `info`, `doc`, `photo`,
  /// `commit` and `mail` icons).
  static func symbol(forLabel label: String) -> String {
    switch label {
    case "edit-file", "write-file", "file-edit": "pencil"
    case "note": "info.circle"
    case "read-file", "file-view", "fetch-url": "doc.text"
    case "read-binary", "chrome-screenshot": "photo"
    case let name where name.hasPrefix("git-"): "arrow.triangle.branch"
    case let name where name.hasPrefix("mail-"): "envelope"
    default: "terminal"
    }
  }
}

/// The grey cell every entry but the user's words sits in: a rounded box with an outline.
struct TranscriptCell<Content: View>: View {
  var fill: Color = TranscriptLook.cellFill
  var stroke: Color = TranscriptLook.cellStroke
  @ViewBuilder var content: Content

  var body: some View {
    content
      // The fill is dark in both appearances, so the text inside is too.
      .environment(\.colorScheme, .dark)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(fill, in: .rect(cornerRadius: TranscriptLook.cellRadius))
      .overlay {
        RoundedRectangle(cornerRadius: TranscriptLook.cellRadius)
          .strokeBorder(stroke, lineWidth: TranscriptLook.strokeWidth)
      }
  }
}

extension View {
  /// The transcript's column: side and vertical padding, the dark background, and the dark
  /// appearance for its text in light mode too (the cells are dark in both).
  func transcriptColumn() -> some View {
    padding(.horizontal, TranscriptLook.columnPadding)
      .padding(.vertical, 10)
      .background(TranscriptLook.columnFill)
      .environment(\.colorScheme, .dark)
  }
}
