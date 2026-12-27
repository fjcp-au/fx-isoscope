import EditorCore
import MacsShared
import MicroProtocol
import Observation
import UIKit

@_spi(Plugins) import STTextView
import STPluginNeon
import TreeSitterResource

/// The phone's editor text: one `STTextView` (STTextView 2.4.1) showing an `EditorDocument`'s
/// text, with Neon's colours for the file's language, find, and go to line. The Mac's
/// `EditorTextController` is the model (it owns the same three: `find`, `caret`, `jump`).
///
/// - **The view mirrors the document's storage:** the text is set from `document.text` when
///   the view is made, with the hooks set first; after that the document tells it of every
///   change (`onChanges`, a reader's) and every new reading (`onReplaced`), and neither
///   replaces the whole text: a change is applied in place, a reading as the one range that
///   differs (`EditorTextDiff`), because a whole replace drops the colours for seconds on a
///   big file and puts the scroll back to the top.
/// - **The caret and scroll are kept** across either, as the Mac's fix-up does: the
///   selection moves with the change, and the scroll offset is put back (STTextView moves the
///   caret to the end of an insertion and scrolls to the top).
/// - **Colours** are on for a file of a known language within `EditorColourLimits`, else off
///   (`coloursOff` says so for the footer).
/// - **Read only, until the phone writes:** the text is editable exactly while the document's
///   role is writer, with a text and no merge waiting (`isEditable` follows it, and the keyboard
///   comes up when it turns on, at the last selection); a reader's text never takes the
///   keyboard.
/// - **Typing is the Mac's wiring:** the view's own edit is applied first, then sent as one
///   `EditorChange` through `EditorDocument.edit`; one the document refuses (a text out of
///   step) is taken back by a reading of the document's text. Return keeps the line's indent
///   (`EditorTextEdits.newline`), refused in `shouldChangeTextIn` and made as our own edit. A
///   hardware Tab and ⇧Tab are key commands of the view (`EditorSTTextView`), so they act only
///   while it is the first responder.
/// - **The selection** goes to the document (`select`, 300 ms after it settles) only from the
///   writer's focused view, for the file's conversation.
/// - **The invisible characters** have red bars over the text (`EditorInvisibleBars`); on a
///   wide screen the tabs have arrows and the odd line endings tags (`EditorVisualMarks`).
/// - **Replace** is the writer's edit like any other: the match is replaced through `perform`
///   (so it is sent as one change, and undone as one step with its name).
/// - **The keyboard's commands** (Tab, ⇧Tab; the iPad's menu bar, `EditorCommands`) act on the
///   screen's editor through the same edits.
/// - **The view** is an `EditorSTTextView`: the accessibility of a text field for the writer.
@MainActor
@Observable
final class EditorTextController {
  let find = EditorFind()
  let caret = EditorCaret()
  let jump = EditorJump()

  /// The file has a language, but the text is past the colour limits: the footer says so.
  private(set) var coloursOff = false

  /// The most matches drawn at a time (around the current one); more only slow the layout.
  static let matchWindow = 2_000
  /// How long a landed line stays flashed.
  static let flashDuration: Duration = .milliseconds(900)
  static let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

  @ObservationIgnored private(set) var textView: STTextView?
  @ObservationIgnored private weak var document: EditorDocument?
  @ObservationIgnored private var language: EditorLanguage?
  @ObservationIgnored private var plugin: STPluginIdentifier?
  @ObservationIgnored private var delegate: Delegate?
  @ObservationIgnored private var applying = false
  /// Set while `perform` makes one of our own edits: the text view asks the delegate about
  /// that replacement too, and a Return on an unindented line comes back as the same "\n".
  @ObservationIgnored private var performing = false
  @ObservationIgnored private var matches: [NSRange] = []
  @ObservationIgnored private var current: NSRange?
  @ObservationIgnored private var flashTask: Task<Void, Never>?
  /// The range the change in progress replaces, from `willChangeTextIn` to `didChangeTextIn`.
  @ObservationIgnored private var pending: NSRange?
  @ObservationIgnored private var selectionTask: Task<Void, Never>?
  @ObservationIgnored private var derivedTask: Task<Void, Never>?
  @ObservationIgnored private let bars = EditorInvisibleBars()
  @ObservationIgnored private let marks = EditorVisualMarks()
  /// Whether the tab arrows and ending tags are wanted (the screen sets it from its width).
  @ObservationIgnored private var visualsOn = false

