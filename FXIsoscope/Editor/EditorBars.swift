import EditorCore
import MicroProtocol
import SwiftUI

/// Find above the text: the query, "3 of 17", previous and next, and match case. Whole word
/// and regular expression sit behind a second tap (More). The matches and the moves are the
/// shared `EditorFind`'s.
///
/// - **Replace** is a second row, the Mac's two-row bar: the replacement, Replace (this match,
///   then on to the next) and Replace All (one undoable edit). It is offered to the writer on a
///   wide screen or with a hardware keyboard (`canReplace`, `EditorReplaceOffer`): a Replace
///   toggle in the options row, and the menu bar's Find and Replace (⌥⌘F) opens it.
struct EditorFindBar: View {
  @Bindable var find: EditorFind
  /// Whether replacing is on offer now (the writer's, on a wide screen or with a keyboard).
  var canReplace = false
  @State private var more = false
  @FocusState private var focused: Bool
  @FocusState private var replacing: Bool

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField("Find", text: $find.query)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.search)
          .focused($focused)
          .onSubmit { Task { await find.next() } }
          .accessibilityIdentifier("editor-find-field")
        Text(find.error ?? find.status)
          .font(.caption.monospacedDigit())
          .foregroundStyle(find.error == nil ? Color.secondary : Color.red)
          .lineLimit(1)
          .accessibilityIdentifier("editor-find-status")
        Button("Previous", systemImage: "chevron.up") { Task { await find.previous() } }
          .labelStyle(.iconOnly)
          .disabled(find.matches.isEmpty)
          .accessibilityIdentifier("editor-find-previous")
        Button("Next", systemImage: "chevron.down") { Task { await find.next() } }
          .labelStyle(.iconOnly)
          .disabled(find.matches.isEmpty)
          .accessibilityIdentifier("editor-find-next")
        Button("Done") { find.hide() }
          .accessibilityIdentifier("editor-find-done")
      }
      HStack(spacing: 8) {
        option("Aa", "Match case", isOn: find.options.matchCase) { find.toggleMatchCase() }
        if more {
          option("Word", "Whole word", isOn: find.options.wholeWord) { find.toggleWholeWord() }
          option(".*", "Regular expression", isOn: find.options.regex) { find.toggleRegex() }
        }
        Spacer()
        if canReplace {
          Toggle(
            "Replace",
            isOn: Binding(
              get: { find.isReplacing },
              set: { find.show(replace: $0) })
          )
          .toggleStyle(.button)
          .font(.caption.weight(.medium))
          .accessibilityIdentifier("editor-find-replace-toggle")
        }
        Button(more ? "Fewer" : "More") { more.toggle() }
          .font(.caption)
          .accessibilityIdentifier("editor-find-more")
      }
      if find.isReplacing {
        replaceRow
      }
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
    .onChange(of: find.focusRequest, initial: true) { _, _ in focused = true }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-find-bar")
  }

  private var replaceRow: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 10) {
        Image(systemName: "arrow.left.arrow.right")
          .foregroundStyle(.secondary)
        TextField("Replace with", text: $find.replacement)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.done)
          .focused($replacing)
          .onSubmit { Task { await find.replaceCurrent() } }
          .accessibilityIdentifier("editor-replace-field")
        Button("Replace") { Task { await find.replaceCurrent() } }
          .disabled(find.matches.isEmpty || find.replacementError != nil)
          .accessibilityIdentifier("editor-replace-one")
        Button("Replace All") { Task { _ = await find.replaceAll() } }
          .disabled(find.matches.isEmpty || find.replacementError != nil)
          .accessibilityIdentifier("editor-replace-all")
      }
      if let error = find.replacementError {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
          .accessibilityIdentifier("editor-replace-error")
      }
    }
  }

  private func option(
    _ title: String, _ label: String, isOn: Bool, toggle: @escaping () -> Void
  ) -> some View {
    Toggle(
      title,
      isOn: Binding(get: { isOn }, set: { _ in toggle() })
    )
    .toggleStyle(.button)
    .font(.caption.weight(.medium))
    .accessibilityLabel(label)
  }
}

/// Go to line above the text: a line, or a line and a column (`42`, `42:7`, a span `42-50`).
struct EditorJumpBar: View {
  @Bindable var jump: EditorJump
  let go: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "arrow.right.to.line")
        .foregroundStyle(.secondary)
      TextField("Line, or line:column", text: $jump.entry)
        .keyboardType(.numbersAndPunctuation)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .focused($focused)
        .foregroundStyle(jump.isInvalid ? Color.red : Color.primary)
        .onSubmit { if jump.place != nil { go() } }
        .accessibilityIdentifier("editor-jump-field")
      Button("Go", action: go)
        .disabled(jump.place == nil)
        .accessibilityIdentifier("editor-jump-go")
      Button("Cancel") { jump.hide() }
        .accessibilityIdentifier("editor-jump-cancel")
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
    .onChange(of: jump.focusRequest, initial: true) { _, _ in focused = true }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-jump-bar")
  }
}

/// A strip over the text for a state worth saying (`EditorBanner`: this view is a reader's,
/// the writer is merging, the file is gone, the last save failed, the file is read only),
/// with Take Over for a reader and Save Again where saving would help.
struct EditorBannerStrip: View {
  let banner: EditorBanner
  let takeOver: () -> Void
  let save: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: banner.symbol)
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 4) {
        Text(banner.text)
          .font(.footnote)
        if let rule = banner.rule {
          Text(rule)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        if banner == .reader {
          Button("Take Over", systemImage: "hand.raised", action: takeOver)
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .accessibilityIdentifier("editor-take-over")
        }
        if banner.offersSave {
          Button("Save Again", systemImage: "square.and.arrow.down", action: save)
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .accessibilityIdentifier("editor-save-again")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-banner")
  }
}
