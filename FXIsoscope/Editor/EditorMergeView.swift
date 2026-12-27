import EditorCore
import MicroProtocol
import SwiftUI
import UIKit

/// What the merge view says and tints: pure, so the unit tests cover it.
enum EditorMergeText {
  /// The question, with the disk's modified time when it is known.
  @MainActor static func question(_ merge: EditorMerge) -> String {
    let time = merge.modified.isEmpty ? nil : EditorPresentation.time(merge.modified)
    guard let time else { return "This file changed on the Mac while you were editing it." }
    return "This file changed on the Mac at \(time) while you were editing it."
  }

  /// The disk side's title, as the Mac's: "On disk, 14:03".
  @MainActor static func diskTitle(_ merge: EditorMerge) -> String {
    merge.modified.isEmpty ? "On disk" : "On disk, \(EditorPresentation.time(merge.modified))"
  }

  /// "Difference 2 of 5" (`current` counts from 0).
  static func position(current: Int, count: Int) -> String { "Difference \(current + 1) of \(count)" }

  /// The index after `current` (or before), wrapping, as the Mac's bar steps.
  static func step(_ current: Int, by delta: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return ((current + delta) % count + count) % count
  }

  /// A chosen side's span is green, the other's red; the difference in hand stronger (the
  /// Mac's tints).
  static func colour(chosen: Bool, current: Bool) -> UIColor {
    (chosen ? UIColor.systemGreen : UIColor.systemRed).withAlphaComponent(current ? 0.28 : 0.12)
  }

  /// What one side of a difference shows on a card: the span's whole lines, a few of them.
  struct Card: Equatable {
    /// The lines (without the last line break); nil for an empty span: this side has nothing
    /// at the difference.
    var text: String?
    /// How many more lines the span has than the card shows.
    var hidden = 0
  }

  /// The most lines a card shows.
  static let cardLines = 14
  /// The most characters a card shows.
  static let cardCharacters = 4_000

  /// The card for `span` of `text`: the whole lines it touches.
  static func card(_ text: NSString, span: EditorSpan) -> Card {
    let from = min(max(span.from, 0), text.length)
    let to = min(max(span.to, from), text.length)
    guard to > from else { return Card(text: nil) }
    let start = text.lineRange(for: NSRange(location: from, length: 0)).location
    let end = NSMaxRange(text.lineRange(for: NSRange(location: to - 1, length: 0)))
    var lines = text.substring(with: NSRange(location: start, length: end - start))
      .components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    let hidden = max(0, lines.count - cardLines)
    var shown = lines.prefix(cardLines).joined(separator: "\n")
    if shown.count > cardCharacters { shown = String(shown.prefix(cardCharacters)) + "…" }
    return Card(text: shown, hidden: hidden)
  }

  /// One tinted range of a side-by-side column.
  struct Tint: Equatable {
    var range: NSRange
    var chosen: Bool
    var current: Bool
  }

  /// The place a span tints in a text of `length`: the span itself, or for an empty span (text
  /// only on the other side) the character before the place, else the one after, so a
  /// difference never goes unmarked. Nil in an empty text.
  static func tintRange(_ span: EditorSpan, length: Int) -> NSRange? {
    let from = min(max(span.from, 0), length)
    let to = min(max(span.to, from), length)
    if to > from { return NSRange(location: from, length: to - from) }
    if from > 0 { return NSRange(location: from - 1, length: 1) }
    return length > 0 ? NSRange(location: 0, length: 1) : nil
  }

  /// The tints of one side: `spans` (that side's span of each difference), the choices made
  /// (yours where absent), and the difference in hand.
  static func tints(
    spans: [EditorSpan], side: EditorMerge.Choice, choices: [Int: EditorMerge.Choice],
    current: Int, length: Int
  ) -> [Tint] {
    spans.enumerated().compactMap { index, span in
      guard let range = tintRange(span, length: length) else { return nil }
      return Tint(range: range, chosen: (choices[index] ?? .yours) == side, current: index == current)
    }
  }
}

extension EditorMergeChoices {
  /// Every difference of `merge` to one side (Keep All Mine, Take All from Disk).
  func setAll(_ choice: EditorMerge.Choice, in merge: EditorMerge) {
    for index in merge.differences.indices { set(choice, at: index, in: merge) }
  }

  /// Keep All Mine and Take All from Disk: a merge with differences has them all set (the
  /// writer still says Done); one the process couldn't split into differences is the whole
  /// file's choice, resolved at once.
  func chooseAll(
    _ choice: EditorMerge.Choice, in merge: EditorMerge, document: EditorDocument
  ) {
    if merge.differences.isEmpty {
      _ = document.resolveAll(choice)
    } else {
      setAll(choice, in: merge)
    }
  }
}

