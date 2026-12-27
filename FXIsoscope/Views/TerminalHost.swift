import ShellMarks
import ShellMarksSwiftTerm
import SwiftTerm
import SwiftUI
import UIKit

/// SwiftTerm's iOS terminal view, fed a `HarnessTerminalWatch`'s bytes: the only file
/// that imports SwiftTerm (the Mac keeps it behind its own `TerminalPane` the same way).
/// SwiftTerm's keyboard accessory gives the keys the iOS keyboard lacks (Esc, Ctrl, Tab,
/// the arrows, `~ | / -`); a tap brings the keyboard up, and the bar's last button puts it
/// away (`adoptHideButton`).
///
/// An agent shell's terminal has the shell margin down its left (`ShellMarginView`, backlog
/// 042445): the terminal and its washes sit in one content view right of it.
///
/// Two layouts:
/// - **Following** (the phone controls the size, or none is known yet): the terminal
///   fills the space beside the margin, and its grid, as SwiftTerm measures it, is the
///   screen's fit, which the watch sends as `resize` while the phone is in control.
/// - **Pinned** (another watcher controls the size): the terminal is drawn at exactly that
///   grid, top-left beside the margin, both scaled down by one scale when they're bigger
///   than the screen. The fit is then what the screen would hold beside the margin, for
///   Take Control.
///
/// The shell's bytes are fed only once the terminal is in a window, laid out, and at the
/// grid it will keep (`attachIfReady`), and the whole screen is redrawn then and each time
/// the pane is shown: bytes fed into a view off screen, or at zero size, mark frames that
/// nobody draws, and the tab stayed blank until Take Control's resize redrew it (backlog
/// 20261123041045; the Mac's twin is in fx-macroscope's hard-won knowledge).
struct TerminalHost: UIViewRepresentable {
  let watch: HarnessTerminalWatch
  /// The grid to pin the terminal at; nil to follow the screen.
  let pinned: HarnessTerminalWatch.Size?
  /// The pane is the one shown (it stays mounted, at opacity 0, while the transcript is).
  var visible = true
  /// It shows one of an agent's shells, so the shell margin is drawn.
  var margin = false

  func makeUIView(context: Context) -> TerminalContainer {
    TerminalContainer(watch: watch, margin: margin)
  }

  func updateUIView(_ view: TerminalContainer, context: Context) {
    view.pin(pinned)
    view.show(visible)
  }

  static func dismantleUIView(_ view: TerminalContainer, coordinator: ()) {
    view.detach()
  }
}

/// Holds the SwiftTerm view and lays it out following or pinned.
final class TerminalContainer: UIView, TerminalViewDelegate {
  // Its scrollback (the default options) must match ShellCommandMarks's headless emulator: command rows are mapped with that one's totalLinesTrimmed.
  let terminal = TerminalView(frame: .zero)
  /// SwiftTerm's emulator inside `terminal`, found once; nil if it couldn't be reached.
  private lazy var emulator: Terminal? = terminal.reflectedTerminal
  /// The screen's text for VoiceOver and the UI tests, over the terminal.
  private let reader = ShellScreenReader()
  /// The watch's bytes reach the terminal (see `attachIfReady`).
  private var fed = false
  /// The pane was last told it is shown.
  private var visible = true
  private weak var watch: HarnessTerminalWatch?
  private var pinned: HarnessTerminalWatch.Size?
  /// The emulator's grid, as it last reported it.
  private var grid: HarnessTerminalWatch.Size?
  /// Which rows of a filtered `run-shell` command the model wasn't sent, and the wash that
  /// dims them; nil if the emulator couldn't be reached.
  private var kinds: ShellRowKinds?
  private var dim: ShellDimView?
  /// The wash that lights a command a transcript row led to.
  private var flash: ShellFlashView?
  /// The shell margin, left of `content`; nil for a terminal that has none.
  private var margin: ShellMarginView?
  /// The terminal, its washes and the reader, right of the margin.
  private let content = UIView()
  private var lastBounds = CGSize.zero
  /// A reveal's next try is queued (see `scheduleReveal`).
  private var revealQueued = false
  /// The row a reveal scrolled to, held for a moment (see `holdReveal`).
  private var heldReveal: (row: Int, until: Date)?
  /// A look for a grid SwiftTerm never reported is queued (see `adoptUnreportedGrid`).
  private var gridCheckQueued = false
  /// The terminal's scrolling, watched so the washes move with it: SwiftTerm's iOS view
  /// scrolls as a scroll view and tells its delegate nothing (`scrolled` is the Mac's).
  private var scrolling: NSKeyValueObservation?
  /// The washes' refresh after a scroll is queued (see `scrolling`).
  private var washQueued = false

