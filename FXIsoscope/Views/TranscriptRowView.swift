import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI

// The transcript as scopekit's `TranscriptRows` makes it (7.3.0; UX wave 4, item
// 20261123215721, variant A): The user's words in the bubble, a reply as markdown, everything
// else a grey cell (a tag, details and a result mark), a card for text a call showed (item
// 084235), and a quiet divider for a real event. The rows' choices are scopekit's, shared
// with the Mac; the look (`TranscriptLook`), taps and the long-press menu are the phone's,
// here. The text size comes from the environment (`\.transcriptStyle`).

/// A run of rows: consecutive lines form one group, each its own cell, `TranscriptLook.entryGap`
/// apart like every other row. The group is what the flash highlights and the scroll targets.
/// Any other row stands alone.
struct TranscriptRowGroup: Identifiable, Equatable {
  var rows: [TranscriptRow]
  var id: String { rows[0].id }

  static func groups(_ rows: [TranscriptRow]) -> [TranscriptRowGroup] {
    var groups: [TranscriptRowGroup] = []
    for row in rows {
      if row.isLine, groups.last?.rows.last?.isLine == true {
        groups[groups.count - 1].rows.append(row)
      } else {
        groups.append(TranscriptRowGroup(rows: [row]))
      }
    }
    return groups
  }
}

extension TranscriptRow {
  var isLine: Bool {
    if case .line = kind { true } else { false }
  }

  /// The row's line, nil for any other kind.
  var line: TranscriptLine? {
    if case .line(let line) = kind { line } else { nil }
  }

  /// A call's extra line (its network), whose id carries a suffix (`12.network`): it is not
  /// the entry itself, so its copy is its own text.
  var isExtraLine: Bool {
    entry.map { id != "\($0)" } ?? false
  }
}

/// The rows, grouped: what a transcript screen puts in its column.
struct TranscriptRowsView: View {
  let rows: [TranscriptRow]
  /// For the long-press menu; nil for none (the Nano chat).
  var transcript: MicaTranscript? = nil
  /// Each entry's time (`MicaTranscript.rowTimes`): the menu's title.
  var times: [Int: Date] = [:]
  /// What a tap on a row does, nil for nothing; a compaction's line opens its summary itself.
  var tap: ((TranscriptRow) -> (() -> Void)?)? = nil
  /// Opens the detail screen on an entry's call, from a tool line's long-press menu
  /// (utools-isos-2); nil where there is no detail screen.
  var showCall: ((Int) -> Void)? = nil
  /// Opens the detail screen on the user's message or a compaction's summary, by its entry; nil
  /// where there is none (the Nano chat). Like `showCall`, it lives on the screen, not here.
  var showText: ((Int) -> Void)? = nil
  /// The entry whose group is highlighted for a moment: the call "Show in Transcript" scrolled to.
  var flashed: Int? = nil
  /// The flash is drawn only: VoiceOver hears the call's row itself, and the reveal note
  /// is announced. The UI tests see it as the agent screen's `transcript.flashed`.

  var body: some View {
    ForEach(TranscriptRowGroup.groups(rows)) { group in
      VStack(alignment: .leading, spacing: TranscriptLook.entryGap) {
        ForEach(group.rows) { row in
          TranscriptRowView(
            row: row, transcript: transcript, at: row.entry.flatMap { times[$0] }, tap: tap?(row),
            showCall: showCall, showText: showText)
        }
      }
      .background {
        if let flashed, group.rows.contains(where: { $0.entry == flashed }) {
          RoundedRectangle(cornerRadius: 6)
            .fill(Color.standardBlue.opacity(0.22))
            .padding(-4)
            .transition(.opacity)
            // The UI tests see the flash as `HarnessAgentScreen`'s `transcript.flashed`.
            .accessibilityHidden(true)
        }
      }
      .animation(.easeOut(duration: 0.4), value: flashed)
      .id(group.id)
    }
  }
}

extension TranscriptRowGroup {
  /// The entry a group's id names (`12`, or `12.network` for a call's extra line); nil for a
  /// row that isn't an entry's.
  static func entry(ofID id: String) -> Int? {
    Int(id.split(separator: ".", maxSplits: 1).first ?? "")
  }

  /// The id of the group showing `entryID`: the group holding its row, else the last one
  /// that begins before it (an entry with no row of its own); nil with no groups.
  static func id(showing entryID: Int, in groups: [TranscriptRowGroup]) -> String? {
    if let exact = groups.first(where: { $0.rows.contains { $0.entry == entryID } }) {
      return exact.id
    }
    return groups.last(where: { ($0.rows.first?.entry ?? .max) <= entryID })?.id ?? groups.first?.id
  }
}

