import EditorCore
import MacroHarness
import MacsRemoteAPI
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI
import UIKit

/// An editor session's file (the phone editor design, `fx-scopekit/docs/phone-editor-design.md`):
/// the file's text in a text view with colours, find, go to line and the caret's place, read
/// from the editor process on the Mac under the microspace's rules.
///
/// - **Opening** attaches and asks for the file (`editor-refresh`), as the viewer does.
/// - **Reading and writing.** A view that isn't the writer shows the text read only, says so,
///   and offers Take Over (one tap, no confirmation), which makes it the writer: the text turns
///   editable and the keyboard comes up (`EditorTextController`). A file opened from the phone
///   with no editor open is the writer from the first frame. The Mac's Take Over hands the
///   role back: the keyboard goes down, and a quiet line says so for a moment.
/// - **The status** (`PhoneEditorStatus`) is the document's (Edited, Saved), and "Not saved"
///   while the link is down with steps waiting. "Your last edit wasn't kept" stays until
///   acknowledged.
/// - **A merge** (the file changed on disk under unsaved edits) asks the writer, over the text,
///   difference by difference (`EditorMergeView`: stacked cards at the compact width, side by
///   side at the regular, as the size class says), with Keep All Mine and Take All from Disk in
///   the menu; a reader sees that the writer is merging. The text view stays alive under it.
/// - **The iPad's menu bar** has the editor's commands (`EditorCommands`), published from here
///   as a focused scene value; the tab arrows and ending tags are drawn at the regular width.
///   Find's replace is offered to the writer at the regular width or with a hardware keyboard.
/// - **The cursor's file** is noted for the editor chip on a message (`HarnessEditorFocus`).
/// - **A state that isn't `ok`** (not allowed, not a text file, too large, gone) says why in
///   the text's place; for the ones a viewer can answer, Open in Viewer opens one.
/// - **Leaving** detaches and nothing more: the editor stays open. Only Close Editor, in
///   the menu (or a swipe on its row), closes it, for everyone (`stop`).
/// - **A file session** (the editor has an agent, asleep or awake) has the viewer's switch:
///   Conversation (the agent's transcript and input, as a folder agent's) and File (the
///   text); its shells are rows under the editor's in the tree, each with its own screen.
///   An agent already awake shows its catch-up; an asleep one wakes on the first line.
struct HarnessEditorScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  @Environment(\.dismiss) private var dismiss
  let ref: HarnessEditorRef

  @State private var watch: HarnessEditorWatch?
  @State private var failure: String?
  @State private var opening = false
  @State private var shownMicrospace: String?
  @State private var controller = EditorTextController()
  /// The merge's choices and the difference in hand (reset by the model when the merge changes).
  @State private var mergeChoices = EditorMergeChoices()
  @Environment(\.horizontalSizeClass) private var sizeClass
  /// The quiet "The Mac took over" line, shown a moment after the role goes to a reader.
  @State private var tookOver = false
  /// Whether the remembered caret place has been put back (once, when the text first shows).
  @State private var placeRestored = false
  @State private var tookOverTask: Task<Void, Never>?
  /// The switch of a file with an agent attached: its agent's transcript, or the file.
  enum FilePane: String { case transcript, file }

  /// The pane shown, kept on `AppState` as the viewer's is, for a window switched back to.
  private var filePane: FilePane {
    get {
      state.filePanes.pane(pairingID: ref.pairingID, session: ref.session).flatMap(FilePane.init(rawValue:))
        ?? .file
    }
    nonmutating set { state.filePanes.remember(newValue.rawValue, pairingID: ref.pairingID, session: ref.session) }
  }

  /// How long the "The Mac took over" line stays.
  static let tookOverTime: Duration = .seconds(4)

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  /// The watch the connection holds for this session now.
  private var current: HarnessEditorWatch? { harness?.editors[ref.session] }

  private var summary: HarnessSessionSummary? { harness?.summary(ref.session) }

  /// The file, relative to its microspace's root.
  private var path: String? {
    if let path = summary?.path { return path }
    if let path = watch?.document.path, !path.isEmpty { return path }
    return nil
  }

  /// The file's name, as its row shows it.
  private var title: String { path.map { ($0 as NSString).lastPathComponent } ?? "Editor" }

  /// The microspace holding the file (the summary's, never the session's location, which is
  /// the file's folder), as last known.
  private var microspace: String {
    summary?.microspace ?? shownMicrospace ?? harness?.sessions.first { $0.session == ref.session }?.location ?? "."
  }

  /// The running agent attached to this file (item 084222, `AttachedAgent`): the screen
  /// shows its own session, as any agent's.
  private var agentSession: HarnessSessionID? {
    guard let path else { return nil }
    return harness?.attachedAgent(toFile: path, microspace: microspace)
  }

  /// The file's folder within its microspace, as a row shows a working directory.
  private var folder: String? {
    guard let path else { return nil }
    let folder = (path as NSString).deletingLastPathComponent
    return folder.isEmpty ? nil : folder + "/"
  }

  var body: some View {
    chrome(mainArea)
  }

  /// The banners, then the editor, or a file session's switch and its panes.
  private var mainArea: some View {
    VStack(spacing: 0) {
      if let watch {
        if watch.hasEnded {
          banner("This editor was closed.", systemImage: "xmark.circle")
        } else if let problem = watch.problem {
          banner(problem, systemImage: "exclamationmark.triangle")
        }
        if agentSession != nil { filePanePicker }
        panes(watch)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .overlay {
      if opening { ProgressView("Opening…") }
    }
  }

  /// The editor itself: its strips, the text (or the merge over it) and the footer.
  private func editorColumn(_ watch: HarnessEditorWatch) -> some View {
    VStack(spacing: 0) {
      if let banner = EditorBanner(watch.document) {
        EditorBannerStrip(
          banner: banner, takeOver: { watch.document.takeOver() },
          save: { watch.document.save() })
      }
      if watch.document.lostEdits {
        EditorLostEditsStrip { watch.document.acknowledgeLostEdits() }
      }
      if tookOver {
        EditorQuietNote(text: PhoneEditorStatus.tookOver)
      }
      if controller.find.isShown, writerMerge == nil {
        EditorFindBar(find: controller.find, canReplace: canReplace)
      }
      if controller.jump.isShown, writerMerge == nil {
        EditorJumpBar(jump: controller.jump) { controller.goToEntry() }
      }
      ZStack {
        content(watch)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .id(ObjectIdentifier(watch))  // a new watch is another editor
          .accessibilityHidden(writerMerge != nil)
        if let merge = writerMerge {
          EditorMergeView(document: watch.document, merge: merge, state: mergeChoices)
        }
      }
      if watch.document.hasText { footer(watch.document) }
    }
  }

  /// Conversation, File, as the viewer's.
  private var filePanePicker: some View {
    Picker("Show", selection: Binding(get: { filePane }, set: { filePane = $0 })) {
      Text("Conversation").tag(FilePane.transcript)
      Text("File").tag(FilePane.file)
    }
    .pickerStyle(.segmented)
    .padding(.horizontal)
    .padding(.vertical, 6)
    .accessibilityIdentifier("file-session-pane")
  }

  /// The editor, and for a file with an agent attached its agent's transcript, both mounted
  /// (the other hidden), so each keeps its place. The editor is always at the same place in
  /// the tree, so an agent found late doesn't rebuild it; another agent session (a restart)
  /// is a new agent screen.
  private func panes(_ watch: HarnessEditorWatch) -> some View {
    let agent = agentSession
    let showsFile = agent == nil || filePane == .file
    return ZStack {
      editorColumn(watch)
        .opacity(showsFile ? 1 : 0)
        .allowsHitTesting(showsFile)
        .accessibilityHidden(!showsFile)
      if let agent {
        HarnessAgentScreen(
          ref: HarnessSessionRef(pairingID: ref.pairingID, session: agent),
          inFile: true, showsChrome: !showsFile)
        .id(agent)
        .opacity(showsFile ? 0 : 1)
        .allowsHitTesting(!showsFile)
        .accessibilityHidden(showsFile)
      }
    }
    // The hidden editor must not keep the keyboard: typing would edit the file unseen.
    .onChange(of: filePane) { _, pane in
      guard pane != .file else { return }
      UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
  }

  /// The screen's title, toolbar, life cycle and alerts.
  private func chrome(_ content: some View) -> some View {
    content
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .onChange(of: summary?.microspace, initial: true) { _, microspace in
        if let microspace { shownMicrospace = microspace }
      }
      .toolbar {
        ToolbarItem(placement: .principal) {
          SessionHeader(
            title: title, heading: SessionHeaderText.heading(microspace, on: harness),
            state: headerState, workdir: folder
          )
          // Two buttons at the right (Options, Shared Windows).
          .centredInTheBar(sideRoom: SessionHeader.sideRoom + 44)
        }
        // The Conversation pane's Options are its agent's (`showsChrome`, fa-isos-2).
        if !showsConversation {
          ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
      }
      .task {
        guard let harness else { return }
        watch = harness.watchEditor(ref.session)
      }
      // The Mac took the writer's place: the controller puts the keyboard down; this says so.
      .onChange(of: watch?.document.role) { old, role in
        guard old == .writer, role == .reader else { return }
        tookOverTask?.cancel()
        tookOver = true
        tookOverTask = Task {
          try? await Task.sleep(for: Self.tookOverTime)
          guard !Task.isCancelled else { return }
          tookOver = false
        }
      }
      .onChange(of: controller.selectionVersion) { _, _ in noteFocus() }
      .onChange(of: sizeClass, initial: true) { _, size in controller.setVisuals(size == .regular) }
      .focusedSceneValue(\.editorActions, editorActions)
      // Scroll position memory: the caret goes back where it was, once the text is in the view.
      .onChange(of: watch?.document.hasText == true, initial: true) { _, hasText in
        guard hasText, !placeRestored, let key = placeKey else { return }
        placeRestored = true
        guard let location = state.places.editors.place(for: key) else { return }
        DispatchQueue.main.async { controller.returnTo(location) }
      }
      .onDisappear {
        if placeRestored, let key = placeKey {
          state.places.editors.set(controller.selection.location, for: key)
        }
        // Detached, never stopped: the editor stays open.
        harness?.unwatchEditor(ref.session)
      }
      // The connection replaced the watch (the id names another session now, after
      // FXMacroscope relaunched): the screen starts over with the new one.
      .onChange(of: current.map(ObjectIdentifier.init)) { _, _ in
        if let current, watch != nil, current !== watch { watch = current }
      }
      .alert(
        "Couldn't do that",
        isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(failure ?? "")
      }
  }

  /// The merge waiting for this view's answer: the writer's only (a reader sees a banner).
  private var writerMerge: EditorMerge? {
    guard let document = watch?.document, document.isWriter else { return nil }
    return document.merge
  }

  /// Whether the text takes the writer's edits now.
  private var isWriting: Bool {
    guard let document = watch?.document else { return false }
    return document.isWriter && document.hasText && document.canEdit
  }

  /// Whether Replace is on offer in the find bar.
  private var canReplace: Bool {
    EditorReplaceOffer.isOffered(
      canWrite: isWriting, wide: sizeClass == .regular,
      hardwareKeyboard: EditorReplaceOffer.hasHardwareKeyboard)
  }

  /// The Conversation pane of a file with an agent attached is on show.
  private var showsConversation: Bool { agentSession != nil && filePane != .file }

  /// What the menu bar's Editor menu does on this screen (nil once the editor has ended).
  private var editorActions: EditorActions? {
    guard let watch, !watch.hasEnded else { return nil }
    // The Conversation pane: the text isn't on show.
    if showsConversation { return nil }
    let document = watch.document
    return EditorActions(
      hasText: document.hasText && writerMerge == nil,
      canWrite: isWriting,
      find: {
        controller.jump.hide()
        controller.find.show()
      },
      findAndReplace: {
        controller.jump.hide()
        controller.find.show(replace: true)
      },
      findNext: { Task { await controller.find.next() } },
      findPrevious: { Task { await controller.find.previous() } },
      goToLine: {
        controller.find.hide()
        controller.jump.show()
      },
      indent: { controller.insertTab() },
      outdent: { controller.outdentSelection() },
      save: { document.save() })
  }

  /// The header's state in words; nil while the file shows.
  private var headerState: String? {
    guard let watch else { return "Opening…" }
    if watch.hasEnded { return "Closed" }
    let document = watch.document
    guard document.state != nil else { return document.failure == nil ? "Opening…" : "Error" }
    let status = PhoneEditorStatus.text(document, online: harness?.status == .online)
    return status.isEmpty ? nil : status
  }

  /// Where this file's caret place is kept: the file in its microspace, on this Mac.
  private var placeKey: PlaceKey? {
    path.map { Places.key(ref.pairingID, microspace + ":" + $0) }
  }

  /// Remembers the file and its selection for the editor chip on a message to an agent of the
  /// same microspace (kept after this screen closes: the two are never on screen together).
  private func noteFocus() {
    guard let harness, let document = watch?.document, document.hasText else { return }
    harness.noteEditorFocus(
      document: document, path: path ?? document.path, microspace: microspace,
      selection: controller.selection)
  }

  @ViewBuilder private func content(_ watch: HarnessEditorWatch) -> some View {
    let document = watch.document
    if document.hasText {
      EditorTextView(document: document, controller: controller, path: path ?? document.path)
    } else if let state = document.state, state != .ok {
      notice(state, document: document)
    } else if let failure = document.failure {
      ContentUnavailableView {
        Label("Can't Show This File", systemImage: "exclamationmark.triangle")
      } description: {
        Text(failure)
      }
    } else if watch.hasEnded || watch.problem != nil {
      Color.clear
    } else {
      ProgressView(document.state == nil ? "Opening…" : "Loading…")
    }
  }

  /// What's wrong where no text can be shown, in the process's own words; a file the editor
  /// won't take (not allowed, not text, too large) can still be read in a viewer.
  private func notice(_ state: EditorState, document: EditorDocument) -> some View {
    let notice = EditorPresentation.notice(state, detail: document.detail)
    return ContentUnavailableView {
      Label(notice.title, systemImage: notice.symbol)
    } description: {
      VStack(spacing: 6) {
        if !notice.text.isEmpty { Text(notice.text) }
        if let rule = document.detail.rule {
          Text(rule)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
        }
      }
    } actions: {
      if offersViewer(state) {
        Button("Open in Viewer", systemImage: "doc.text.magnifyingglass") { openInViewer() }
          .buttonStyle(.borderedProminent)
          .disabled(opening)
          .accessibilityIdentifier("editor-open-in-viewer")
      }
    }
    .accessibilityIdentifier("editor-notice")
  }

  private func offersViewer(_ state: EditorState) -> Bool {
    switch state {
    case .refused, .notText, .tooLarge: path != nil
    default: false
    }
  }

  /// The footer: the caret's place, the line endings when they aren't LF, and a note when
  /// the colours are off.
  private func footer(_ document: EditorDocument) -> some View {
    HStack(spacing: 8) {
      Text(controller.caret.position?.text ?? "")
        .accessibilityIdentifier("editor-position")
      if let endings = controller.caret.lineEndings {
        Text(endings)
          .accessibilityIdentifier("editor-line-endings")
      }
      Spacer(minLength: 0)
      if controller.coloursOff {
        Text(EditorColourLimits.note)
          .accessibilityIdentifier("editor-colours-off")
      }
    }
    .font(.caption.monospacedDigit())
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .padding(.horizontal)
    .padding(.vertical, 6)
    .background(.bar)
  }

  private func banner(_ text: String, systemImage: String) -> some View {
    Label(text, systemImage: systemImage)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal)
      .padding(.vertical, 6)
      .background(.bar)
  }

  private var optionsMenu: some View {
    // Greyed out once the editor has ended, not gone ("grey out, don't hide").
    let ended = watch?.hasEnded != false
    let hasText = watch?.document.hasText == true
    return Menu("Options", systemImage: "ellipsis.circle") {
      Button("Find", systemImage: "magnifyingglass") {
        controller.jump.hide()
        controller.find.show()
      }
      .disabled(ended || !hasText || writerMerge != nil)
      Button("Go to Line", systemImage: "arrow.right.to.line") {
        controller.find.hide()
        controller.jump.show()
      }
      .disabled(ended || !hasText || writerMerge != nil)
      if let merge = writerMerge, !ended {
        Button("Keep All Mine", systemImage: "person.crop.circle") {
          if let document = watch?.document {
            mergeChoices.chooseAll(.yours, in: merge, document: document)
          }
        }
        .accessibilityIdentifier("editor-merge-menu-keep-all-mine")
        Button("Take All from Disk", systemImage: "externaldrive") {
          if let document = watch?.document {
            mergeChoices.chooseAll(.disk, in: merge, document: document)
          }
        }
        .accessibilityIdentifier("editor-merge-menu-take-all")
      }
      Button("Reload", systemImage: "arrow.clockwise") { watch?.document.refresh() }
        .disabled(ended)
      Button("Close Editor", systemImage: "xmark", role: .destructive) { close() }
        .disabled(ended)
    }
    .accessibilityIdentifier("editor-options")
  }

  /// Close Editor: the one thing that closes it, for everyone watching (`stop`, never
  /// `stop-agent`: `HarnessConnection.close`).
  private func close() {
    guard let harness else { return }
    Task {
      if let text = await harness.close(ref.session) {
        failure = text
      } else {
        dismiss()
      }
    }
  }

  /// A viewer on the same file, for what the editor won't take.
  private func openInViewer() {
    guard let harness, let path, !opening else { return }
    let name = (path as NSString).lastPathComponent
    opening = true
    Task {
      let result = await harness.openViewer(location: microspace, path: path)
      opening = false
      switch result {
      case .success(let session):
        actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = "Couldn't open “\(name)”: \(failure.message)"
      }
    }
  }
}