  init(watch: HarnessTerminalWatch, margin showsMargin: Bool = false) {
    self.watch = watch
    super.init(frame: .zero)
    clipsToBounds = true
    backgroundColor = terminal.nativeBackgroundColor
    content.clipsToBounds = true
    addSubview(content)
    terminal.terminalDelegate = self
    terminal.layer.anchorPoint = .zero
    content.addSubview(terminal)
    terminal.applyCursorColor()
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TerminalContainer, _) in
      view.terminal.applyCursorColor()
    }
    let emulator = self.emulator
    if let emulator {
      let tagger = ShellRowKinds.attach(to: emulator)
      kinds = tagger
      let wash = ShellDimView(kinds: tagger)
      wash.layer.anchorPoint = .zero
      content.addSubview(wash)
      dim = wash
    }
    if showsMargin {
      let view = ShellMarginView(kinds: kinds, terminalFont: terminal.font)
      view.layer.anchorPoint = .zero
      addSubview(view)
      margin = view
    }
    let flashWash = ShellFlashView()
    flashWash.layer.anchorPoint = .zero
    flashWash.topRow = { [emulator] in emulator?.buffer.yDisp ?? 0 }
    content.addSubview(flashWash)
    flash = flashWash
    reader.layer.anchorPoint = .zero
    reader.screen = { [emulator] in
      guard let emulator else { return nil }
      return (0..<emulator.rows)
        .map { emulator.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
        .joined(separator: "\n")
    }
    content.addSubview(reader)
    // Queued, never run in the callback: SwiftTerm sets its content size holding its
    // terminal lock, UIKit moves the offset inside that call, and the refresh reads the
    // cell size through the same lock, which is not re-entrant (an assertion crash).
    scrolling = terminal.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.queueWashRefresh() }
    }
    for name in [
      UIResponder.keyboardWillChangeFrameNotification,
      UIResponder.keyboardDidChangeFrameNotification,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(keyboardChanged), name: name, object: nil)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not from a nib") }

  func pin(_ size: HarnessTerminalWatch.Size?) {
    guard size != pinned else { return }
    pinned = size
    setNeedsLayout()
  }

  /// The pane is shown or hidden; shown again, the whole screen is drawn afresh (what
  /// arrived while it was hidden may have marked frames that were never drawn).
  func show(_ shown: Bool) {
    guard shown != visible else { return }
    visible = shown
    if shown, fed {
      redrawAll()
      setNeedsLayout()
    }
  }

  func detach() {
    guard fed else { return }
    watch?.output = nil
    watch?.onReveal = nil
  }

  // MARK: Feeding the terminal

  /// The terminal is in a window, laid out, and at the grid it will keep: the pinned one,
  /// else what SwiftTerm measured.
  private var isAtFinalGrid: Bool {
    guard window != nil, bounds.width > 0, bounds.height > 0, let grid else { return false }
    if let pinned { return grid == pinned }
    return true
  }

  /// Connects the watch once the terminal can draw what it is fed: setting `output`
  /// replays the shell's log (or a session's pending bytes) into the emulator at its real
  /// grid, so the screen and `ShellCommandMarks`' rows agree, and then the whole screen is
  /// drawn. Until then the watch keeps the bytes.
  private func attachIfReady() {
    guard !fed, let watch else { return }
    guard isAtFinalGrid else {
      adoptUnreportedGrid()
      return
    }
    fed = true
    watch.output = { [weak self] data in
      guard let self else { return }
      self.terminal.feed(byteArray: ArraySlice([UInt8](data)))
      self.kinds?.sync()
      self.refreshDim()
    }
    // After the bytes so far are in: a row's reveal waiting for this host runs once laid out.
    watch.onReveal = { [weak self] in self?.scheduleReveal() }
    redrawAll()
    if watch.pendingReveal != nil { scheduleReveal() }
  }

  /// Marks every row for drawing and asks for a frame: a feed's own update range may have
  /// been spent while the view had no window or no size.
  private func redrawAll() {
    emulator?.updateFullScreen()
    terminal.requestRedraw()
    terminal.setNeedsDisplay()
    refreshDim()
    refreshFlash()
  }

  /// SwiftTerm reports a grid only when it changes, so a screen that fits its starting
  /// 80×25 is never reported, and the terminal would never be fed. After SwiftTerm's own
  /// layout pass, a terminal on screen with no grid yet takes the emulator's.
  private func adoptUnreportedGrid() {
    guard grid == nil, !gridCheckQueued, window != nil, bounds.width > 0, bounds.height > 0
    else { return }
    gridCheckQueued = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.gridCheckQueued = false
      self.terminal.layoutIfNeeded()
      guard self.grid == nil, self.window != nil, let emulator = self.emulator else { return }
      self.sizeChanged(source: self.terminal, newCols: emulator.cols, newRows: emulator.rows)
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else { return }
    if fed {
      redrawAll()
      setNeedsLayout()
    } else {
      attachIfReady()
    }
  }

  // MARK: Revealing a command

  /// The terminal is on screen, laid out, and at the grid it will keep (the pinned one,
  /// else whatever SwiftTerm measured), so a buffer line scrolls to where it is meant to.
  private var isReadyToReveal: Bool { fed && isAtFinalGrid }

  /// Tries a waiting reveal after the layout pass in progress (SwiftTerm's own view sizes
  /// its grid in a pass of its own, after this one's). A try that finds the terminal not
  /// ready is made again at the next layout.
  private func scheduleReveal() {
    guard !revealQueued else { return }
    revealQueued = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.revealQueued = false
      self.revealIfReady()
    }
  }

  /// Scrolls the command's first line to the top and flashes its lines.
  private func revealIfReady() {
    guard watch?.pendingReveal != nil, isReadyToReveal else { return }
    guard let rows = watch?.takeReveal() else { return }
    terminal.scrollTo(row: max(0, rows.lowerBound))
    heldReveal = (max(0, rows.lowerBound), Date().addingTimeInterval(Self.revealHold))
    flash?.flash(rows: max(0, rows.lowerBound)..<max(1, rows.upperBound))
    refreshDim()
  }

  /// How long a reveal's row is held against the layout's own scrolling.
  private static let revealHold: TimeInterval = 1.5

  /// A screen just pushed is still settling when its reveal runs: a bounds or inset change
  /// moves the offset to the end, and SwiftTerm then follows the tail again, so the
  /// command's line left the top. For a moment after a reveal, such a move is undone;
  /// a finger on the terminal ends the hold.
  private func holdReveal() {
    guard let held = heldReveal else { return }
    guard Date() < held.until, !terminal.isTracking else {
      heldReveal = nil
      return
    }
    guard let emulator, emulator.buffer.yDisp != held.row else { return }
    terminal.scrollTo(row: held.row)
  }

  // MARK: Hiding the keyboard

  /// SwiftTerm's key bar ends with a `keyboard.chevron.compact.down` button that swaps
  /// the keyboard for its own function-key panel; the user wanted that button to put the
  /// keyboard away (9 Nov). SwiftTerm's bar can't be subclassed or configured, so the
  /// button is found by its action and given ours. The bar rebuilds its buttons on a trait
  /// change (a rotation), so this runs on every keyboard frame change, which also says
  /// whether there's an on-screen keyboard: with only a hardware keyboard the button
  /// hides itself.
  @objc private func keyboardChanged(_ note: Notification) {
    adoptHideButton(shown: SoftwareKeyboard.isOnScreenKeyboard(note))
  }

  private func adoptHideButton(shown: Bool) {
    guard let accessory = terminal.inputAccessoryView else { return }
    for case let button as UIButton in accessory.subviews {
      if button.actions(forTarget: accessory, forControlEvent: .touchDown)?
        .contains("toggleInputKeyboard:") == true
      {
        button.removeTarget(accessory, action: nil, for: .touchDown)
        button.addTarget(self, action: #selector(hideKeyboard), for: .touchUpInside)
        button.accessibilityLabel = "Hide Keyboard"
        button.accessibilityIdentifier = Self.hideButtonID
      }
      if button.accessibilityIdentifier == Self.hideButtonID { button.isHidden = !shown }
    }
  }

  private static let hideButtonID = "hide-keyboard"

  @objc private func hideKeyboard() {
    _ = terminal.resignFirstResponder()
  }

  /// One cell's size in points: the emulator's frame for its grid, divided by the grid.
  /// SwiftTerm keeps its cell size to itself; nil until it has reported a grid.
  private var cellSize: CGSize? {
    guard let grid, grid.cols > 0, grid.rows > 0 else { return nil }
    let frame = terminal.getOptimalFrameSize()
    guard frame.width > 0, frame.height > 0 else { return nil }
    return CGSize(width: frame.width / CGFloat(grid.cols), height: frame.height / CGFloat(grid.rows))
  }

  /// A wash's bounds: the terminal's size, from the origin that puts its rows on the
  /// terminal's as scrolled (`TerminalWash`). Not the terminal's own bounds, whose origin
  /// is its scroll offset (the band of arch backlog 20261123212225).
  private func queueWashRefresh() {
    guard !washQueued else { return }
    washQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      washQueued = false
      holdReveal()
      refreshDim()
      refreshFlash()
    }
  }

  private var washBounds: CGRect {
    let origin = TerminalWash.originY(
      contentOffset: terminal.contentOffset.y, topRow: emulator?.buffer.yDisp ?? 0,
      cellHeight: cellSize?.height ?? 0)
    return CGRect(origin: CGPoint(x: 0, y: origin), size: terminal.bounds.size)
  }

  /// The wash and the margin follow the terminal's frame, scale, grid and scrolling, and are
  /// redrawn.
  private func refreshDim() {
    refreshMargin()
    guard let dim else { return }
    dim.transform = .identity
    dim.bounds = washBounds
    dim.layer.position = .zero
    dim.transform = terminal.transform
    dim.background = terminal.nativeBackgroundColor
    dim.rows = grid?.rows ?? 0
    dim.cellHeight = cellSize?.height ?? 0
    dim.setNeedsDisplay()
  }

  /// The margin follows the terminal's scale, grid and scrolling, as the wash does, at its own
  /// width (it sits left of `content`, so its position is the container's left edge).
  private func refreshMargin() {
    guard let margin else { return }
    margin.transform = .identity
    margin.bounds = CGRect(
      x: 0, y: washBounds.minY, width: margin.width, height: terminal.bounds.height)
    margin.layer.position = .zero
    margin.transform = terminal.transform
    margin.background = terminal.nativeBackgroundColor
    margin.rows = grid?.rows ?? 0
    margin.cellHeight = cellSize?.height ?? 0
    margin.setNeedsDisplay()
  }

  /// The flash (and the reader) follow the terminal's frame, scale and grid, as the wash does.
  private func refreshFlash() {
    reader.transform = .identity
    // The reader draws nothing and holds no subviews (only the screen's text, for
    // VoiceOver and the UI tests), so only its size matters: a zero origin, not the
    // terminal's scroll offset, which a bounds origin would otherwise suggest it uses.
    reader.bounds = CGRect(origin: .zero, size: terminal.bounds.size)
    reader.layer.position = .zero
    reader.transform = terminal.transform
    guard let flash else { return }
    flash.transform = .identity
    flash.bounds = washBounds
    flash.layer.position = .zero
    flash.transform = terminal.transform
    flash.screenRows = grid?.rows ?? 0
    flash.cellHeight = cellSize?.height ?? 0
    flash.setNeedsDisplay()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    defer {
      attachIfReady()
      refreshDim()
      refreshFlash()
      if watch?.pendingReveal != nil { scheduleReveal() }
      holdReveal()
    }
    if bounds.size != lastBounds {
      lastBounds = bounds.size
      kinds?.willResize()
    }
    let marginWidth = margin?.width ?? 0
    if let pinned, let cell = cellSize {
      // Half a point over, so SwiftTerm's own measure (rounding down) lands on the grid.
      let size = CGSize(
        width: cell.width * CGFloat(pinned.cols) + 0.5,
        height: cell.height * CGFloat(pinned.rows) + 0.5)
      // One scale for the margin and the grid together.
      let scale = TerminalMarginLayout.pinnedScale(bounds: bounds.size, grid: size, margin: marginWidth)
      content.frame = TerminalMarginLayout.contentFrame(bounds: bounds.size, margin: marginWidth, scale: scale)
      terminal.transform = .identity
      terminal.bounds = CGRect(origin: .zero, size: size)
      terminal.layer.position = .zero
      terminal.transform = CGAffineTransform(scaleX: scale, y: scale)
      if grid != pinned {
        kinds?.willResize()
        terminal.resize(cols: pinned.cols, rows: pinned.rows)
      }
      let fit = TerminalMarginLayout.fit(bounds: bounds.size, cell: cell, margin: marginWidth)
      watch?.viewFits(rows: fit.rows, cols: fit.cols)
    } else {
      // Following, or pinned before SwiftTerm has measured a cell: fill the space beside the
      // margin; its `sizeChanged` brings the grid (and a second pass pins it).
      content.frame = TerminalMarginLayout.contentFrame(bounds: bounds.size, margin: marginWidth, scale: 1)
      terminal.transform = .identity
      terminal.bounds = CGRect(origin: .zero, size: content.bounds.size)
      terminal.layer.position = .zero
    }
  }

  // MARK: TerminalViewDelegate

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    let first = grid == nil
    grid = HarnessTerminalWatch.Size(rows: newRows, cols: newCols)
    kinds?.didResize()
    kinds?.sync()
    refreshDim()
    refreshFlash()
    if watch?.pendingReveal != nil { setNeedsLayout() }
    if pinned == nil {
      watch?.viewFits(rows: newRows, cols: newCols)
    } else if first {
      setNeedsLayout()
    }
    attachIfReady()
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    watch?.type(Data(data))
  }

  func setTerminalTitle(source: TerminalView, title: String) {
    watch?.title = title.isEmpty ? nil : title
  }

  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  func scrolled(source: TerminalView, position: Double) {
    dim?.setNeedsDisplay()
    margin?.setNeedsDisplay()
    flash?.setNeedsDisplay()
  }

  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
    dim?.setNeedsDisplay()
    margin?.setNeedsDisplay()
  }

  /// Links open in the browser; nothing else is followed.
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased())
    else { return }
    UIApplication.shared.open(url)
  }

  /// A program on the Mac can't read the phone's clipboard (OSC 52), as on the Mac.
  func clipboardRead(source: TerminalView) -> Data? { nil }
}

/// The terminal's visible rows as an accessibility value (SwiftTerm gives its view none on
/// iOS): VoiceOver reads the screen, and the UI tests see what it shows. A plain view over
/// the terminal (same frame and transform, no touches), so XCUITest sees an `other`
/// element (SwiftTerm's view is a scroll view taking text input, whose type isn't certain).
final class ShellScreenReader: UIView {
  /// The visible rows' text, top to bottom.
  var screen: () -> String? = { nil }

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isOpaque = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityIdentifier = "terminal-screen"
    accessibilityLabel = "Terminal"
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var accessibilityValue: String? {
    get { screen() }
    set {}
  }
}