/// The merge, for the writer: the file changed on disk while the phone's edits waited. The
/// text is read only meanwhile (the process takes no edits while it merges). The choices and
/// the difference in hand are `EditorMergeChoices`.
///
/// - **Stacked** (the compact size class: the phone): one difference at a time, with
///   "Difference 2 of 5" and previous and next, under it two cards, Mine and On disk, each the
///   differing lines in the text's font, the chosen tinted green and the other red; Keep Mine
///   and Take Disk's for the difference in hand; Done.
/// - **Side by side** (the regular size class: the iPad, as the Mac's): Yours and On disk
///   beside each other, the differences tinted, and a bar of previous, next, Mine and Disk's,
///   Keep All Mine, Take All from Disk and Done.
///
/// SwiftUI's size class chooses, not the device.
struct EditorMergeView: View {
  let document: EditorDocument
  let merge: EditorMerge
  let state: EditorMergeChoices
  @Environment(\.horizontalSizeClass) private var sizeClass

  private var count: Int { merge.differences.count }
  private var choices: [Int: EditorMerge.Choice] { state.choices(in: merge) }
  private var current: Int { count == 0 ? 0 : min(state.current(in: merge), count - 1) }

  private func choice(_ index: Int) -> EditorMerge.Choice { choices[index] ?? .yours }

  var body: some View {
    Group {
      if sizeClass == .regular { sideBySide } else { stacked }
    }
    .background(Color(uiColor: .systemBackground))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-merge")
  }

  // MARK: - Done

  private func done() { _ = document.resolve(choices) }

