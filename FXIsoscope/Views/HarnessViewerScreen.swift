import MacroHarness
import MacsRemoteAPI
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI

/// A viewer session's file (fx-agents-arch's viewer sessions design): a read-only view of
/// one file of the window, read on the Mac by the viewer process under the microspace's
/// rules and sent through the harness.
///
/// - **Opening** attaches and asks for the file (`viewer-refresh`): attaching to a viewer
///   brings nothing by itself.
/// - **The file** is drawn by its format's viewer: PDFKit, a zoomable image, the shared
///   web view for SVG and HTML, the shared Markdown document view, Quick Look for anything
///   else. A new reading (the file changed on the Mac) redraws in place.
/// - **A state that isn't `ok`** (missing, refused, too large, an error) says why in the
///   file's place, in the process's own wording.
/// - **Leaving** detaches and nothing more: the viewer stays open. Only Close Viewer, in
///   the menu (or a swipe on its row), closes it, for everyone (`stop`).
/// - **Open In…** shares a temporary copy of the bytes shown.
/// - **Edit**, in the menu where the hub offers editors, opens the file's editor (harmonise
///   isos-8: every file opens in a viewer first, as on the Mac).
/// - **Conversation**, in the toolbar of a file with an agent attached, opens that agent's
///   own screen: the running one, else its conversation resumed (isos-1, arch backlog
///   20261203034800; the old in-screen switch is gone).
/// - **A link** in the document to another file opens a viewer on it; a web link opens in
///   the browser.
struct HarnessViewerScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  @Environment(\.openURL) private var openURL
  @Environment(\.dismiss) private var dismiss
  let ref: HarnessViewerRef

  @State private var watch: HarnessViewerWatch?
  @State private var failure: String?
  @State private var sharing: SharedCopy?
  @State private var opening = false
  @State private var shownMicrospace: String?

  /// The agent attached to this file, for the Conversation button: the running one, else
  /// its conversation with no session (`AttachedAgent.target`).
  private var attached: AttachedAgent.Target? {
    guard let path, let harness else { return nil }
    return AttachedAgent.target(
      forFile: path, microspace: microspace,
      running: harness.attachedAgent(toFile: path, microspace: microspace),
      inactive: harness.inactiveConversations)
  }

  struct SharedCopy: Identifiable {
    let url: URL
    var id: URL { url }
  }

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  /// The file's name, as its row shows it.
  private var title: String { path.map { ($0 as NSString).lastPathComponent } ?? "Viewer" }

  /// The watch the connection holds for this session now.
  private var current: HarnessViewerWatch? { harness?.viewers[ref.session] }

  private var summary: HarnessSessionSummary? { harness?.summary(ref.session) }

  /// The file, relative to its microspace's root.
  private var path: String? { summary?.path ?? watch?.document.file?.path }

  /// The microspace holding the file (the summary's, never the session's location, which
  /// is the file's folder), as last known.
  private var microspace: String {
    summary?.microspace ?? shownMicrospace ?? harness?.sessions.first { $0.session == ref.session }?.location ?? "."
  }

  /// Where this file's scroll place is kept: the file in its microspace, on this Mac.
  private var placeKey: PlaceKey? {
    path.map { Places.key(ref.pairingID, microspace + ":" + $0) }
  }

  /// The file's folder within its microspace, as a row shows a working directory.
  private var folder: String? {
    guard let path else { return nil }
    let folder = (path as NSString).deletingLastPathComponent
    return folder.isEmpty ? nil : folder + "/"
  }

  /// The key of this viewer's temporary copies.
  private var copyKey: String { "\(ref.pairingID.uuidString)-\(ref.session)" }

  var body: some View {
    VStack(spacing: 0) {
      if let watch {
        if watch.hasEnded {
          banner("This viewer was closed.", systemImage: "xmark.circle")
        } else if let problem = watch.problem {
          banner(problem, systemImage: "exclamationmark.triangle")
        }
        content(watch)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .id(ObjectIdentifier(watch))  // a new watch is another viewer
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .overlay {
      if opening { ProgressView("Opening…") }
    }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: summary?.microspace, initial: true) { _, microspace in
      if let microspace { shownMicrospace = microspace }
    }
    .toolbar {
      ToolbarItem(placement: .principal) {
        SessionHeader(
          title: title, heading: SessionHeaderText.heading(microspace, on: harness),
          state: SessionHeaderText.viewerState(
            watch?.document.state, ended: watch?.hasEnded == true),
          workdir: folder
        )
        // Three buttons at the right (Open In…, Options, Shared Windows), and Conversation
        // with an agent attached.
        .centredInTheBar(sideRoom: SessionHeader.sideRoom + (attached == nil ? 44 : 88))
      }
      if let attached {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Conversation", systemImage: "bubble.left.and.bubble.right") {
            openConversation(attached)
          }
          .accessibilityIdentifier("viewer-conversation")
          .disabled(opening)
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button("Open In…", systemImage: "square.and.arrow.up") { share() }
          .disabled(watch?.document.file == nil)
      }
      ToolbarItem(placement: .topBarTrailing) { optionsMenu }
    }
    .task {
      guard watch == nil, let harness else { return }
      watch = harness.watchViewer(ref.session)
    }
    .onDisappear {
      // Detached, never stopped: the viewer stays open.
      harness?.unwatchViewer(ref.session)
      ViewerCopies.remove(for: copyKey)
    }
    // The connection replaced the watch (the id names another session now, after
    // FXMacroscope relaunched): the screen starts over with the new one.
    .onChange(of: current.map(ObjectIdentifier.init)) { _, _ in
      if let current, watch != nil, current !== watch { watch = current }
    }
    .sheet(item: $sharing) { copy in
      ShareSheet(url: copy.url)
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

  /// Conversation: opens the attached agent's own screen; one with no session is resumed
  /// first, and one a MICA outside this window holds can't be, so say why.
  private func openConversation(_ target: AttachedAgent.Target) {
    guard let harness, !opening else { return }
    switch target {
    case .running(let session):
      actions.openSession(HarnessSessionRef(pairingID: harness.id, session: session))
    case .inactive(let conversation):
      if conversation.activeElsewhere {
        failure = HarnessRowText.activeElsewhere(conversation)
        return
      }
      opening = true
      Task {
        let result = await harness.resume(conversation)
        opening = false
        switch result {
        case .success(let session):
          actions.openSession(HarnessSessionRef(pairingID: harness.id, session: session))
        case .failure(let failure):
          self.failure = failure.message
        }
      }
    }
  }

  @ViewBuilder private func content(_ watch: HarnessViewerWatch) -> some View {
    let document = watch.document
    switch document.state {
    case nil:
      if let failure = document.failure {
        notice(
          ViewerPresentation.Notice(
            title: "Can't Show This File", symbol: "exclamationmark.triangle", text: failure))
      } else if watch.hasEnded || watch.problem != nil {
        Color.clear
      } else {
        ProgressView("Opening…")
      }
    case .ok:
      if let file = document.file {
        formatView(file, of: document)
      } else {
        ProgressView("Loading…")
      }
    case .some(let state):
      notice(ViewerPresentation.notice(state, detail: document.detail))
    }
  }

  @ViewBuilder private func formatView(_ file: ViewerFile, of document: ViewerDocument)
    -> some View
  {
    switch file.format {
    case .pdf:
      PDFViewerView(data: file.data, seq: file.seq)
    case .image:
      ImageViewerView(data: file.data, seq: file.seq)
    case .svg, .html:
      WebViewerView(
        document: document, file: file,
        remembered: placeKey.map { (state.places.viewers, $0) }
      ) { link in
        switch link {
        case .web(let url): openURL(url)
        case .file(let path): open(link: path)
        case .anchor, .none: break
        }
      }
    case .markdown:
      MarkdownDocumentView(
        markdown: String(decoding: file.data, as: UTF8.self), revision: file.seq,
        image: { [document] path in await document.resource(path)?.data },
        open: { link in open(link: link) },
        place: placeKey.map { (state.places.markdown, $0) })
    case .other:
      if ViewerPresentation.showsPlainText(.other, fileName: file.name),
        let text = String(data: file.data, encoding: .utf8)
      {
        PlainTextViewerView(text: text)
      } else {
        QuickLookViewerView(viewer: copyKey, name: file.name, data: file.data, seq: file.seq)
      }
    }
  }

  private func notice(_ notice: ViewerPresentation.Notice) -> some View {
    ContentUnavailableView {
      Label(notice.title, systemImage: notice.symbol)
    } description: {
      VStack(spacing: 6) {
        if !notice.text.isEmpty { Text(notice.text) }
        if let rule = notice.rule {
          Text(rule)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
        }
      }
    }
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
    // Greyed out once the viewer has ended, not gone (1.33.0, "grey out, don't hide").
    let ended = watch?.hasEnded != false
    let edit = path.flatMap {
      ViewerPresentation.editEnabled(
        offersEditors: harness?.offersEditors == true, fileName: ($0 as NSString).lastPathComponent)
    }
    return Menu("Options", systemImage: "ellipsis.circle") {
      if let edit {
        Button("Edit", systemImage: "pencil") { openEditor() }
          .disabled(!edit || opening)
      }
      Button("Reload", systemImage: "arrow.clockwise") { watch?.document.refresh() }
        .disabled(ended)
      Button("Close Viewer", systemImage: "xmark", role: .destructive) { close() }
        .disabled(ended)
    }
  }

  /// Edit: the harness starts the file's editor, or joins the phone to the one open, and
  /// its screen opens.
  private func openEditor() {
    guard let harness, let path, !opening else { return }
    opening = true
    Task {
      let result = await harness.openEditor(location: microspace, path: path)
      opening = false
      switch result {
      case .success(let session):
        actions.openDetail(.editor(HarnessEditorRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = "Couldn't open the editor: \(failure.message)"
      }
    }
  }

  /// Open In…: the share sheet, on a temporary copy of the bytes shown.
  private func share() {
    guard let file = watch?.document.file else { return }
    guard let url = ViewerCopies.write(file.data, name: file.name, for: copyKey) else {
      failure = "A temporary copy of the file couldn't be made."
      return
    }
    sharing = SharedCopy(url: url)
  }

  /// Close Viewer: the one thing that closes it, for everyone watching (`stop`, never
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

  /// A link in the document that isn't a place in the same page: a web address goes to
  /// the browser, a relative link to a file opens a viewer on it (the harness joins the
  /// phone to one that's open already).
  private func open(link: String) {
    guard let harness, let path, !opening else { return }
    let name = (link as NSString).lastPathComponent
    if let wiki = WikiLink.parse(link) {
      openWiki(file: wiki.file, harness: harness, path: path)
      return
    }
    guard let microspace = summary?.microspace,
      let target = ViewerLink.target(
        link, document: path, microspace: microspace, anonymous: harness.anonymous)
    else {
      failure = ViewerLink.cannotOpen(name)
      return
    }
    switch target {
    case .web(let url):
      openURL(url)
    case .file(let location, let file):
      openFile(location: location, path: file, name: name, harness: harness)
    }
  }

  private func openFile(
    location: String, path file: String, name: String, harness: HarnessConnection
  ) {
    opening = true
    Task {
      let result = await harness.openViewer(location: location, path: file)
      opening = false
      switch result {
      case .success(let session):
        actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = "Couldn't open “\(name)”: \(failure.message)"
      }
    }
  }

  /// A `[[wiki link]]`: the viewer process finds the file whose path ends as written. None
  /// or several show a sentence; no answer (an older harness) reads it beside the document.
  private func openWiki(file: String, harness: HarnessConnection, path: String) {
    guard let microspace = summary?.microspace, let document = watch?.document, !opening
    else { return }
    opening = true
    Task {
      let answer = await document.wikiLink(file)
      opening = false
      let name = (file as NSString).lastPathComponent
      switch ViewerLink.target(
        wiki: answer, file: file, document: path, microspace: microspace,
        anonymous: harness.anonymous)
      {
      case .open(.file(let location, let found)):
        openFile(location: location, path: found, name: name, harness: harness)
      case .open(.web(let url)):
        openURL(url)
      case .problem(let text):
        failure = text
      case .nothing:
        failure = ViewerLink.cannotOpen(name)
      }
    }
  }
}

/// An SVG or HTML file in the shared web view (`ViewerWebController`, MacsShared):
/// JavaScript off, content only through the private scheme, every other load blocked by
/// a content rule list compiled before anything loads. The page and the files it links to
/// are answered from the viewer session. A new reading reloads in place, the scroll
/// position and the pinch zoom kept; an SVG is fitted to the screen when it first shows.
struct WebViewerView: View {
  let document: ViewerDocument
  let file: ViewerFile
  /// Where the scroll place and zoom are kept between visits (scroll position memory).
  var remembered: (memory: PlaceMemory<ViewerPlace>, key: PlaceKey)? = nil
  let onLink: @MainActor (ViewerWeb.Link) -> Void
  @State private var controller: ViewerWebController?
  @State private var place = Place()

  /// What the view remembers between loads.
  @MainActor
  final class Place {
    /// An SVG has had its first fit.
    var fitted = false
    /// The pinch zoom and place a reload puts back.
    var held: (zoom: CGFloat, offset: CGPoint)?
  }

  var body: some View {
    Group {
      if let controller {
        if let failure = controller.failure {
          ContentUnavailableView(
            "Can't Show This Page", systemImage: "exclamationmark.triangle",
            description: Text(failure))
        } else {
          ViewerWebView(controller: controller)
            .ignoresSafeArea(edges: .bottom)
        }
      } else {
        // dark, as the whole app (Info.plist's `UIUserInterfaceStyle`): no white flash
        Color(.systemBackground)
      }
    }
    .onAppear {
      let first = controller == nil
      if first { controller = makeController() }
      // A kept place is put back on the first load; an SVG then isn't fitted over it.
      let kept = first ? remembered.flatMap { $0.memory.place(for: $0.key) } : nil
      if kept != nil { place.fitted = true }
      controller?.show(document: file.path, revision: file.seq, restoring: kept)
    }
    .onDisappear {
      guard let controller, let remembered else { return }
      Task { @MainActor in
        if let now = await controller.currentPlace() {
          remembered.memory.set(now, for: remembered.key)
        }
      }
    }
    .onChange(of: file.seq) {
      if let scroll = controller?.webView.scrollView, scroll.zoomScale != 1 {
        place.held = (scroll.zoomScale, scroll.contentOffset)
      }
      controller?.show(document: file.path, revision: file.seq)
    }
  }

  /// What a load of `url` by the page of the file at `path` is answered with: the
  /// viewer's reading for the page itself, a file it links to asked of the viewer
  /// session, nothing for anything else.
  static func answer(_ url: URL, from document: ViewerDocument, at path: String) async
    -> ViewerSchemeHandler.Answer?
  {
    switch ViewerWeb.target(of: url, document: path) {
    case .document:
      return document.file.map { ($0.data, $0.mediaType) }
    case .resource(let relative):
      return await document.resource(relative).map { ($0.data, $0.mediaType) }
    case nil:
      return nil
    }
  }

  private func makeController() -> ViewerWebController {
    let controller = ViewerWebController { [document, path = file.path] url in
      await Self.answer(url, from: document, at: path)
    }
    controller.onLink = onLink
    let isSVG = file.format == .svg
    controller.onLoaded = { [weak controller, place] in
      guard let controller else { return }
      if !place.fitted {
        place.fitted = true
        if isSVG { controller.zoomToFit() }
      }
      if let held = place.held {
        place.held = nil
        let scroll = controller.webView.scrollView
        scroll.setZoomScale(
          min(max(held.zoom, scroll.minimumZoomScale), scroll.maximumZoomScale), animated: false)
        scroll.setContentOffset(held.offset, animated: false)
      }
    }
    return controller
  }
}