/// One row.
struct TranscriptRowView: View {
  let row: TranscriptRow
  var transcript: MicaTranscript? = nil
  var at: Date? = nil
  var tap: (() -> Void)? = nil
  var showCall: ((Int) -> Void)? = nil
  var showText: ((Int) -> Void)? = nil
  @Environment(\.transcriptStyle) private var style
  /// The call whose detail screen is open: its cell is outlined in the accent.
  @Environment(\.openDetailEntry) private var openDetailEntry

  var body: some View {
    switch row.kind {
    case .human(let text, _):
      // The user's words: the blue bubble, right-aligned as on the Mac, no outline.
      // His words only: the editor's context (`context`) moves to the detail screen
      // (142116), as on the Mac.
      let bubble = Text(text).font(style.body).multilineTextAlignment(.trailing)
        .foregroundStyle(TranscriptLook.primaryInk)
        .padding(TranscriptLook.cellPadding)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(TranscriptLook.humanFill, in: .rect(cornerRadius: TranscriptLook.cellRadius))
        .overlay {
          if isOpen {
            RoundedRectangle(cornerRadius: TranscriptLook.cellRadius)
              .strokeBorder(TranscriptLook.accent, lineWidth: 2)
          }
        }
        .environment(\.colorScheme, .dark)
      if let showText, let entry = row.entry {
        Button { showText(entry) } label: { bubble }
          .buttonStyle(.plain)
          .accessibilityHint("Shows the message.")
          .transcriptCopyMenu(row, in: transcript, at: at)
      } else {
        bubble.transcriptCopyMenu(row, in: transcript, at: at)
      }
    case .answer(let markdown):
      // Markdown blocks, the Mac's shared view, with the copy menu on each block. Not
      // selectable: a selectable `Text`'s own long-press would fight the menu.
      // Links are the standard blue (043612): scopekit's run view colours each one, so the
      // answers need no tint (the check passed without it).
      TranscriptCell {
        TranscriptMarkdownBlocks(markdown: markdown) { block, view in
          view.transcriptCopyMenu(row, in: transcript, block: block, at: at)
        }
        .lineSpacing(TranscriptLook.lineSpacingExtra(bodySize: style.bodySize))
        .padding(TranscriptLook.cellPadding)
      }
    case .line(let line):
      lineRow(line)
    case .shown(let label, let shown):
      // Text a call showed the human as it is (item 084235): scopekit's card, open to
      // start with, its header closing and opening it; its links resolve against its base
      // and go on to the screen's `openURL` as `$/` paths, as an answer's do. Its menu's
      // row item is Copy Output, the text alone.
      TranscriptShownCard(label: label, shown: shown)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transcriptCopyMenu(row, in: transcript, at: at)
    case .divider(let words):
      TranscriptEventDivider(words: words)
    }
  }

  @ViewBuilder private func lineRow(_ line: TranscriptLine) -> some View {
    if case .showCompaction(let summary) = line.action, summary.summary != nil, let showText,
      let entry = row.entry
    {
      Button { showText(entry) } label: {
        TranscriptLineView(line: line, call: call, selected: isOpen)
      }
      .buttonStyle(.plain)
      .accessibilityHint("Shows the summary.")
      .transcriptCopyMenu(row, in: transcript, at: at)
    } else if let tap {
      Button(action: tap) {
        TranscriptLineView(line: line, call: call, selected: isOpen, waiting: isWaiting)
      }
        .buttonStyle(.plain)
        .accessibilityHint(Self.hint(line.action))
        .transcriptCopyMenu(row, in: transcript, at: at, showCall: showCall)
    } else {
      TranscriptLineView(line: line, call: call, selected: isOpen, waiting: isWaiting)
        .transcriptCopyMenu(row, in: transcript, at: at, showCall: showCall)
    }
  }

  /// This row's detail screen is open.
  private var isOpen: Bool { !row.isExtraLine && row.entry != nil && row.entry == openDetailEntry }

  /// The call waiting for his answer: still running while an approval is open (142117).
  private var isWaiting: Bool {
    var approving = false
    if case .approve? = transcript?.gate { approving = true }
    return TranscriptLook.ResultMark.isWaiting(
      call, approving: approving, latestEntry: transcript?.latestCall?.entryID)
  }

  /// The call a line is, for its result mark; nil for a call's extra line and any other row.
  private var call: CallDetail? {
    guard !row.isExtraLine, let entry = row.entry else { return nil }
    return transcript?.callDetail(forEntry: entry)
  }

  private static func hint(_ action: TranscriptLine.Action?) -> String {
    switch action {
    case .goToShell: "Shows this command in its shell."
    case .showEarlier: "Shows the earlier entries."
    case .showCallDetails: "Shows the call's arguments and output."
    case .openFile, .showCompaction, nil: "Opens the file."
    }
  }
}