  /// Counts the selection's moves (the screen keeps the selection for the editor chip on a
  /// message, and reads it when this changes).
  private(set) var selectionVersion = 0

  /// The selection debounce: how long it must hold before it is sent up.
  static let selectionDelay: Duration = .milliseconds(300)
  /// How long a typed change waits for its colours, line endings and bars.
  static let derivedDelay: Duration = .milliseconds(300)

  // MARK: - Making the view

  /// Makes the text view for `document`, the file at `path`, and points the document's hooks
  /// and find at it (a view made before replaces the one before).
  func makeView(document: EditorDocument, path: String) -> STTextView {
    detach()
    self.document = document
    language = EditorLanguage(path: path)
    let prose = language?.isProse == true

    let view = EditorSTTextView(frame: .zero)
    view.font = Self.font
    view.textColor = .label
    view.backgroundColor = .systemBackground
    view.isEditable = false
    view.allowsUndo = false
    // Code, not prose: no corrections, capitals or smart punctuation in what is typed.
    view.autocorrectionType = .no
    view.autocapitalizationType = .none
    view.smartQuotesType = .no
    view.smartDashesType = .no
    view.spellCheckingType = .no
    view.onTab = { [weak self] in self?.insertTab() }
    view.onBacktab = { [weak self] in self?.outdentSelection() }
    view.accessibilityIdentifier = "editor-text"  // the hosting SwiftUI modifier doesn't reach it
    view.showsLineNumbers = !prose
    view.highlightSelectedLine = true
    // Chosen once and never toggled: wrapping or numbers changed later glitched the numbers.
    view.isHorizontallyResizable = !prose
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    let delegate = Delegate(self)
    view.textDelegate = delegate
    self.delegate = delegate
    textView = view

    document.onChanges = { [weak self] changes in self?.apply(changes) }
    document.onReplaced = { [weak self] text in self?.replace(with: text) }
    document.onConversationChanges = { [weak self] changes in self?.applyConversation(changes) }
    document.onConversationSelection = { [weak self] span in self?.selectFromConversation(span) }
    connectFind()
    bars.attach(to: view)
    marks.attach(to: view)
    marks.setOn(visualsOn)

    if document.hasText { view.text = document.text }
    updateColours()
    updateCaret()
    let endings = EditorVisuals.endings(document.storage)
    caret.lineEndings = endings.note
    bars.refresh(textView: view, text: document.storage)
    marks.refresh(text: document.storage, endings: endings)
    writingChanged()
    trackWriting()
    return view
  }

  /// The view is going: its hooks stop.
  func detach() {
    flashTask?.cancel()
    selectionTask?.cancel()
    derivedTask?.cancel()
    pending = nil
    if let document {
      document.onChanges = nil
      document.onReplaced = nil
      document.onConversationChanges = nil
      document.onConversationSelection = nil
    }
    bars.detach()
    marks.detach()
    find.text = nil
    textView?.textDelegate = nil
    textView = nil
    delegate = nil
    plugin = nil
    matches = []
    current = nil
  }

  /// Hears the text view's selection and edits (a plain class: the protocol is not
  /// `@MainActor`, and the text view calls it on the main thread).
  private final class Delegate: STTextViewDelegate {
    weak var controller: EditorTextController?
    init(_ controller: EditorTextController) { self.controller = controller }

    func textViewDidChangeSelection(_ notification: Notification) {
      let target = controller
      MainActor.assumeIsolated { target?.selectionChanged() }
    }