  private var question: some View {
    Label(EditorMergeText.question(merge), systemImage: "arrow.triangle.merge")
      .font(.footnote)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal)
      .padding(.vertical, 8)
      .background(.bar)
      .accessibilityIdentifier("editor-merge-question")
  }

  // MARK: - Stacked

  private var stacked: some View {
    VStack(spacing: 0) {
      question
      if count > 0 {
        HStack(spacing: 14) {
          stepButton("Previous Difference", "chevron.up", by: -1, id: "editor-merge-previous")
          Text(EditorMergeText.position(current: current, count: count))
            .font(.callout.monospacedDigit())
            .accessibilityIdentifier("editor-merge-position")
          stepButton("Next Difference", "chevron.down", by: 1, id: "editor-merge-next")
          Spacer(minLength: 0)
          Button("Done", action: done)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("editor-merge-done")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        Divider()
        ScrollView {
          VStack(spacing: 12) {
            let difference = merge.differences[current]
            card(
              "Mine", side: .yours, text: document.storage, span: difference.yours,
              id: "editor-merge-mine-card")
            card(
              EditorMergeText.diskTitle(merge), side: .disk, text: merge.disk as NSString,
              span: difference.disk, id: "editor-merge-disk-card")
          }
          .padding()
        }
        Divider()
        HStack(spacing: 12) {
          pick("Keep Mine", .yours, id: "editor-merge-keep-mine")
          pick("Take Disk's", .disk, id: "editor-merge-take-disks")
        }
        .padding()
      } else {
        // No differences to go through (the process can't say where): the whole file.
        VStack(spacing: 12) {
          Text("The file changed on disk.")
            .font(.callout)
          HStack(spacing: 12) {
            Button("Keep Mine") { _ = document.resolveAll(.yours) }
              .buttonStyle(.borderedProminent)
              .accessibilityIdentifier("editor-merge-keep-mine")
            Button("Take Disk's") { _ = document.resolveAll(.disk) }
              .buttonStyle(.bordered)
              .accessibilityIdentifier("editor-merge-take-disks")
          }
        }
        .padding()
        Spacer(minLength: 0)
      }
    }
  }

  private func stepButton(
    _ title: String, _ image: String, by delta: Int, id: String
  ) -> some View {
    Button(title, systemImage: image) {
      state.setCurrent(EditorMergeText.step(current, by: delta, count: count), in: merge)
    }
    .labelStyle(.iconOnly)
    .accessibilityIdentifier(id)
  }

  /// A choice for the difference in hand: the chosen one is filled.
  private func pick(_ title: String, _ side: EditorMerge.Choice, id: String) -> some View {
    let chosen = choice(current) == side
    return Button {
      state.set(side, at: current, in: merge)
    } label: {
      Text(title).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .tint(chosen ? (side == .yours ? Color.green : Color.red) : Color.secondary)
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier(id)
  }

  private func card(
    _ title: String, side: EditorMerge.Choice, text: NSString, span: EditorSpan, id: String
  ) -> some View {
    let content = EditorMergeText.card(text, span: span)
    let chosen = choice(current) == side
    return VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 4) {
        if let lines = content.text {
          Text(lines)
            .font(Font(EditorTextController.font))
            .textSelection(.enabled)
          if content.hidden > 0 {
            Text("… \(content.hidden) more lines")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        } else {
          Text("Nothing here")
            .font(.callout.italic())
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(
        Color(uiColor: EditorMergeText.colour(chosen: chosen, current: true)),
        in: RoundedRectangle(cornerRadius: 8))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(id)
  }

  // MARK: - Side by side

  private var sideBySide: some View {
    VStack(spacing: 0) {
      question
      HStack(spacing: 0) {
        column(
          "Yours", text: document.storage, spans: merge.differences.map(\.yours), side: .yours,
          id: "editor-merge-yours")
        Divider()
        column(
          EditorMergeText.diskTitle(merge), text: merge.disk as NSString,
          spans: merge.differences.map(\.disk), side: .disk, id: "editor-merge-disk")
      }
      Divider()
      bar
    }
  }

  private func column(
    _ title: String, text: NSString, spans: [EditorSpan], side: EditorMerge.Choice, id: String
  ) -> some View {
    VStack(spacing: 0) {
      Text(title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
      EditorMergeSideText(
        text: text as String,
        tints: EditorMergeText.tints(
          spans: spans, side: side, choices: choices, current: current, length: text.length),
        focus: spans.indices.contains(current)
          ? EditorMergeText.tintRange(spans[current], length: text.length) : nil,
        identifier: id)
    }
  }

  private var bar: some View {
    HStack(spacing: 10) {
      Image(systemName: "arrow.triangle.merge")
        .foregroundStyle(.secondary)
      if count > 0 {
        stepButton("Previous Difference", "chevron.up", by: -1, id: "editor-merge-previous")
        Text(EditorMergeText.position(current: current, count: count))
          .monospacedDigit()
          .accessibilityIdentifier("editor-merge-position")
        stepButton("Next Difference", "chevron.down", by: 1, id: "editor-merge-next")
        Picker(
          "Keep",
          selection: Binding(
            get: { choice(current) }, set: { state.set($0, at: current, in: merge) })
        ) {
          Text("Mine").tag(EditorMerge.Choice.yours)
          Text("Disk's").tag(EditorMerge.Choice.disk)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .accessibilityIdentifier("editor-merge-choice")
      } else {
        Text("The file changed on disk.")
      }
      Spacer()
      Button("Keep All Mine") { state.chooseAll(.yours, in: merge, document: document) }
      .accessibilityIdentifier("editor-merge-keep-all-mine")
      Button("Take All from Disk") { state.chooseAll(.disk, in: merge, document: document) }
      .accessibilityIdentifier("editor-merge-take-all")
      Button("Done", action: done)
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("editor-merge-done")
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }
}

/// One column of the side-by-side merge: a read-only text with its differences tinted, the one
/// in hand scrolled into view.
struct EditorMergeSideText: UIViewRepresentable {
  let text: String
  let tints: [EditorMergeText.Tint]
  let focus: NSRange?
  let identifier: String

  /// What the view shows now, so an update that changes nothing sets nothing.
  final class Coordinator {
    var shown: Shown?
    var focused: NSRange?

    struct Shown: Equatable {
      var text: String
      var tints: [EditorMergeText.Tint]
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = true
    view.font = EditorTextController.font
    view.backgroundColor = .systemBackground
    view.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
    view.accessibilityIdentifier = identifier
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    let shown = Coordinator.Shown(text: text, tints: tints)
    if context.coordinator.shown != shown {
      context.coordinator.shown = shown
      view.attributedText = Self.attributed(text, tints: tints)
    }
    if context.coordinator.focused != focus {
      context.coordinator.focused = focus
      if let focus {
        // After the layout the new text asks for.
        Task { @MainActor [weak view] in
          guard let view, NSMaxRange(focus) <= (view.text as NSString).length else { return }
          view.scrollRangeToVisible(focus)
        }
      }
    }
  }

  /// The text in the editor's font, the tints as background colours.
  static func attributed(_ text: String, tints: [EditorMergeText.Tint]) -> NSAttributedString {
    let result = NSMutableAttributedString(
      string: text,
      attributes: [.font: EditorTextController.font, .foregroundColor: UIColor.label])
    let length = (text as NSString).length
    for tint in tints where NSMaxRange(tint.range) <= length {
      result.addAttribute(
        .backgroundColor,
        value: EditorMergeText.colour(chosen: tint.chosen, current: tint.current),
        range: tint.range)
    }
    return result
  }
}