/// A `TranscriptLine` as a cell (the new look): a grey tag with the call's icon and name,
/// its details in the secondary color (a path cut in its middle, anything else at its end),
/// and its result mark at the right (`TranscriptLook.ResultMark`). A call that ran outside
/// the sandbox has a yellow triangle on its icon. A problem line's details are red.
/// - **Height:** 38 points at least, so a larger text size grows the cell.
/// - **One command:** a line holds one command, so it has no rule between commands; scopekit
///   gives a call's network as its own lines.
struct TranscriptLineView: View {
  let line: TranscriptLine
  /// The call this line is, when it is a call's own line: its state sets the mark.
  var call: CallDetail? = nil
  /// Its detail screen is open: the outline is the accent's.
  var selected = false
  /// The call the open approval is about: the Mac's thin yellow outline (142117).
  var waiting = false
  @Environment(\.transcriptStyle) private var style

  private var stroke: Color {
    selected ? TranscriptLook.accent : waiting ? TranscriptLook.waitingStroke : TranscriptLook.cellStroke
  }

  var body: some View {
    TranscriptCell(stroke: stroke) {
      HStack(spacing: 0) {
        tag
        Text(details)
          .font(style.secondary)
          .foregroundStyle(line.isProblem ? TranscriptStyle.Tone.problem.color : TranscriptLook.secondaryInk)
          .lineLimit(1)
          .truncationMode(line.cut == .middle ? .middle : .tail)
          .padding(.horizontal, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
        mark.padding(.trailing, 10)
      }
      .frame(minHeight: TranscriptLook.lineHeight)
      .background(alignment: .leading) { TranscriptLook.tagFill.frame(width: TranscriptLook.tagWidth) }
      .clipShape(.rect(cornerRadius: TranscriptLook.cellRadius))
    }
    .contentShape(.rect)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(line.text)
    .accessibilityValue(waiting ? "Waiting for your approval" : "")
    .accessibilityAddTraits(.isStaticText)
  }

  private var details: String {
    [line.detail, line.reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
  }

  private var tag: some View {
    HStack(spacing: 6) {
      ZStack(alignment: .topLeading) {
        Image(systemName: TranscriptLook.symbol(forLabel: line.label))
          .font(.system(size: 13))
          .frame(width: 14, height: 14)
        if line.unsandboxed {
          // The badge sits at the icon's x + 7, y + 6.
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 8))
            .foregroundStyle(TranscriptLook.yellow)
            .offset(x: 7, y: 6)
        }
      }
      Text(line.label).font(style.secondary).lineLimit(1).truncationMode(.tail)
    }
    .foregroundStyle(TranscriptLook.tagInk)
    .padding(.leading, 10)
    .padding(.trailing, 8)
    .frame(width: TranscriptLook.tagWidth, alignment: .leading)
  }

  @ViewBuilder private var mark: some View {
    switch TranscriptLook.ResultMark.of(failed: line.failure != nil, call: call, waiting: waiting) {
    case .waiting:
      Image(systemName: "questionmark.circle.fill")
        .symbolRenderingMode(.palette)
        .foregroundStyle(.black, TranscriptLook.yellow)
        .font(.system(size: 14))
    case .ok:
      Image(systemName: "checkmark.circle.fill")
        .symbolRenderingMode(.palette)
        .foregroundStyle(TranscriptLook.tagInk, TranscriptLook.okDisc)
        .font(.system(size: 14))
    case .failed:
      Image(systemName: "xmark.circle.fill")
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, TranscriptLook.failedDisc)
        .font(.system(size: 14))
    case .running:
      // Still under the UI tests: a spinner never stops animating, so the app would never
      // idle (the follow tests timed out), as the glyphs' pulse is off there too.
      if DemoScenario.uiTesting {
        Image(systemName: "circle.dotted")
          .font(.system(size: 14))
          .foregroundStyle(TranscriptLook.spinnerInk)
      } else {
        ProgressView().controlSize(.mini).tint(TranscriptLook.spinnerInk)
      }
    case nil:
      EmptyView()
    }
  }
}

/// A real event (`attached 07:52`, `restarted 08:10`, `Thu 26 Nov`): one quiet line with a
/// hairline to its right.
struct TranscriptEventDivider: View {
  let words: String
  @Environment(\.transcriptStyle) private var style

  var body: some View {
    HStack(spacing: TranscriptStyle.innerGap) {
      Text(words)
        .font(style.secondary)
        .transcriptTone(.secondary)
        .fixedSize()
      Color.transcriptHairline.frame(height: 1)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(words)
    .accessibilityAddTraits(.isStaticText)
  }
}