    func textView(
      _ textView: STTextView, shouldChangeTextIn affectedCharRange: NSTextRange,
      replacementString: String?
    ) -> Bool {
      let target = controller
      // `NSTextRange` isn't `Sendable`; the text view calls this on the main thread.
      nonisolated(unsafe) let range = affectedCharRange
      return MainActor.assumeIsolated {
        target?.shouldChange(range, replacement: replacementString) ?? true
      }
    }

    func textView(
      _ textView: STTextView, willChangeTextIn affectedCharRange: NSTextRange,
      replacementString: String
    ) {
      let target = controller
      nonisolated(unsafe) let range = affectedCharRange
      MainActor.assumeIsolated { target?.willChange(range) }
    }

    func textView(
      _ textView: STTextView, didChangeTextIn affectedCharRange: NSTextRange,
      replacementString: String
    ) {
      let target = controller
      MainActor.assumeIsolated { target?.didChange(replacement: replacementString) }
    }
  }

  // MARK: - Find

  private func connectFind() {
    find.text = EditorFind.Text(
      string: { [weak self] in self?.document?.text ?? "" },
      selection: { [weak self] in self?.selection ?? NSRange(location: 0, length: 0) },
      select: { [weak self] range in self?.selectFound(range) },
      highlight: { [weak self] matches, _, current in self?.drawMatches(matches, current: current) },
      replace: { [weak self] range, text, name in
        self?.replaceFound(range, with: text, name: name) ?? false
      },
      canEdit: { [weak self] in self?.canWrite ?? false },
      focusText: { [weak self] in
        // Done (or Escape) in find: the writer's caret comes back; a reader's text never
        // takes the keyboard.
        guard let self, self.canWrite else { return }
        _ = self.textView?.becomeFirstResponder()
      })
  }

  /// Whether the text takes the writer's edits now (replace, indent, undo).
  var canWrite: Bool {
    guard let textView, let document else { return false }
    return textView.isEditable && document.canEdit
  }

  /// Replaces a find match as the writer's edit: the match's range is replaced (and selected
  /// afterwards, as the Mac's replace leaves it), as one named undo step. False when the text
  /// takes no edits, or the range no longer fits.
  private func replaceFound(_ range: NSRange, with text: String, name: String) -> Bool {
    guard canWrite, let textView, range.location != NSNotFound,
      NSMaxRange(range) <= viewLength
    else { return false }
    perform(
      EditorTextEdits.Edit(
        range: range, text: text,
        selection: NSRange(location: range.location, length: (text as NSString).length)))
    textView.undoManager?.setActionName(name)
    return true
  }

  /// Turns the tab arrows and ending tags on or off (on at the regular width).
  func setVisuals(_ on: Bool) {
    visualsOn = on
    marks.setOn(on)
  }

  /// What the marks last drew, for the tests.
  var drawnMarks: (arrows: [CGRect], tags: [String]) { marks.drawn }

  // MARK: - The keyboard's commands

  /// The Tab key's edit: spaces to the next tab stop at a caret, an indent of the lines a
  /// selection touches (what a hardware Tab does in the text, `shouldChange`).
  func insertTab() {
    guard canWrite, let document else { return }
    let range = selection
    perform(
      range.length == 0
        ? EditorTextEdits.tab(document.storage, at: range.location)
        : EditorTextEdits.indent(document.storage, range))
  }

  /// Takes one indent off the lines the selection touches (⇧⇥).
  func outdentSelection() {
    guard canWrite, let document else { return }
    perform(EditorTextEdits.outdent(document.storage, selection))
  }

  // Undo and redo (⌘Z, ⇧⌘Z) are the system's Edit menu items, which act on the text view's own
  // undo manager: nothing is added for them.

  /// Go to line: the entry's place is selected and flashed, the bar closes.
  func goToEntry() {
    guard let place = jump.place, let document else { return }
    let landing = EditorPlaces.landing(place, in: document.storage)
    selectFound(landing.select)
    flash(landing.flash)
    jump.hide()
  }

  // MARK: - The text and the selection

  private var storage: NSTextStorage? {
    (textView?.textContentManager as? NSTextContentStorage)?.textStorage
  }

  /// The length of the text as the view holds it.
  private var viewLength: Int { storage?.length ?? 0 }

  /// The selection, or the start when the view has none.
  var selection: NSRange {
    guard let range = textView?.textSelection, range.location != NSNotFound else {
      return NSRange(location: 0, length: 0)
    }
    return EditorSelection.clamped(range, toLength: viewLength)
  }

  private func selectionChanged() {
    guard !applying else { return }
    updateCaret()
    selectionVersion += 1
    scheduleSelectionSend()
  }

  private func updateCaret() {
    guard let document, textView != nil else {
      caret.position = nil
      return
    }
    caret.position = EditorPlaces.position(document.storage, selection: selection)
  }

  /// Selects a find match (or a place), and scrolls it into view if it isn't.
  func selectFound(_ range: NSRange) {
    guard let textView, range.location != NSNotFound, range.length >= 0,
      NSMaxRange(range) <= viewLength
    else { return }
    textView.textSelection = range
    revealIfNeeded(range.location)
  }

  /// Puts the caret back at a remembered place (clamped to the text), and scrolls it into view:
  /// the editor's half of scroll position memory.
  func returnTo(_ location: Int) {
    guard textView != nil, location > 0 else { return }
    selectFound(NSRange(location: min(location, viewLength), length: 0))
  }

  // MARK: - Scrolling to a place

  /// The top of the line holding `location`, in the text view's content coordinates.
  private func lineTop(of location: Int) -> CGFloat? {
    guard let textView else { return nil }
    let layout = textView.textLayoutManager
    guard let at = layout.location(layout.documentRange.location, offsetBy: min(max(location, 0), viewLength))
    else { return nil }
    let after = layout.location(at, offsetBy: 1) ?? at
    guard let range = NSTextRange(location: at, end: after) else { return nil }
    var top: CGFloat?
    layout.enumerateTextSegments(
      in: range, type: .standard, options: [.rangeNotRequired]
    ) { _, frame, _, _ in
      top = frame.minY
      return false
    }
    return top.map { $0 + textView.textContainerInset.top }
  }

  /// The furthest the view scrolls: the end of the content, with the bottom inset (the soft
  /// keyboard's, the home indicator's) below it.
  private var maxOffsetY: CGFloat {
    guard let textView else { return 0 }
    return max(
      0, textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
  }

  /// Scrolls so that the line of `location` is in the middle, unless it is on the screen
  /// already (a margin of two lines is kept from each edge).
  private func revealIfNeeded(_ location: Int) {
    guard let textView, let top = lineTop(of: location) else { return }
    let margin: CGFloat = 44
    let visible = top >= textView.contentOffset.y + margin
      && top <= textView.contentOffset.y + textView.bounds.height - margin * 2
    if visible { return }
    textView.contentOffset = CGPoint(
      x: 0, y: min(max(top - textView.bounds.height / 2, 0), maxOffsetY))
    textView.layoutIfNeeded()
  }

  // MARK: - Drawing the matches

  private static let matchColour = UIColor.systemYellow.withAlphaComponent(0.35)
  private static let currentColour = UIColor.systemOrange.withAlphaComponent(0.65)
  private static let flashColour = StandardBlue.uiColor.withAlphaComponent(0.35)

  /// The text range of the characters of `range`, walking on from `start` (a location and its
  /// offset), so a run of matches costs the distance covered once, not from the top each time.
  private func span(
    _ range: NSRange, from start: (location: NSTextLocation, offset: Int)
  ) -> NSTextRange? {
    guard let layout = textView?.textLayoutManager, range.location >= start.offset,
      let from = layout.location(start.location, offsetBy: range.location - start.offset),
      let to = layout.location(from, offsetBy: range.length)
    else { return nil }
    return NSTextRange(location: from, end: to)
  }

  /// Draws the matches (a window of them around the current one) as background colours in
  /// the layout manager's rendering attributes, as Neon draws its colours.
  private func drawMatches(_ found: [NSRange], current now: NSRange?) {
    matches = found
    current = now
    guard let textView else { return }
    let layout = textView.textLayoutManager
    layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
    guard !found.isEmpty else {
      layout.invalidateRenderingAttributes(for: layout.documentRange)
      return
    }
    let centre = now.flatMap { found.firstIndex(of: $0) } ?? 0
    let first = max(0, centre - Self.matchWindow / 2)
    let last = min(found.count, first + Self.matchWindow)
    var walk = (location: layout.documentRange.location, offset: 0)
    for index in first..<last {
      let range = found[index]
      guard NSMaxRange(range) <= viewLength, let drawn = span(range, from: walk) else {
        continue
      }
      layout.addRenderingAttribute(
        .backgroundColor, value: range == now ? Self.currentColour : Self.matchColour,
        for: drawn)
      walk = (drawn.endLocation, NSMaxRange(range))
    }
    layout.invalidateRenderingAttributes(for: layout.documentRange)
  }

  /// Flashes a landed line, then draws the matches again.
  private func flash(_ range: NSRange) {
    guard let textView, NSMaxRange(range) <= viewLength else { return }
    let layout = textView.textLayoutManager
    let start = (location: layout.documentRange.location, offset: 0)
    guard let lines = span(range, from: start) else { return }
    layout.addRenderingAttribute(.backgroundColor, value: Self.flashColour, for: lines)
    layout.invalidateRenderingAttributes(for: lines)
    flashTask?.cancel()
    flashTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.flashDuration)
      guard !Task.isCancelled, let self else { return }
      self.drawMatches(self.matches, current: self.current)
    }
  }

  // MARK: - Colours

  /// The language's colours, on or off by the limits: the plugin added or removed.
  private func updateColours() {
    guard let textView, let language, let document else {
      coloursOff = false
      return
    }
    let wanted = EditorColourLimits.coloursOn(for: document.storage)
    if language.isProse {
      // Markdown: the editor's own colours, drawn again from the whole text each time.
      Self.paintMarkdown(textView, text: document.storage, on: wanted)
      if coloursOff == wanted { coloursOff = !wanted }
      return
    }
    let colours = wanted ? Self.colourPlugin(for: language) : nil
    if let colours, plugin == nil {
      plugin = textView.addPlugin(colours)
    } else if colours == nil, let id = plugin {
      textView.removePlugin(id)
      plugin = nil
    }
    if coloursOff == wanted { coloursOff = !wanted }  // off exactly when not wanted
  }

  /// Neon's colours for `language`, or nil for prose (Markdown), which the editor colours
  /// itself (`paintMarkdown`): Neon's Markdown grammar aborted the app (an Objective-C
  /// exception in `NSTextLayoutManager.addTemporaryAttribute`, from the plugin's
  /// `applyStyle`). The one place the choice is made, so `EditorGrammarTests` runs what the
  /// editor runs.
  static func colourPlugin(for language: EditorLanguage) -> NeonPlugin? {
    language.isProse ? nil : NeonPlugin(theme: theme, language: language.treeSitter)
  }

  /// Draws a Markdown text's colours (`EditorMarkdownColours`) as foreground rendering
  /// attributes, on the main queue, every range checked against the view's text; or, with
  /// `on` false, takes them off. The find highlights are background attributes: neither
  /// touches the other. Returns how many spans it drew.
  @discardableResult
  static func paintMarkdown(_ textView: STTextView, text: NSString, on: Bool) -> Int {
    let layout = textView.textLayoutManager
    layout.removeRenderingAttribute(.foregroundColor, for: layout.documentRange)
    defer { layout.invalidateRenderingAttributes(for: layout.documentRange) }
    // The view's own length: a text out of step with the document is left plain until the
    // next refresh.
    let length =
      (textView.textContentManager as? NSTextContentStorage)?.textStorage?.length ?? 0
    guard on, text.length == length else { return 0 }
    var drawnCount = 0
    var colours: [EditorMarkdownColours.Kind: UIColor] = [:]
    for kind in EditorMarkdownColours.Kind.allCases {
      colours[kind] = theme.color(forToken: TokenName(kind.token)) ?? .secondaryLabel
    }
    var walk = (location: layout.documentRange.location, offset: 0)
    for span in EditorMarkdownColours.spans(in: text) {
      let range = span.range
      guard range.location >= walk.offset, NSMaxRange(range) <= length,
        let from = layout.location(walk.location, offsetBy: range.location - walk.offset),
        let to = layout.location(from, offsetBy: range.length),
        let drawn = NSTextRange(location: from, end: to)
      else { continue }
      let colour = colours[span.kind] ?? UIColor.secondaryLabel
      layout.addRenderingAttribute(.foregroundColor, value: colour, for: drawn)
      walk = (to, NSMaxRange(range))
      drawnCount += 1
    }
    return drawnCount
  }

  /// Neon's own colours, in the text's monospaced font (the Mac builds its theme the same way).
  private static var theme: Theme {
    var fonts: [String: UIFont] = [:]
    for name in [
      "plain", "boolean", "comment", "constructor", "function.call", "include", "keyword",
      "keyword.function", "keyword.return", "method", "number", "operator", "parameter",
      "punctuation.special", "string", "text.literal", "text.title", "type",
      "variable.builtin", "variable",
    ] {
      fonts[name] = font
    }
    return Theme(colors: Theme.default.colors, fonts: Theme.Fonts(fonts: fonts))
  }

  // MARK: - New text from the document

  /// Runs `edit` (given the selection, returning where it goes) and puts the caret and the
  /// scroll back: a change above the caret moves the caret to the end of the insertion and the
  /// scroll to the top, which is wrong for a view someone is reading.
  ///
  /// The change is not the writer's own, so it is not sent, and (unless `undoable`, the
  /// conversation's) it leaves no undo step: the history goes, as the Mac's does, since an undo
  /// step recorded before it no longer fits the text.
  ///
  /// A view that follows the end (`EditorFollow`: the view scrolled to the bottom) keeps following it when the change grows the text at the end, as a log's tail
  /// does: the scroll goes to the new end instead of back to where it was.
  private func keepingPlace(undoable: Bool = false, _ edit: (NSRange) -> NSRange) {
    guard let textView else { return }
    let before = selection
    let offset = textView.contentOffset
    let lengthBefore = viewLength
    let follows = EditorFollow.follows(offsetY: offset.y, maxOffsetY: maxOffsetY)
    let undo = textView.undoManager
    applying = true
    editReachedEnd = false
    if !undoable { undo?.disableUndoRegistration() }
    let after = edit(before)
    if !undoable {
      undo?.enableUndoRegistration()
      undo?.removeAllActions()
    }
    applying = false
    let toEnd = follows && editReachedEnd && viewLength > lengthBefore
    restore(
      after, offset: toEnd ? CGPoint(x: offset.x, y: .greatestFiniteMagnitude) : offset)
    textChanged()
  }

  /// Whether the edit in progress reached the end of the text it changed: set by `apply` and
  /// `reading`, read by `keepingPlace`.
  private var editReachedEnd = false

  private func restore(_ selection: NSRange, offset: CGPoint) {
    guard let textView else { return }
    textView.textSelection = EditorSelection.clamped(selection, toLength: viewLength)
    put(offset)
    // The text view scrolls to the selection after its layout: put the scroll back again.
    Task { @MainActor [weak self] in self?.put(offset) }
  }

  private func put(_ offset: CGPoint) {
    guard let textView else { return }
    textView.layoutIfNeeded()
    let top = -textView.adjustedContentInset.top
    textView.contentOffset = CGPoint(x: offset.x, y: max(top, min(offset.y, maxOffsetY)))
  }

  /// The reader's changes, applied in place; a change that doesn't fit the view's text
  /// (it has fallen out of step) is made good by a reading of the whole text.
  private func apply(_ changes: [EditorChange], undoable: Bool = false) {
    guard let textView, let document else { return }
    keepingPlace(undoable: undoable) { start in
      var selection = start
      for change in changes {
        let range = NSRange(location: change.from, length: change.to - change.from)
        guard change.from >= 0, change.to >= change.from, NSMaxRange(range) <= viewLength else {
          return reading(document.text, selection: selection)
        }
        if change.to >= viewLength { editReachedEnd = true }
        textView.replaceCharacters(in: range, with: change.text)
        selection = EditorSelection.moved(selection, by: change)
      }
      return selection
    }
  }

  /// A new reading of the whole text (a refresh, the first text): only the range that differs
  /// is replaced.
  private func replace(with text: String) {
    guard textView != nil else { return }
    if viewLength == 0 {
      // The first text: nothing to keep; the colours are put on after it.
      if let id = plugin {
        textView?.removePlugin(id)
        plugin = nil
      }
      textView?.text = text
      textChanged()
      return
    }
    keepingPlace { reading(text, selection: $0) }
  }

  /// Replaces what differs between the view's text and `text`; returns where `selection` goes.
  private func reading(_ text: String, selection: NSRange) -> NSRange {
    guard let textView, let storage else { return selection }
    let old = storage.string as NSString
    guard let difference = EditorTextDiff.change(from: old, to: text as NSString) else {
      return selection
    }
    editReachedEnd = NSMaxRange(difference.range) >= old.length
    textView.replaceCharacters(in: difference.range, with: difference.text)
    return EditorSelection.moved(
      selection,
      by: EditorChange(
        from: difference.range.location, to: NSMaxRange(difference.range), text: difference.text))
  }

  private func textChanged() {
    find.textChanged()
    updateCaret()
    refreshDerived()
  }

  /// What the whole text decides: its colours, its line endings, the invisible bars.
  private func refreshDerived() {
    updateColours()
    guard let document else { return }
    let endings = EditorVisuals.endings(document.storage)
    if caret.lineEndings != endings.note { caret.lineEndings = endings.note }
    if let textView { bars.refresh(textView: textView, text: document.storage) }
    marks.refresh(text: document.storage, endings: endings)
  }

  // MARK: - Writing

  /// Re-reads the document's role when it changes: the observation lasts one change, so
  /// each call arms the next.
  private func trackWriting() {
    guard let document, textView != nil else { return }
    withObservationTracking {
      _ = document.isWriter
      _ = document.hasText
      _ = document.merge
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.textView != nil else { return }
        self.writingChanged()
        self.trackWriting()
      }
    }
  }

  /// Whether the text takes the keyboard now: the writer's, with a text, and no merge waiting
  /// (the merge is asked for first). A text out of step, or in a state that takes no edits, stays
  /// editable but refuses its edits (`shouldChange`), so the keyboard doesn't flicker.
  private var wantsKeyboard: Bool {
    guard let document else { return false }
    return document.isWriter && document.hasText && document.merge == nil
  }

  /// Turns the text editable or read only, and raises the keyboard on the way to editable,
  /// where the selection was last (a role going to reader puts it down; the selection stays).
  private func writingChanged() {
    guard let textView else { return }
    let writing = wantsKeyboard
    guard textView.isEditable != writing else { return }
    textView.isEditable = writing
    textView.allowsUndo = writing
    if writing {
      raiseKeyboard()
    } else {
      selectionTask?.cancel()
      textView.undoManager?.removeAllActions()
    }
  }

  /// The keyboard up, once the view is in a window (a file opened as the writer is, from its
  /// first frame, before the view is shown).
  private func raiseKeyboard(attempts: Int = 20) {
    guard let textView, textView.isEditable else { return }
    if textView.window != nil {
      _ = textView.becomeFirstResponder()
      return
    }
    guard attempts > 0 else { return }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(50))
      self?.raiseKeyboard(attempts: attempts - 1)
    }
  }

  /// Whether the view's change may happen: not while the document refuses edits (a text out
  /// of step, a merge waiting, a state with none). Return and a hardware Tab are made here
  /// as our own edits (the text view's `insertText` can't be overridden), so they come back
  /// through `willChange`/`didChange` as any change does.
  fileprivate func shouldChange(_ range: NSTextRange, replacement: String?) -> Bool {
    if applying || performing { return true }
    guard let document, document.canEdit else { return false }
    guard let textView, let replacement else { return true }
    let affected = NSRange(range, in: textView.textContentManager)
    guard NSMaxRange(affected) <= viewLength else { return false }
    let text: NSString = document.storage
    switch replacement {
    case "\n":
      perform(EditorTextEdits.newline(text, affected))
      return false
    case "\t":
      perform(
        affected.length == 0
          ? EditorTextEdits.tab(text, at: affected.location)
          : EditorTextEdits.indent(text, affected))
      return false
    default:
      return true
    }
  }

  /// Makes `edit` in the view (it is sent as any typed change is), and puts the selection
  /// where it says.
  private func perform(_ edit: EditorTextEdits.Edit) {
    guard let textView, NSMaxRange(edit.range) <= viewLength else { return }
    performing = true
    textView.replaceCharacters(in: edit.range, with: edit.text)
    performing = false
    textView.textSelection = EditorSelection.clamped(edit.selection, toLength: viewLength)
  }

  fileprivate func willChange(_ range: NSTextRange) {
    guard !applying, let textView else { return }
    pending = NSRange(range, in: textView.textContentManager)
  }

  /// A change the view made (typed, pasted, cut, undone): sent as one `EditorChange`. Refused
  /// by the document, the view takes its text back.
  fileprivate func didChange(replacement: String) {
    guard !applying, let range = pending, let document else { return }
    pending = nil
    let change = EditorChange(from: range.location, to: NSMaxRange(range), text: replacement)
    if document.edit([change]) {
      typed()
    } else {
      retake()
    }
  }

  /// A keystroke: find and the caret now, the rest of the text's reading a moment after.
  private func typed() {
    find.textChanged()
    updateCaret()
    derivedTask?.cancel()
    derivedTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.derivedDelay)
      guard !Task.isCancelled else { return }
      self?.refreshDerived()
    }
  }

  /// The view's text goes back to the document's, after the change in progress has ended.
  private func retake() {
    Task { @MainActor [weak self] in
      guard let self, let document = self.document else { return }
      self.replace(with: document.text)
    }
  }

  /// Sends the selection up once it has held for a moment, only from the writer's own
  /// focused view.
  private func scheduleSelectionSend() {
    selectionTask?.cancel()
    guard document?.isWriter == true else { return }
    selectionTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.selectionDelay)
      guard !Task.isCancelled else { return }
      self?.sendSelection()
    }
  }

  private func sendSelection() {
    guard !applying, let document, document.isWriter, textView?.isFirstResponder == true else {
      return
    }
    let range = selection
    document.select(EditorSpan(from: range.location, to: NSMaxRange(range)))
  }

  /// The file's conversation changed the text: in place, as one undo step the writer can
  /// take back ("Conversation Edit").
  private func applyConversation(_ changes: [EditorChange]) {
    let undo = textView?.undoManager
    undo?.beginUndoGrouping()
    apply(changes, undoable: true)
    undo?.endUndoGrouping()
    undo?.setActionName("Conversation Edit")
  }

  /// The file's conversation selected a span: shown, and revealed.
  private func selectFromConversation(_ span: EditorSpan) {
    guard let textView, span.from >= 0, span.to >= span.from, span.to <= viewLength else { return }
    applying = true
    textView.textSelection = NSRange(location: span.from, length: span.to - span.from)
    applying = false
    revealIfNeeded(span.from)
    updateCaret()
  }
}

extension EditorLanguage {
  /// The Tree-sitter grammar of the same name.
  fileprivate var treeSitter: TreeSitterLanguage {
    switch self {
    case .bash: .bash
    case .c: .c
    case .cpp: .cpp
    case .csharp: .csharp
    case .css: .css
    case .go: .go
    case .html: .html
    case .java: .java
    case .javascript: .javascript
    case .json: .json
    case .markdown: .markdown
    case .php: .php
    case .python: .python
    case .ruby: .ruby
    case .rust: .rust
    case .sql: .sql
    case .swift: .swift
    case .toml: .toml
    case .typescript: .typescript
    case .yaml: .yaml
    }
  }
}
