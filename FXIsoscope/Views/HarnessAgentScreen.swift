import EditorCore
import MacroHarness
import MacsRemoteAPI
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI
import UIKit

/// An agent session watched through its harness: the phone is one of its watchers. It
/// attaches when the screen opens; when it closes, the phone keeps it attached for a
/// while (`HarnessConnection.kept`), so going back shows it at once, and detaches later
/// (the session carries on for its other watchers); Stop, in the menu, ends it for everyone. The rows are
/// scopekit's `TranscriptRows` (the Mac's), drawn by `TranscriptRowsView`. A message sent
/// while MICA is busy goes on the harness's queue for its next prompt, shown above the
/// field with the Mac's and mail's entries.
struct HarnessAgentScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  /// The working line's sparkle: the size of the rows' icons (`StateIcon.columnCog`, item 131522).
  static let workingCog = StateIcon.columnCog
  @ScaledMetric(relativeTo: HarnessAgentScreen.workingCog.textStyle) private var workingCogSide:
    CGFloat = HarnessAgentScreen.workingCog.base
  let ref: HarnessSessionRef
  /// An attached agent's screen inside its file's screen (item 084222, `AttachedAgent`): it
  /// watches its own agent session as any agent's screen does, but the file's screen owns
  /// the title and the switch, so this draws only the transcript with its controls.
  let inFile: Bool
  /// A screen in a file's screen on show (its Conversation tab): it puts its Options in the
  /// bar and its agent's progress under it, as an agent's screen does; the file screen's
  /// own Options step aside meanwhile.
  let showsChrome: Bool

  init(ref: HarnessSessionRef, inFile: Bool = false, showsChrome: Bool = false) {
    self.ref = ref
    self.inFile = inFile
    self.showsChrome = showsChrome
  }

  /// Whether the agent is in this phone's focus (the harness pushes nothing for it): an
  /// agent's own screen always; one in a file's screen only while its Conversation pane is
  /// on show (`showsChrome`), so the user still hears from it while he reads the File pane.
  nonisolated static func focusesAgent(inFile: Bool, showsChrome: Bool) -> Bool {
    !inFile || showsChrome
  }

  @State private var watch: HarnessAgentWatch?
  /// Viewers whose open is out (`location:path`): a start can wait minutes (092511), so a
  /// second tap isn't sent while the first is.
  @State private var openingViewers: Set<String> = []
  @State private var draft = ComposerDraft()
  @State private var comment = ""
  @State private var answer = ""
  @State private var showingDetail = false
  /// The full usage gauge for this agent's account, opened by a tap on the status line (175623).
  @State private var showingLimits = false
  /// The user scrolled up to read (held, `TranscriptFollow`): the view stays put as output
  /// arrives, until he's back at the bottom, sends or decides, or taps Jump to Latest.
  @State private var isReadingUp = false
  /// The last entry's id when the view was held, for Jump to Latest's count.
  @State private var heldAfter: Int?
  /// The top entry on screen (the first row group the scroll shows): where a held view is
  /// kept in `Places` when the screen goes.
  @State private var topEntry: Int?
  /// The kept place was looked for (and taken, if any), or a reveal took its turn: until
  /// then nothing is saved over it.
  @State private var placeTaken = false
  /// The audit's "Show in Transcript" on its way (`CallReveal`), its row flashed once found, or
  /// the note when it can't be reached.
  @State private var reveal: CallReveal?
  @State private var flashedEntry: Int?
  @State private var revealNote: String?
  /// The reveal's steps so far, for the UI tests alone (`agent.revealTrace`): a failing
  /// Show in Transcript says where it stopped.
  @State private var revealTrace: [String] = []
  private static let tracesReveal = DemoScenario.isUITesting()
  /// The approval this screen has followed to (`followOpenApproval`); nil once the gate
  /// leaves it, and on a new screen, so a reopened screen follows the one open.
  @State private var followedApproval: MicaTranscript.Gate?
  /// Show in Transcript asked for on this screen, until the user scrolls or follows: no approval
  /// moves the transcript off the call meanwhile, the one that turns up after the reveal's
  /// rows included (`followOpenApproval`).
  @State private var revealHolds = false
  /// Bumped by the user's own send or decision: the view follows again (the Mac's rule).
  @State private var followNow = 0
  /// A tap on the title: the transcript scrolls to its top (the status bar's own tap is off).
  @State private var toTopNow = 0
  @State private var confirmingStop = false
  @State private var failure: String?
  @State private var screenHeight: CGFloat = 0
  /// The header's name, microspace and attached file as last known, for after the session
  /// has ended.
  @State private var shownTitle: String?
  @State private var shownLocation: String?
  @State private var shownFile: String?
  /// The conversation the session runs, kept once it has ended, so Restart can resume it.
  @State private var shownConversation: String?
  @State private var restartFlow = RestartFlow()
  /// On screen now, not under another screen: only that one moves on in a handover.
  @State private var isShown = false
  @FocusState private var composerFocused: Bool
  @Environment(\.scenePhase) private var scenePhase
  /// Opened by a tap on the Live Activity's mic: the `DictateButton` starts an FXDictate
  /// recording, once.
  @State private var dictateNow = false
  @AppStorage(EditorContextSetting.key) private var sendsEditorContext = false
  /// The next dictated transcript was started and stopped with the app in front
  /// (`DictateButton.inFront`).
  @State private var dictatedInFront = false

  @AppStorage("transcriptTextSize") private var textSize = 15.0

  /// Set when the session isn't an agent's (`AgentScreenTarget`): the screen says so.
  @State private var notAnAgent: AgentScreenTarget?

  /// The Model Output sheet is open (item 094510): the turn's thinking and reply so far.
  @State private var showsModelOutput = false
  /// The detail screen pushed on the agent screen, nil for none (`DetailTarget`).
  @State private var detail: DetailTarget?

  /// What the pushed detail screen shows (items 131708, 142116): one target, one destination,
  /// and the outlined cell comes from it.
  enum DetailTarget: Equatable {
    /// A tool call by its entry; nil follows the latest.
    case call(Int?)
    /// The user's message, by its entry.
    case message(Int)
    /// A compaction's summary, by its entry.
    case summary(Int)

    /// The entry whose cell is outlined; nil for the latest call.
    var entry: Int? {
      switch self {
      case .call(let entry): entry
      case .message(let entry), .summary(let entry): entry
      }
    }
  }

  private var showsDetail: Binding<Bool> {
    Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })
  }

  /// The pinned call's entry, for the call screen's Follow.
  private var pinnedCall: Binding<Int?> {
    Binding(
      get: { if case .call(let entry) = detail { entry } else { nil } },
      set: { detail = .call($0) })
  }

  @ViewBuilder private func detailScreen(_ target: DetailTarget) -> some View {
    switch target {
    case .call:
      ToolCallDetailScreen(
        transcript: transcript, style: TranscriptStyle(bodySize: textSize), pinned: pinnedCall)
    case .message(let entry), .summary(let entry):
      let row = rows.first { $0.entry == entry }
      switch row?.kind {
      case .human(let text, let context)?:
        TextDetailScreen(
          title: "Sam", cards: TextDetailScreen.messageCards(text: text, context: context))
      default:
        if case .showCompaction(let summary)? = row?.line?.action, let text = summary.summary {
          TextDetailScreen(
            title: "Summary", cards: [.init(heading: "Summary", text: text, markdown: true)])
        } else {
          TextDetailScreen(title: "Details", cards: [])
        }
      }
    }
  }

  @ViewBuilder private func notAnAgentView(_ target: AgentScreenTarget) -> some View {
    switch target {
    case .agent: EmptyView()
    case .file(let why, let route):
      ContentUnavailableView {
        Label("Not an Agent", systemImage: "doc.text")
      } description: {
        Text(why)
      } actions: {
        Button(AgentScreenTarget.openLabel(route)) {
          actions.replaceDetail(.agent(ref), route)
        }
        .accessibilityIdentifier("open-file-session")
      }
    case .other(let why):
      ContentUnavailableView("Not an Agent", systemImage: "terminal", description: Text(why))
    }
  }

  var body: some View {
    mainArea
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
      // The header's progress rows, under the bar's title and microspace, while it has one.
      .safeAreaBar(edge: .top, spacing: 0) {
        if !inFile || showsChrome, notAnAgent == nil, let progress = agentProgress {
          AgentProgressStrip(progress: progress)
        }
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !inFile {
          ToolbarItem(placement: .principal) {
            header.centredInTheBar().contentShape(Rectangle()).onTapGesture {
              toTopNow += 1
            }
          }
          ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        } else if showsChrome {
          ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
      }
      .navigationDestination(isPresented: showsDetail) {
        if let detail {
          detailScreen(detail).environment(\.transcriptStyle, TranscriptStyle(bodySize: textSize))
        }
      }
      .sheet(isPresented: $showsModelOutput) {
        ModelOutputSheet(transcript: transcript, style: TranscriptStyle(bodySize: textSize))
      }
      .sheet(isPresented: $showingLimits) {
        let pick = limitsPick(watch?.transcript)
        AgentLimitsSheet(limits: pick.limits, account: pick.account, isClaude: pick.isClaude)
      }
      // Each appearance counts as on screen (a cover over it disappears it, and back),
      // balanced by `onDisappear`; a kept session's watch comes back as it was.
      .task {
        // Opened by a tap on the Live Activity's mic: taken at once, so a screen that turns out
        // not to be an agent's never leaves it set for a later visit.
        let dictates = state.dictateComposerOn == ref
        if dictates { state.dictateComposerOn = nil }
        guard let harness = state.harness(ref.pairingID) else { return }
        // Only an agent session's screen: a file's viewer or editor, or a shell, is refused
        // with why (its agent, if any, is on its own screen), never watched as an agent.
        let target = AgentScreenTarget.of(
          kind: harness.sessions.first { $0.session == ref.session }?.kind, ref)
        guard target == .agent else { notAnAgent = target; return }
        watch = harness.watch(ref.session)
        // On screen: the harness pushes nothing for it (sent again as the stream reopens).
        if Self.focusesAgent(inFile: inFile, showsChrome: showsChrome) {
          harness.focus(on: ref.session)
        }
        // Inside a file's screen, the file's screen is what's on screen.
        guard !inFile else { return }
        // A scratch session just made: ready to type into (once).
        if state.focusComposerOn == ref {
          state.focusComposerOn = nil
          refocus()
        }
        // Dictating through FXDictate, once.
        if dictates { dictateNow = true }
      }
      .onChange(of: listedName, initial: true) { _, title in
        if let title { shownTitle = title }
      }
      .onChange(of: liveSummary.map(\.about), initial: true) { _, file in
        // Only while a summary is live: a detach clears it; the session's end keeps it.
        if let file { shownFile = file }
      }
      .onChange(of: liveLocation, initial: true) { _, location in
        if let location { shownLocation = location }
      }
      .onChange(of: liveSummary?.conversation, initial: true) { _, conversation in
        guard let conversation, conversation != shownConversation else { return }
        let previous = shownConversation
        shownConversation = conversation
        // The unsent text is the conversation's, whatever session runs it (`Drafts`).
        if let previous {
          // The session switched conversations (`/switch-convo`, a new one): each keeps
          // its own text.
          state.drafts[ref, conversation: previous] = draft.text
          draft.text = state.drafts[ref, conversation: conversation]
        } else {
          // First known: the text kept by the session's id moves to the conversation,
          // unless the conversation kept one of its own.
          let kept = state.drafts[ref, conversation: conversation]
          if !kept.isEmpty, draft.text.isEmpty {
            draft.text = kept
          } else {
            state.drafts[ref, conversation: conversation] = draft.text
          }
        }
        if !inFile, isShown, state.lastOpened == ref {
          state.lastOpenedConversation = conversation
        }
      }
      .restartAlerts(restartFlow)
      .onDisappear {
        isShown = false
        savePlace()
        guard notAnAgent == nil else { return }
        state.harness(ref.pairingID)?.unwatch(ref.session)
        state.harness(ref.pairingID)?.unfocus(ref.session)
      }
      // In a file's screen, the focus follows the switch: the agent's while Conversation
      // shows, none on File (isos/reviewer, 20261202113917).
      .onChange(of: showsChrome) { _, shown in
        guard inFile, notAnAgent == nil, watch != nil,
          let harness = state.harness(ref.pairingID)
        else { return }
        if Self.focusesAgent(inFile: true, showsChrome: shown) {
          harness.focus(on: ref.session)
        } else {
          harness.unfocus(ref.session)
        }
      }
      // MICA deleted the conversation: nothing is left to show, so back to the list (the
      // iPad's pane clears), which says so.
      .onChange(of: watch?.conversationDeleted == true) { _, deleted in
        guard deleted else { return }
        draft.text = ""
        state.drafts[ref, conversation: shownConversation] = ""
        if actions.isSplit { actions.closeDetail(.agent(ref)) } else { dismiss() }
      }
      // The connection replaced the watch (the id names another session now, after
      // FXMacroscope relaunched): the screen starts over with the new one.
      .onChange(of: current.map(ObjectIdentifier.init)) { _, _ in
        if let current, watch != nil, current !== watch { watch = current }
      }
      // The unsent text stays with the session (`Drafts`): back when the screen comes back.
      // Whatever order the initial handlers run in: the conversation's text when it's
      // known, else the session's own.
      .onChange(of: ref, initial: true) { _, ref in
        let conversation = shownConversation ?? liveSummary?.conversation
        let kept = conversation.map { state.drafts[ref, conversation: $0] } ?? ""
        draft.text = kept.isEmpty ? state.drafts[ref] : kept
      }
      .onChange(of: draft.text) { _, text in
        state.drafts[ref, conversation: shownConversation] = text
      }
      // FXDictate's text goes to the composer on screen (`DictateButton`), without focusing
      // it: no keyboard. Into an empty, unfocused composer, dictated in front, it's sent at
      // once. A recording the button starts comes back by `fxisoscope://`.
      // A `/restart` relaunched this session (fx-macroharness 1.97.0), or FXMacroscope
      // relaunched and its resume queue brought the agent back under another id: this
      // screen moves to the new one in place, with no "session ended"; its replay fills the
      // transcript.
      .onChange(of: handedOver, initial: true) { _, successor in
        if let successor { move(to: successor) }
      }
      .onAppear {
        isShown = true
        if !inFile {
          state.lastOpened = ref
          state.lastOpenedConversation = shownConversation
        }
        // A move that came while another screen covered this one.
        if let handedOver { move(to: handedOver) }
        FXDictateClient.shared.onTranscript = { dictated($0) }
        FXDictateClient.shared.returnURL = OpenedURL.dictationReturn
      }
      // Each comes back once (`take…`): the screen coming back to a kept watch sees its old
      // values as a change from nil, and must not put text sent long ago back (1.94.0).
      .onChange(of: watch?.transcript.returnedText) { _, _ in
        // The harness refused it: the text comes back to send again, after anything typed
        // since (the field cleared on Send).
        if let returned = watch?.takeReturned() { draft.restore(returned) }
      }
      .onChange(of: draft.text.isEmpty, initial: true) { _, empty in
        // For a reconnect that puts an unsent line back: only into an empty field.
        watch?.composerIsEmpty = empty
      }
      .onChange(of: watch?.recalled) { _, _ in
        // Taken back off the queue: into the field, after anything typed meanwhile.
        if let recalled = watch?.takeRecalled() { draft.restore(recalled) }
      }
      .confirmationDialog(
        "Stop this agent?", isPresented: $confirmingStop, titleVisibility: .visible
      ) {
        Button(AgentStopItem.stopNow.title, role: .destructive) { stop() }
      } message: {
        Text("It stops for everyone watching it, the Mac included.")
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

  private var transcript: MicaTranscript? { watch?.transcript }

  // MARK: The conversation

  /// Tapping a command's line: its shell's screen opens (pushed on the phone, beside the
  /// sidebar on the iPad), scrolled to the command. The shells are rows in the tree, not a
  /// half of this screen (arch backlog 20261127085858).
  private func showShell(_ run: ShellRun) {
    watch?.showCommand(run)
    composerFocused = false
    actions.openDetail(.shell(HarnessShellTarget(ref: ref, shell: run.shell)))
  }

  /// Only the conversation: the shells have screens of their own (`HarnessShellScreen`).
  private var mainArea: some View {
    VStack(spacing: 0) {
      // Not an agent's session: only the why and the way to its own screen.
      if let notAnAgent {
        notAnAgentView(notAnAgent)
      } else {
        content.safeAreaInset(edge: .bottom, spacing: 0) { controls }
      }
    }
    // The agent's own tint behind the transcript (091521).
    .background { if let agentColour { AgentTintFill(name: agentColour) } }
  }

  /// The agent's own colour (091521): its pin, else the default (`none`: no colour; `auto`: the
  /// hash of its start stamp); nil until its conversation is known.
  private var agentColour: WindowColor.Name? {
    harness?.agentColor(conversation: liveSummary?.conversation ?? shownConversation)
  }

  /// The session that replaced this one in a `/restart`, once the harness has said, or
  /// that runs its agent now after FXMacroscope relaunched (`relocations`).
  private var handedOver: HarnessSessionID? {
    guard let harness = state.harness(ref.pairingID) else { return nil }
    return harness.handovers[ref.session] ?? harness.relocation(of: ref.session)
  }

  /// Moves this screen to `successor`, with the unsent text (kept by conversation when
  /// known, so it's there already).
  private func move(to successor: HarnessSessionID) {
    guard isShown, let harness = state.harness(ref.pairingID) else { return }
    let new = HarnessSessionRef(pairingID: harness.id, session: successor)
    if shownConversation == nil {
      state.drafts[new] = draft.text
      state.drafts[ref] = ""
    }
    actions.replaceDetail(.agent(ref), .agent(new))
  }

  /// The watch the connection holds for this session now.
  private var current: HarnessAgentWatch? {
    state.harness(ref.pairingID)?.watches[ref.session]
  }

  // MARK: The transcript

  /// The transcript's rows, with the streaming reply and the working line below them.
  /// The reply and the working line change with every streamed chunk, so they are drawn
  /// in a `LiveTail` of their own: what they read is tracked there, and a chunk never
  /// rebuilds the rows (`TranscriptRows.rows(of:)` walks every entry).
  private func column(_ proxy: ScrollViewProxy) -> some View {
    let style = TranscriptStyle(bodySize: textSize)
    return VStack(alignment: .leading, spacing: TranscriptLook.entryGap) {
      // The rows are lazy (item 231937): a streamed chunk lays out the rows near the screen, not
      // all of them. The live tail and the end marker stay outside it, so the scroll to the end
      // targets a view that is always built (a lazy end marker overshot into blank space).
      TranscriptRowStack {
        if let watch, watch.transcript.canLoadEarlier {
          Button("Show Earlier", systemImage: "arrow.up.circle") { watch.loadEarlier() }
            .font(style.secondary)
            .frame(maxWidth: .infinity)
        } else if transcript?.isLoadingEarlier == true {
          ProgressView().frame(maxWidth: .infinity)
        }
        let viewers = viewerPaths
        TranscriptRowsView(
          rows: rows, transcript: transcript, times: rowTimes,
          tap: { tap(on: $0, viewers: viewers) }, showCall: { showCall($0) },
          showText: { showText($0) },
          flashed: flashedEntry)
      }
      // Its row groups are the scroll's targets: which are on screen tells the top entry.
      .scrollTargetLayout()
      // The call whose detail screen is open is outlined (142116); Options' latest call has no
      // pinned entry, so none is.
      .environment(\.openDetailEntry, detail?.entry)
      // The reply streaming in: plain text as it grows, above the working line; its
      // `answer` replaces it with the rendered row. A reply grows without adding a row: a
      // reader at the live end stays there (the redraws are already coalesced, at most
      // every 80 ms); one held keeps his place.
      LiveTail(transcript: transcript, grew: { if !isReadingUp { scrollToEnd(proxy) } }) {
        if let streaming = transcript?.streamingText {
          StreamingAnswer(text: streaming)
        }
        if let transcript {
          workLine(transcript, style: style)
        }
      }
      Color.clear.frame(height: 1).id(Self.endID).ignoresStatusBarTap().scrollsOnlyVertically()
    }
    // The one place the phone's text-size setting reaches every row under it (scopekit 6.3.0).
    .environment(\.transcriptStyle, style)
    // A link in an answer: a web address to the browser, a file to a viewer (the Mac's
    // transcript links); never the system's default, which can't open a file path.
    .environment(\.openURL, OpenURLAction { url in
      openLink(url)
      return .handled
    })
    .transcriptColumn()
    // Exactly the screen's width, whatever a row wants: the scroll view's content is never
    // wider than the screen, so the transcript cannot scroll or bounce sideways (arch
    // backlog 20261116064615). A row wider than that wraps, or scrolls inside itself.
    .containerRelativeFrame(.horizontal)
    .accessibilityIdentifier("transcript")
  }

  private var content: some View {
    ScrollViewReader { proxy in
      ScrollView { column(proxy) }
      .onChange(of: entryIDs.last, initial: true) { _, _ in
        settle(proxy)
        if !isReadingUp { scrollToEnd(proxy) }
      }
      // The replay or an earlier page landed, or the watch attached: the kept place, or the
      // reveal's next step.
      .onChange(of: transcript?.isReplaying) { _, _ in settle(proxy) }
      .onChange(of: transcript?.isLoadingEarlier) { _, _ in settle(proxy) }
      .onChange(of: watch?.isAttached) { _, _ in settle(proxy) }
      // "Show in Transcript" for this session: it wins over the kept place.
      .onChange(of: state.callReveal, initial: true) { _, request in
        if let request { trace("request \(request.callID), this screen's: \(request.ref == ref)") }
        guard let request, request.ref == ref else { return }
        state.callReveal = nil
        reveal = CallReveal(callID: request.callID)
        revealHolds = true
        placeTaken = true
        settle(proxy)
      }
      .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { ids in
        topEntry = ids.compactMap(TranscriptRowGroup.entry(ofID:)).min()
      }
      // The user's own scroll wins over a reveal still loading (no note).
      .onScrollPhaseChange { _, phase in
        if phase == .interacting {
          reveal = nil
          revealHolds = false
        }
      }
      .onChange(of: transcript?.gate, initial: true) { _, _ in
        if !isReadingUp { scrollToEnd(proxy) }
        followOpenApproval(proxy)
      }
      .onChange(of: followNow) { _, _ in follow(proxy) }
      .onChange(of: toTopNow) { _, _ in scrollToTop(proxy) }
      // The queued prompts, a longer draft, an ask or the keyboard take height from the
      // bottom: a following transcript is sent back to its end, so its latest entry stays
      // above the bar, not behind it (arch backlog 20261123212239). It opens at its end
      // and stays there while the resumed rows arrive, inactive or active, until it is
      // filled and at the bottom, or the user touches it (arch backlog 20261127122340).
      .followsLiveEnd(
        isHeld: $isReadingUp, changed: { held in heldAfter = held ? entryIDs.last : nil },
        toEnd: { scrollToEnd(proxy) }, untilFilled: true, refollow: { scrollToEnd(proxy) })
      .scrollDismissesKeyboard(.interactively)
      .overlay(alignment: .bottom) {
        if isReadingUp {
          JumpToLatestButton(
            newCount: TranscriptFollow.newCount(entryIDs, after: heldAfter)
          ) { follow(proxy) }
        }
      }
      .overlay(alignment: .top) {
        if let revealNote {
          Text(revealNote)
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 8)
            .transition(.opacity)
            .accessibilityIdentifier("agent.revealNote")
        }
        // The flash, for the UI tests: an element in a row's background isn't exposed to
        // them (the trace showed the row flashed while the test saw nothing).
        if Self.tracesReveal, let flashedEntry {
          Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("The call, entry \(flashedEntry)")
            .accessibilityIdentifier("transcript.flashed")
        }
        if Self.tracesReveal, !revealTrace.isEmpty {
          Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(revealTrace.joined(separator: "; "))
            .accessibilityIdentifier("agent.revealTrace")
        }
      }
      .overlay {
        // Only while there's nothing to show: a kept transcript stays in view while it
        // attaches again or its replay comes in.
        // With the link down there's nothing to wait for: the work line says why instead,
        // with its Retry.
        if watch?.isAttached != true, watch?.problem == nil, watch?.away != .notBack,
          entryIDs.isEmpty, harness?.offlineWords == nil
        {
          ProgressView()
        }
      }
    }
  }

  /// The transcript as scopekit's rows (`TranscriptRows`, the Mac's choices).
  private var rows: [TranscriptRow] {
    transcript.map { TranscriptRows.rows(of: $0) } ?? []
  }

  /// The transcript's entry ids, in order: what following counts.
  private var entryIDs: [Int] {
    (transcript?.entries ?? []).map(\.id)
  }

  /// What a tap on a row does: an "Opened a viewer: …" note opens that viewer; a file tool's
  /// line opens its file, whatever `TranscriptLink.target` opens (the macrospace too); a command's line shows its shell, in
  /// a folder session; "N earlier entries not shown" asks for them; any other tool call's
  /// line opens the detail screen on that call. Nil for the rest.
  private func tap(
    on row: TranscriptRow, viewers: [Int: String]
  ) -> (() -> Void)? {
    if let entry = row.entry, !row.isExtraLine, let path = viewers[entry] {
      return { openViewer(path) }
    }
    switch row.line?.action {
    case .openFile(let given):
      let microspace = liveSummary?.microspace ?? location
      guard let harness = state.harness(ref.pairingID),
        TranscriptLink.target(
          given, microspace: microspace, root: harness.root, anonymous: harness.anonymous) != nil
      else { return nil }
      return { openLink(given) }
    case .goToShell:
      guard watch?.isFolderSession == true, let entry = row.entry,
        let run = transcript?.shellRun(forEntry: entry)
      else { return nil }
      return { showShell(run) }
    case .showEarlier:
      guard let watch, watch.transcript.canLoadEarlier else { return nil }
      return { _ = watch.loadEarlier() }
    case .showCallDetails(let entry):
      // Any other call opens its details (utools-isos-2).
      guard transcript?.callDetail(forEntry: entry) != nil else { return nil }
      return { showCall(entry) }
    case .showCompaction, nil:
      return nil
    }
  }

  /// Options' Model Output item: the sheet of what the model has sent back this turn.
  private var modelOutputButton: some View {
    Button("Show Model Output", systemImage: "ellipsis.bubble") {
      showsModelOutput = true
    }
    .accessibilityIdentifier("options.modelOutput")
  }

  /// Options' Show Details item: the screen of the agent's latest call (item 131708). In the
  /// menu, not the bar: a third button there pushed the centred title off the middle.
  private var toolCallsButton: some View {
    Button("Show Details", systemImage: "wrench.and.screwdriver") {
      detail = .call(nil)
    }
  }

  /// The detail screen on one call, from its tool line (utools-isos-2): a tap, or the
  /// line's Show Call Details.
  private func showCall(_ entry: Int) {
    detail = .call(entry)
  }

  /// The detail screen on the user's message or a compaction's summary, from its row's tap.
  private func showText(_ entry: Int) {
    if case .human? = rows.first(where: { $0.entry == entry })?.kind {
      detail = .message(entry)
    } else {
      detail = .summary(entry)
    }
  }

  /// Each row's time (`MicaTranscript.Entry.at`, live and replayed alike), by entry.
  private var rowTimes: [Int: Date] {
    MicaTranscript.rowTimes(transcript?.entries ?? [])
  }

  /// The file each "Opened a viewer: …" or "Opened an editor: …" line names (relative to
  /// the agent's microspace), by entry: a tap opens a viewer on it, as on the Mac (harmonise
  /// isos-8); the viewer's Options has Edit.
  private var viewerPaths: [Int: String] {
    var paths: [Int: String] = [:]
    for entry in transcript?.entries ?? [] {
      if let path = MicaTranscript.viewerPath(ofNotice: entry.content)
        ?? MicaTranscript.editorPath(ofNotice: entry.content)
      {
        paths[entry.id] = path
      }
    }
    return paths
  }

  /// Shows the viewer an agent opened on `path`: the harness joins the phone to it (or
  /// opens it again, if it was closed since), and its screen opens.
  private func openViewer(_ path: String) {
    guard let harness = state.harness(ref.pairingID) else { return }
    let key = "\(location):\(path)"
    guard openingViewers.insert(key).inserted else { return }
    Task {
      defer { openingViewers.remove(key) }
      switch await harness.openViewer(location: location, path: path) {
      case .success(let session):
        actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
      case .failure(let failure):
        self.failure = "Couldn't open the viewer: \(failure.message)"
      }
    }
  }

  /// Follows a link tapped in the transcript (`TranscriptLink`): the browser for a web
  /// address, a viewer for a file of the window, read from the agent's microspace.
  private func openLink(_ url: URL) {
    openLink(url.absoluteString)
  }

  /// As `openLink(_:)`, from the link or path as written (a file tool's line's path too).
  private func openLink(_ link: String) {
    guard let harness = state.harness(ref.pairingID) else { return }
    let microspace = liveSummary?.microspace ?? location
    switch TranscriptLink.target(
      link, microspace: microspace, root: harness.root, anonymous: harness.anonymous)
    {
    case .web(let web):
      openURL(web)
    case .file(let location, let path):
      let name = (path as NSString).lastPathComponent
      let key = "\(location):\(path)"
      guard openingViewers.insert(key).inserted else { return }
      Task {
        defer { openingViewers.remove(key) }
        switch await harness.openViewer(location: location, path: path) {
        case .success(let session):
          actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
        case .failure(let failure):
          self.failure = "Couldn't open “\(name)”: \(failure.message)"
        }
      }
    case nil:
      failure = "“\(link)” isn't a link the phone can open."
    }
  }

  /// To the live end, on the next turn of the run loop; but not if the user has scrolled up
  /// in between (the call was asked for while following, and a held view mustn't move).
  private func scrollToEnd(_ proxy: ScrollViewProxy, forced: Bool = false) {
    DispatchQueue.main.async {
      guard forced || !isReadingUp else { return }
      proxy.scrollTo(Self.endID, anchor: .bottom)
    }
  }

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  /// The line under the transcript (`WorkLine`): "Connecting…" or "Working…"; "no response"
  /// once "Connecting…" has heard nothing for `WorkLine.patience`; and, with the link down,
  /// why, instead of a "Connecting…" or "Working…" that can't be vouched for. Each problem
  /// has its Retry. Only a "Connecting…" runs a clock, to turn when the patience runs out.
  @ViewBuilder
  private func workLine(_ transcript: MicaTranscript, style: TranscriptStyle) -> some View {
    let line = { (now: Date) in
      WorkLine.state(
        isWorking: transcript.isWorking, saysWorking: transcript.titleActivity == .working,
        hasEnded: watch?.hasEnded ?? false || watch?.away != nil,
        offlineWords: harness?.offlineWords,
        lastHeard: watch?.lastHeard ?? now, now: now)
    }
    switch line(Date()) {
    case .nothing:
      EmptyView()
    case .working:
      workingLine(transcript, style: style)
    case .offline(let words):
      problemLine(words, symbol: "wifi.slash", style: style, id: "agent.offline") {
        harness?.retryNow()
      }
    case .starting, .noResponse:
      TimelineView(.periodic(from: .now, by: 1)) { context in
        if line(context.date) == .noResponse {
          problemLine(
            WorkLine.noResponseWords, symbol: "exclamationmark.circle", style: style,
            id: "agent.noResponse"
          ) { harness?.reattach(ref.session) }
        } else {
          workingLine(transcript, style: style)
        }
      }
    }
  }

  /// A problem in place of the working line, with its Retry.
  private func problemLine(
    _ words: String, symbol: String, style: TranscriptStyle, id: String,
    retry: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol)
      Text(words)
      Spacer(minLength: 0)
      if harness?.status.isRefused != true { retryButton(retry) }
    }
    .font(style.secondary)
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(id)
  }

  private func retryButton(_ retry: @escaping () -> Void) -> some View {
    Button("Retry", action: retry)
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("agent.retry")
  }

  /// The working line's words: "Running a tool…" while the cog ticks on a call (item 140832),
  /// "Running NAME…" when the call is named (`openCall`, item 114832), else "Working…" in a
  /// turn and "Connecting…" before one: not "Starting…", the agent state's word (item 153646,
  /// the Mac's line too).
  nonisolated static func workingWords(
    look: WorkingCogLook, activity: MicaActivity?, openCall: OpenCall? = nil
  ) -> String {
    if look == .tool { return AgentStatus.workingWords(openCall: openCall) }
    return activity == .working ? "Working…" : "Connecting…"
  }

  /// The working line's sparkle: Waiting on AI's (pulsing), or Tool running's (ticking) on a
  /// tool call (`waitingOnWorker`, the token unchanged since scopekit 13).
  nonisolated static func workingIcon(look: WorkingCogLook) -> RowIconLook {
    (look == .tool ? AgentStatus.waitingOnWorker : .waitingOnAI).look()
  }

  /// The working line: its look is read again when an open call reaches the threshold
  /// (`WorkingToolLook.lookAgainAt`), on `streamClock`'s clock, which is `Date.now`'s.
  private func workingLine(_ transcript: MicaTranscript, style: TranscriptStyle) -> some View {
    // A timeline of its own never fired in the UI test (the line stayed "Working…"), so
    // the wrapper books its own redraw.
    ToolLookRedraw(toolStartedAt: transcript.toolStartedAt) { now in
      workingLineBody(
        transcript, style: style,
        look: WorkingToolLook.look(toolStartedAt: transcript.toolStartedAt, now: now))
    }
  }

  private func workingLineBody(
    _ transcript: MicaTranscript, style: TranscriptStyle, look: WorkingCogLook
  ) -> some View {
    HStack(spacing: 8) {
      // The working agent's sparkle (row icons design, item 232958), spun by the thinking
      // dots, the rows' size (item 131522); it ticks while a tool call runs (item 140832),
      // and is still under the UI tests. Its palette is flattened over the transcript's
      // background.
      RowIcon(
        look: Self.workingIcon(look: look),
        lastKick: DemoScenario.uiTesting ? nil : transcript.dotTimes.last, size: workingCogSide,
        still: DemoScenario.uiTesting, background: .systemBackground)
      let call = look == .tool ? liveSummary?.openCall : nil
      let words = Self.workingWords(look: look, activity: transcript.titleActivity, openCall: call)
      Text(words)
        .foregroundStyle(.secondary)
        .onTapGesture {
          // The call's row, opened (item 114834): the working line is where Tool running is seen.
          // Otherwise the tap opens what the model is sending back (item 094510).
          guard let call else {
            showsModelOutput = true
            return
          }
          state.callReveal = CallRevealRequest(ref: ref, callID: call.call)
        }
        // No identifier: the transcript's, on the column, names everything under it, so the
        // line is found by its words.
        .accessibilityAddTraits(.isButton)
      if let rate = transcript.streamingRate {
        Text(StreamingAnswer.rateLabel(rate))
          .monospacedDigit()
          .foregroundStyle(.tertiary)
      }
    }
    .font(style.secondary)
  }

  private func scrollToTop(_ proxy: ScrollViewProxy) {
    guard let first = rows.first?.id else { return }
    withAnimation { proxy.scrollTo(first, anchor: .top) }
  }

  /// Back to following, at the live end.
  private func follow(_ proxy: ScrollViewProxy) {
    revealHolds = false
    isReadingUp = false
    heldAfter = nil
    scrollToEnd(proxy, forced: true)
  }

  private static let endID = -2

  // MARK: The kept place, and Show in Transcript

  /// The note when "Show in Transcript" can't reach its call.
  static let unreachableNote = "That call is earlier than this transcript holds"

  /// Where the transcript is kept in `Places`: by its conversation, on this pairing.
  private var placeKey: PlaceKey? {
    (shownConversation ?? liveSummary?.conversation).map { Places.key(ref.pairingID, $0) }
  }

  /// The transcript changed: an open approval not yet followed goes to the end; a reveal
  /// takes its next step; else, once, the place it was left at is found again. The approval
  /// is looked at first, while a reveal that finds its call in this pass still counts.
  private func settle(_ proxy: ScrollViewProxy) {
    followOpenApproval(proxy)
    if reveal != nil { stepReveal(proxy) } else { restorePlace(proxy) }
  }

  /// The first time the screen shows an approval open, once its rows are in, it goes to the
  /// end and follows, held or not: the call's row ends the transcript, just above the card
  /// (fx-agents-arch `2026-12-05-approval-order-design.md`). It wins over the kept place.
  /// Show in Transcript wins over it: The user asked for that call, so with a reveal on its way, or
  /// its call shown and not yet scrolled from (`revealHolds`), the approval counts as
  /// followed and nothing moves. The gate can arrive after the rows the reveal finds its
  /// call in, so the reveal's end alone isn't enough. Only the approval the reveal met is
  /// skipped: once it goes, or another takes its place, the next one follows (arch/comms,
  /// 5 Dec). Only an approval: a question
  /// (`.reply`) leaves a held transcript where it is. Once followed, the user may scroll up
  /// again; nothing pulls him back until the next.
  private func followOpenApproval(_ proxy: ScrollViewProxy) {
    guard let transcript, let gate = transcript.gate, case .approve = gate else {
      // An approval gone: the reveal no longer holds. No gate yet (the reveal can come
      // before the watch attaches) leaves it holding.
      if followedApproval != nil { revealHolds = false }
      followedApproval = nil
      return
    }
    guard gate != followedApproval else { return }
    // Another approval in place of the one the reveal met follows as usual.
    if followedApproval != nil { revealHolds = false }
    if reveal != nil || revealHolds || state.callReveal?.ref == ref {
      trace("approval: the reveal wins")
      followedApproval = gate
      return
    }
    guard !transcript.isReplaying, !transcript.entries.isEmpty else { return }
    trace("approval: follow (entries \(transcript.entries.count))")
    followedApproval = gate
    placeTaken = true
    follow(proxy)
  }

  /// Opens where the user left this conversation (fx-agents-arch
  /// `2026-11-27-scroll-position-memory-design.md`): once its rows are in (no replay
  /// arriving), a held place is found again by time and the view held there, its capsule
  /// counting from the entry he had seen. Following, or nothing kept, opens at the end as
  /// before. The place is the top of its row: the offset into the row isn't kept.
  private func restorePlace(_ proxy: ScrollViewProxy) {
    guard !placeTaken, state.callReveal?.ref != ref, let transcript, let key = placeKey,
      !transcript.isReplaying, !transcript.entries.isEmpty
    else { return }
    placeTaken = true
    guard let place = state.places.transcripts.place(for: key),
      case .held(let entryID, _, let newAfter, _) = transcript.resolve(place)
    else { return }
    hold(at: entryID, newAfter: newAfter, proxy, anchor: .top)
  }

  /// Keeps where the transcript is as the screen goes: held at its top entry, or following.
  private func savePlace() {
    guard placeTaken, let transcript, let key = placeKey else { return }
    let held =
      isReadingUp ? topEntry.flatMap { transcript.place(at: $0, newAfter: heldAfter) } : nil
    state.places.transcripts.set(held ?? .following, for: key)
  }

  /// Holds the view with `entryID`'s row at `anchor`, the capsule counting after `newAfter`
  /// (the last entry now, if nil).
  private func hold(
    at entryID: Int, newAfter: Int?, _ proxy: ScrollViewProxy, anchor: UnitPoint
  ) {
    guard let group = TranscriptRowGroup.id(showing: entryID, in: TranscriptRowGroup.groups(rows))
    else { return }
    isReadingUp = true
    heldAfter = newAfter ?? entryIDs.last
    topEntry = entryID
    DispatchQueue.main.async { proxy.scrollTo(group, anchor: anchor) }
  }

  /// The reveal's next step (`CallReveal`): found, the call's row a third of the way down,
  /// held and flashed; an earlier page asked for (the watch sends it) or a wait, nothing
  /// yet; unreachable, the note.
  private func stepReveal(_ proxy: ScrollViewProxy) {
    guard var going = reveal else { return }
    guard let watch else { return trace("no watch") }
    let step = watch.step(&going)
    reveal = going
    if let transcript {
      trace(
        "\(step) (attached \(watch.isAttached), entries \(transcript.entries.count), replaying "
          + "\(transcript.isReplaying), loading \(transcript.isLoadingEarlier), running "
          + "\(transcript.isRunning))")
    }
    switch step {
    case .found(let entryID):
      reveal = nil
      hold(at: entryID, newAfter: nil, proxy, anchor: UnitPoint(x: 0.5, y: 0.33))
      flash(entryID)
      // The call's row opens, for the audit's link and the working line's tap alike (114834).
      showCall(entryID)
    case .loadEarlier, .wait:
      break
    case .unreachable:
      reveal = nil
      revealHolds = false
      withAnimation { revealNote = Self.unreachableNote }
      // It fades in 4 s: VoiceOver says it, rather than leave it to be found.
      AccessibilityNotification.Announcement(Self.unreachableNote).post()
      Task {
        try? await Task.sleep(for: .seconds(4))
        withAnimation { revealNote = nil }
      }
    }
  }

  /// Highlights the call's row for a moment, as the Mac does.
  private func flash(_ entryID: Int) {
    trace(
      "flash \(entryID), its row shown: \(TranscriptRowGroup.groups(rows).contains { $0.rows.contains { $0.entry == entryID } })"
    )
    flashedEntry = entryID
    Task {
      try? await Task.sleep(for: .seconds(1.5))
      if flashedEntry == entryID { flashedEntry = nil }
    }
  }

  /// One step of the reveal, for the UI tests' trace; nothing otherwise (the words aren't
  /// even built).
  private func trace(_ step: @autoclosure () -> String) {
    guard Self.tracesReveal else { return }
    revealTrace.append(step())
  }

  /// The interrupt button's icon: a plain stop again, in orange (arch backlog
  /// 20261127222756). It was a raised hand from 1.106.0 while dictation's recording was a
  /// red stop too; the mic now pulses while it listens, so the two no longer look alike.
  static let interruptSymbol = "stop.circle.fill"

  /// The conversation's name, and below it only its microspace's own name (1.102.0:
  /// no folders, state or working directory; `SessionHeader`), or an attached agent's file's
  /// name (arch/leadarch, 2026-12-02), with no icon, shrunk to fit rather than cut (1.131.0,
  /// The user, 22 Nov). The agent's progress is the header's next
  /// two rows, a strip under the bar (`AgentProgressStrip`), while it has one.
  private var header: some View {
    SessionHeader(
      title: title,
      heading: SessionHeaderText.agentHeading(
        SessionHeaderText.heading(location, on: state.harness(ref.pairingID)),
        file: SessionHeaderText.attachedFile(
          live: liveSummary.map(\.about), shown: shownFile, title: title)),
      home: HarnessRowText.home(liveSummary?.home),
      showsSymbol: false)
  }

  /// The session's summary; none while its id names another agent (`away`).
  private var liveSummary: HarnessSessionSummary? {
    guard watch?.away == nil else { return nil }
    return state.harness(ref.pairingID)?.summary(ref.session)
  }

  private var liveLocation: String? {
    guard watch?.away == nil else { return nil }
    return state.harness(ref.pairingID)?.sessions.first { $0.session == ref.session }?.location
  }

  /// The agent's name (`HarnessRowText.name`: its package folder's), kept once the session
  /// has ended and its summary has gone.
  private var title: String {
    listedName ?? shownTitle ?? ""
  }

  /// The package's name, else the conversation list's display name (150943).
  private var listedName: String? {
    HarnessRowText.name(
      liveSummary, among: state.harness(ref.pairingID)?.conversations.items,
      location: location)
  }

  private var location: String { liveLocation ?? shownLocation ?? "." }

  /// The agent's progress, from its summary.
  private var agentProgress: HarnessAgentProgress? { liveSummary?.progress }

  private var optionsMenu: some View {
    Menu {
      ControlGroup {
        Button("Smaller", systemImage: "textformat.size.smaller") {
          perform(.textSize(smaller: true))
        }
        Button("Larger", systemImage: "textformat.size.larger") {
          perform(.textSize(smaller: false))
        }
      }
      Button("Copy Whole Transcript", systemImage: "doc.on.doc") {
        perform(.copyTranscript)
      }
      if notAnAgent == nil {
        toolCallsButton
        modelOutputButton
      }
      folderAgentItems
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .accessibilityLabel("Options")
  }

  /// The agent runs on its microspace's emergency provider: the badge and the red composer.
  private var onEmergency: Bool { liveSummary?.agentEmergency == true }

  /// What an agent that isn't running yet will start with (isos-3, 054643): its summary's
  /// `starts_with`, else its conversation's listing's (an agent mid-start
  /// keeps it until MICA's `provider-changed`).
  private var startsWith: HarnessStartsWith? {
    if let startsWith = liveSummary?.startsWith { return startsWith }
    guard let stamp = liveSummary?.conversation,
      let items = state.harness(ref.pairingID)?.conversations.items
    else { return nil }
    return items.first { $0.stamp == stamp && $0.location == location }?.startsWith
  }

  /// The agent's stop items (`AgentStopItem.items`, as its row's and the Mac's), each greyed
  /// unless it applies: Stop Now asks first, as Stop Agent did; Stop After This Turn and
  /// Carry On go at once, the state following in the summary. Before the list has it (or
  /// away), Stop Now alone.
  @ViewBuilder private func stopItems(on harness: HarnessConnection?, stopNowEnabled: Bool)
    -> some View
  {
    let items =
      watch?.away == nil ? harness?.stopItems(ref.session) ?? [.stopNow] : [.stopNow]
    ForEach(items, id: \.self) { item in
      let applies = item.applies(to: liveSummary?.stop)
      switch item {
      case .stopNow:
        Button(item.title, systemImage: item.systemImage, role: .destructive) {
          confirmingStop = true
        }
        .disabled(!stopNowEnabled || !applies)
      case .stopAfterTurn, .carryOn:
        Button(item.title, systemImage: item.systemImage) { setStop(item == .stopAfterTurn) }
          .disabled(harness == nil || watch?.hasEnded != false || agentEnding != nil || !applies)
      }
    }
  }

  /// The agent's items, as its row's menu (`AgentMenuItem`, harmonise isos-7): Start
  /// (greyed: it runs), Restart, Sleep, Wake and the stop items, then Keep Awake.
  @ViewBuilder private var folderAgentItems: some View {
    // Sleep is the harness's `pause` (fx-macroharness 1.5.0): only idle at its prompt with
    // nothing queued and no pause going (`canPause`), and never while it is kept awake; a
    // refusal's reason goes in the transcript. Wake is live for an asleep agent (`unpause`,
    // scki 6.32.0) only where the harness and the agent's MICA take it. Keep Awake is live
    // only where its MICA offers it (`can_stay_awake`).
    let harness = state.harness(ref.pairingID)
    let asleep = harness?.isPausedAgent(ref.session) == true
    Section {
      Button(AgentMenuItem.start.title, systemImage: AgentMenuItem.start.systemImage) {}
        .disabled(true)
      // Where the hub offers them (`canRestartInPlace`, `offersAgentStop`) Restart and the
      // stops work whatever the agent is doing, mid-turn included; the pending state shows
      // over the composer.
      Button(AgentMenuItem.restart.title, systemImage: AgentMenuItem.restart.systemImage) {
        restart()
      }
      .disabled(restartFlow.inFlight || agentEnding != nil || !canRestart)
      Button(AgentMenuItem.sleep.title, systemImage: AgentMenuItem.sleep.systemImage) {
        watch?.pause()
      }
      .disabled(asleep || watch?.canPause != true || liveSummary?.agentStaysAwake == true)
      Button(AgentMenuItem.wake.title, systemImage: AgentMenuItem.wake.systemImage) {
        if let harness { unpause(on: harness) }
      }
      .disabled(!asleep || harness?.canUnpause(ref.session) != true)
      stopItems(
        on: harness,
        stopNowEnabled: watch?.hasEnded == false && watch?.away == nil && agentEnding == nil)
    }
    Section {
      KeepAwakeItem(staysAwake: liveSummary?.agentStaysAwake == true) { keepAwake in
        if let harness { setStayAwake(keepAwake, on: harness) }
      }
      .disabled(harness == nil || liveSummary?.agentCanStayAwake != true)
    }
  }

  // MARK: What MICA is waiting for

  @ViewBuilder private var controls: some View {
    VStack(spacing: 10) {
      if let ending = agentEnding, watch?.hasEnded != true {
        // The hub is restarting or stopping the agent (`agent_ending`), mid-turn or not.
        Label {
          Text(ending.words)
        } icon: {
          ProgressView().controlSize(.small)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("agent-ending")
      }
      if let watch, let away = watch.away {
        // FXMacroscope relaunched, and the agent isn't back under this id: the screen moves
        // when it is (`relocations`), and says so meanwhile; Restart resumes it by hand.
        awayLine(away)
        composer(watch).disabled(true)
      } else if let watch, !watch.hasEnded, watch.problem == nil, watch.isCatchingUp {
        // The transcript is from before a gap: its gate may be long gone, so nothing
        // answers it until the catch-up is in (`HarnessAgentWatch.isCatchingUp`).
        Label {
          Text("Catching up with the Mac…")
        } icon: {
          ProgressView().controlSize(.small)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("catching-up")
        composer(watch).disabled(true)
      } else if let watch, !watch.hasEnded, watch.problem == nil {
        if watch.isBehind { behindLine }
        switch watch.transcript.gate {
        case .approve(let command, let detail)?: approvalCard(watch, command: command, detail: detail)
        case .reply(let request)?: questionCard(watch, request: request)
        default: composer(watch)
        }
      } else if let watch {
        // Ended, or a problem: the line says why, over the composer greyed out, not
        // gone (1.33.0, "grey out, don't hide").
        Text(watch.problem ?? "MICA has ended. Restart it from Options.")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
        composer(watch).disabled(true)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    // The composer's strip takes the same tint, where he decides to send (091521).
    .background {
      if let agentColour {
        AgentTintFill(name: agentColour, identifier: "agent-colour-composer")
      } else {
        Rectangle().fill(.bar).ignoresSafeArea()
      }
    }
  }

  /// The catch-up didn't come in time (`HarnessAgentWatch.isBehind`): the controls work, but
  /// the transcript may be from before the gap; Retry attaches again for a whole catch-up
  /// (104248, cause 1).
  private var behindLine: some View {
    HStack(spacing: 8) {
      Image(systemName: "clock.arrow.circlepath")
      Text(Self.behindWords)
      Spacer(minLength: 0)
      if harness?.status.isRefused != true { retryButton { harness?.reattach(ref.session) } }
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("not-caught-up")
  }

  nonisolated static let behindWords = "Not caught up with the Mac."

  private func approvalCard(_ watch: HarnessAgentWatch, command: String, detail: String)
    -> some View
  {
    // A plain approval is drawn as the mockup's panel 5 (item 120439): the tool and what it
    // asks, a field for the command, a rule, the comment box, then Deny, Approve for 5
    // Minutes and Approve in one row, in the Mac's order. A gate with choices keeps its card.
    if ApprovalChoiceButtons(watch.transcript.gateChoices) == nil {
      return AnyView(plainApprovalCard(watch, command: command))
    }
    let card = ApprovalChoiceButtons.card(command: command, choices: watch.transcript.gateChoices)
    return AnyView(VStack(alignment: .leading, spacing: 10) {
      // Primary text, not red: the prompt is the transcript's own voice (scopekit 6.3.0).
      Label(card.heading, systemImage: "hand.raised.fill")
        .font(.headline)
        .transcriptTone(TranscriptStyle.approvalPromptTone)
      AskScroll(maxHeight: askMaxHeight) {
        VStack(alignment: .leading, spacing: 10) {
          Text(card.text)
            .font(card.plain ? .callout : .system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .accessibilityIdentifier("ask-text")
          if !detail.isEmpty {
            DisclosureGroup("Show Details", isExpanded: $showingDetail) {
              Text(ToolFormat.yamlLines(from: detail).joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
          }
        }
      }
      TextField("Comment (optional)", text: $comment)
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("approval-comment")
      if let choices = ApprovalChoiceButtons(watch.transcript.gateChoices) {
        choiceButtons(watch, choices)
      }
    })
  }

  /// The gate's `TOOL: command` split in two (a command with no tool in front is all command).
  nonisolated static func approvalParts(_ command: String) -> (tool: String?, command: String) {
    guard let colon = command.range(of: ": "), !command[..<colon.lowerBound].contains(" ")
    else { return (nil, command) }
    return (String(command[..<colon.lowerBound]), String(command[colon.upperBound...]))
  }

  /// The commands of an approval: the non-blank lines of its text, one field each. The Mac's
  /// rule (`ToolCallsLook.commands(in:arguments:)` in fx-macroscope's ToolCallsSlotView.swift);
  /// copied here, as the phone can't import that app target. It could move to MacsShared.
  nonisolated static func approvalCommands(_ text: String) -> [String] {
    // Each line stays as it is (an indented continuation keeps its indent); only blank ones go.
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return lines.isEmpty ? [text] : lines
  }

  private func plainApprovalCard(_ watch: HarnessAgentWatch, command: String) -> some View {
    let parts = Self.approvalParts(command)
    let commands = Self.approvalCommands(parts.command)
    return VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "terminal").foregroundStyle(.secondary)
        Text("\(Text(parts.tool ?? "A call").bold()) needs your approval to run outside the sandbox")
          .transcriptTone(TranscriptStyle.approvalPromptTone)
      }
      .font(.subheadline)
      AskScroll(maxHeight: askMaxHeight) {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(commands.enumerated()), id: \.offset) { index, line in
            // The Mac's caption, only when there are several commands.
            if commands.count > 1 {
              Text("Command \(index + 1) of \(commands.count)")
                .font(.footnote.bold()).foregroundStyle(.secondary)
            }
            Text(line)
              .font(.system(.callout, design: .monospaced))
              .textSelection(.enabled)
              .padding(.horizontal, 10)
              .padding(.vertical, 8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
              .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
              .accessibilityIdentifier(index == 0 ? "ask-text" : "ask-text-\(index + 1)")
          }
        }
      }
      Divider()
      TextField("Comment, sent with your answer (optional)", text: $comment)
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("approval-comment")
      yesNoButtons(watch, command: command)
    }
  }

  /// A gate with choices (the cold-resume gate, isos-5): one full-width button each, the
  /// default first and prominent, Cancel last in the cancel role; no five-minute or read
  /// pass, which belong to a y/N approval. No Return shortcut (isos-5 part 2): a cold resume
  /// costs a re-read, so Send needs a tap on its button.
  private func choiceButtons(_ watch: HarnessAgentWatch, _ choices: ApprovalChoiceButtons)
    -> some View
  {
    VStack(spacing: 8) {
      ForEach(choices.buttons) { choice in
        if choice.isDefault {
          Button {
            decide(watch, choice.id)
          } label: {
            Text(choice.label).frame(maxWidth: .infinity, minHeight: Self.approvalButtonHeight)
          }
          .buttonStyle(.borderedProminent)
          .tint(TranscriptStyle.approveButtonTone.color)
          .accessibilityIdentifier(ApprovalChoiceButtons.identifier(choice.id))
        } else {
          Button(role: choice.isCancel ? .cancel : nil) {
            decide(watch, choice.id)
          } label: {
            Text(choice.label).frame(maxWidth: .infinity, minHeight: Self.approvalButtonHeight)
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier(ApprovalChoiceButtons.identifier(choice.id))
        }
      }
    }
    .controlSize(.large)
  }

  /// A plain approval: Deny and Approve, and the pass it offers beside them.
  @ViewBuilder
  private func yesNoButtons(_ watch: HarnessAgentWatch, command: String) -> some View {
    // At a Chrome prompt that offers the read pass the card has "Approve reads on HOST"
    // (answer `r`) and no five-minute pass; nor at any other `chrome-*` call, which MICA
    // opens no pass for (scopekit 6.26.0); elsewhere, the five-minute pass (`ApprovalOffer`).
    let offer = watch.transcript.approvalOffer ?? ApprovalOffer()
    // The Mac's order and widths (the mockup's panel 5): Deny and Approve as wide as their
    // words, the five-minute pass between them taking the rest, each 44 pt tall.
    HStack(spacing: 8) {
      Button {
        decide(watch, "n")
      } label: {
        Text("Deny").frame(minWidth: 40, minHeight: Self.approvalButtonHeight)
      }
      .buttonStyle(.bordered)
      if offer.offersFiveMinutes(command: command) {
        Button {
          decide(watch, "5")
        } label: {
          // One line when it fits; on the smallest phone or at a larger text size, two whole
          // lines, never cut ("Approve for 5 Minut…").
          ViewThatFits(in: .horizontal) {
            Text("Approve for 5 Minutes").lineLimit(1).fixedSize(horizontal: true, vertical: false)
            Text("Approve for 5 Minutes").multilineTextAlignment(.center)
          }
          .font(.subheadline)
          .frame(maxWidth: .infinity, minHeight: Self.approvalButtonHeight)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Approves this, and every unsandboxed call for the next five minutes")
      } else {
        Spacer(minLength: 0)
      }
      Button {
        decide(watch, "y")
      } label: {
        Text("Approve").frame(minWidth: 52, minHeight: Self.approvalButtonHeight)
      }
      .buttonStyle(.borderedProminent)
      .tint(TranscriptStyle.approveButtonTone.color)
    }
    // Regular, not large: the large capsule's side padding left the middle button's words cut
    // ("Approve for 5 Minut…"); each is 44 pt tall by its own frame anyway.
    .controlSize(.regular)
    if let title = offer.readPassTitle {
      Button(title) { decide(watch, ApprovalOffer.readPassAnswer) }
        .font(.footnote)
        .frame(maxWidth: .infinity, minHeight: Self.approvalButtonHeight)
        .accessibilityIdentifier("approve-reads")
        .accessibilityHint(offer.readPassHelp ?? "")
    }
  }

  /// An approval button is 44 pt tall (the Mac's is 30): a thumb needs it (142117).
  nonisolated static let approvalButtonHeight: CGFloat = 44

  private var askMaxHeight: CGFloat {
    max(80, (screenHeight > 0 ? screenHeight : 600) / 3)
  }

  private func questionCard(_ watch: HarnessAgentWatch, request: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Micah Asks", systemImage: "questionmark.bubble.fill")
        .font(.headline)
        .transcriptTone(.accent)
      // A question is markdown (mitp's `docs/markdown.md`: `ask-human` requests are written
      // in it), drawn by the answers' shared view; an approval's command stays plain.
      AskScroll(maxHeight: askMaxHeight) {
        // One container carries the id; its blocks stay readable inside it.
        TranscriptMarkdownView(markdown: request)
          .textSelection(.enabled)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("ask-text")
      }
      TextField("Your answer", text: $answer, axis: .vertical)
        .lineLimit(2...6)
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("answer-field")
      HStack {
        Button("Withdraw") { watch.interrupt() }
          .accessibilityHint("Answer nothing: Micah ends the turn")
        Spacer()
        Button("Send Answer") {
          if watch.submit(answer) { answer = "" }
        }
        .buttonStyle(.borderedProminent)
        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }

  private func composer(_ watch: HarnessAgentWatch) -> some View {
    let atPrompt = watch.transcript.gate == .prompt
    // Something is queued to add to: Send adds to it, and a long press offers a new entry
    // (the agents-mail design, the user's default).
    let appends = !atPrompt && watch.appendTarget != nil
    return VStack(alignment: .leading, spacing: 6) {
      if !watch.queued.isEmpty || !watch.transcript.queuedSends.isEmpty {
        HarnessQueueList(
          entries: watch.queued, sends: watch.transcript.queuedSends,
          withdrawing: watch.withdrawing,
          me: state.harness(ref.pairingID)?.clientID,
          putBack: { watch.putBackQueuedSend($0) }
        ) { watch.unqueue($0) }
      }
      if let context = editorContext(watch) {
        EditorContextChip(label: context.label) {
          state.harness(ref.pairingID)?.dismissEditorFocus()
        }
      }
      // The buttons are centred on the field, whether it is one line or several (15 Nov).
      HStack(alignment: .center, spacing: 8) {
        TextField(
          atPrompt
            ? "Message Micah" : appends ? "Add to the queued message" : "Queue a message for Micah",
          text: $draft.text,
          axis: .vertical)
          .id(draft.field)  // a fresh field on each send (`ComposerDraft`)
          .lineLimit(1...5)
          .textInputAutocapitalization(.sentences)
          .focused($composerFocused)
          .returnSends { if !draft.isBlank { send(watch) } }
          .padding(.leading, 12)
          .padding(.trailing, DictateButton.isDrawn(isDemo: state.isDemo) ? 42 : 12)
          .padding(.vertical, 8)
          // A fill that shows against the bar, focused (the input blue) or not, with a hairline
          // edge in both: the old `secondarySystemBackground` was near the bar's own colour.
          // Red while the agent runs on the emergency provider (em-isos-1).
          .background(
            onEmergency
              ? Color.red.opacity(composerFocused ? 0.18 : 0.1)
              : composerFocused ? Color.humanInput : Color.composerFill,
            in: RoundedRectangle(cornerRadius: 18)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 18)
              .strokeBorder(
                onEmergency
                  ? Color.red.opacity(0.8)
                  : composerFocused ? Color.accentColor.opacity(0.5) : Color(uiColor: .separator),
                lineWidth: onEmergency ? 1.5 : 1)
          )
          .accessibilityIdentifier("message-field")
          // The mic inside the field, at its trailing end, vertically centred on the field
          // however many lines it has (15 Nov).
          .trailingMic { DictateButton(inFront: $dictatedInFront, startNow: $dictateNow) }
        // At most two buttons beside the field: Send at the prompt; Interrupt while MICA works,
        // with Queue always beside it, disabled until text is typed (1.137.1: The user lost
        // sight of how to queue when it showed only with text; arch backlog 20261122051627).
        if watch.transcript.isWorking {
          Button {
            watch.interrupt()
          } label: {
            Image(systemName: Self.interruptSymbol)
              .font(.system(size: 30))
              .frame(width: 30, height: 30)
          }
          .tint(.orange)
          .accessibilityLabel("Interrupt")
        }
        Button {
          send(watch)
        } label: {
          Image(
            systemName: atPrompt
              ? "arrow.up.circle.fill" : appends ? "text.append" : "text.badge.plus"
          )
          .font(.system(size: atPrompt ? 30 : 24))
          .frame(width: 30, height: 30)
        }
        .disabled(draft.isBlank)
        .accessibilityLabel(atPrompt ? "Send" : appends ? "Add to Queued" : "Queue")
        .contextMenu {
          if appends && !draft.isBlank {
            Button("Add to Queued", systemImage: "text.append") { send(watch) }
            Button("Queue as New", systemImage: "text.badge.plus") { send(watch, asNew: true) }
          }
        }
      }
      if appends {
        Text(Self.appendHint)
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("append-hint")
      }
      // The status block (isos-8, item 142724; fx-agents-arch
      // `docs/2026-12-03-context-bar-cache-ring-design.md`): scopekit's `ComposerStatusView`,
      // the chain `claude-code (anthropic2) › large (opus-5-5)`, then the context bar and
      // `42%`, then the prompt cache's disc and time (`37 min`; scopekit 22.0.0): one line,
      // or the chain above the rest when one won't fit; a part with nothing known is left
      // out. "—" while nothing at all is known (1.33.0, "grey out, don't hide"). Before MICA's `provider-changed`, or once it is stopped, an agent not running
      // says, dimmed, what it will start with (isos-3, isos-5): `Starts on claude-code
      // (anthropic1) › large (opus)`, one line with no bar and no ring.
      let startsLine =
        Self.showsStartsWith(watch.transcript) ? Self.startsWithLine(startsWith) : nil
      let chain = status(watch.transcript).runsOn
      let percent = watch.transcript.contextPercent
      let isEstimate = watch.transcript.contextIsEstimate
      let expiresAt = watch.transcript.cacheExpiresAt
      let limits = agentLimits(watch.transcript)
      HStack(spacing: 0) {
        if onEmergency {
          EmergencyBadge()
            .padding(.trailing, 6)
        }
        if let startsLine {
          // One line while it fits; else the usage part drops under the words, then shows one
          // window, then none, so nothing runs off the edge at a large text size (175623).
          let words = Text(startsLine)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .truncationMode(.middle)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
              words.fixedSize()
              UsageLimitsPart(limits: limits).font(.caption)
              Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
              words
              UsageLimitsPart(limits: limits).font(.caption)
            }
            VStack(alignment: .leading, spacing: 2) {
              words
              UsageLimitsPart(limits: limits, count: 1).font(.caption)
            }
            words
          }
          .accessibilityLabel(startsLine + ", " + limits.spoken())
          Spacer(minLength: 0)
        } else if chain == nil && percent == nil && expiresAt == nil {
          Text("—")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel("No provider or context yet")
          Spacer(minLength: 0)
        } else {
          // 175634: `~38%` while the percent is miha's estimate, before the first real call.
          ComposerStatusView(
            chain: chain, contextPercent: percent, contextEstimate: isEstimate,
            cacheExpiresAt: expiresAt, limits: limits)
        }
      }
      // The line's bar, disc and times are fixed-width parts: at the accessibility text sizes
      // they pushed the whole composer wider than the screen (175623, iPhone 17e). The line
      // stops growing at the largest ordinary size; the limits sheet (a tap) has the detail.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .contentShape(Rectangle())
      .onTapGesture { showingLimits = true }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityHint("Opens the usage limits")
      .accessibilityIdentifier("status-line")
      // A grabber just above the on-screen keyboard, full width (past the bar's padding):
      // drag it down, or tap it, to put the keyboard away. Not with a hardware keyboard.
      if composerFocused && SoftwareKeyboard.shared.isShown {
        KeyboardGrabber { composerFocused = false }
          .padding(.horizontal, -12)
          .padding(.bottom, -10)
      }
    }
  }

  /// The editor's file the next message carries (the chip's), or nil: the setting is off, the
  /// agent's MICA doesn't read one, the cursor was last in another microspace's file, or the
  /// chip was dismissed.
  private func editorContext(_ watch: HarnessAgentWatch) -> EditorContext? {
    state.harness(ref.pairingID)?.editorContext(
      forAgentAt: liveLocation ?? shownLocation, sends: sendsEditorContext,
      reads: watch.transcript.readsEditorContext)
  }

  /// The provider's label, the Claude account, the tier and the model, then the context fill,
  /// from MICA's last prompt (items 051920, 085024).
  private func status(_ transcript: MicaTranscript) -> (runsOn: String?, context: String?) {
    Self.statusLines(
      provider: transcript.provider, model: transcript.model, account: transcript.account,
      tier: transcript.tier, contextPercent: transcript.contextPercent,
      contextEstimate: transcript.contextIsEstimate)
  }

  /// The usage limits of the account this agent runs on (or, stopped, will start on), from its
  /// chain, the Claude accounts line and the board (175623; scopekit's `ComposerLimits`).
  private func agentLimits(_ transcript: MicaTranscript?) -> ComposerLimits {
    limitsPick(transcript).limits
  }

  /// The one pick of provider and account for the line and the sheet: the live chain's, or the
  /// start-with's when the Starts on line shows (`showsStartsWith`).
  private func limitsPick(_ transcript: MicaTranscript?) -> LimitsPick {
    let live = transcript.flatMap { Self.showsStartsWith($0) ? nil : $0 }
    return Self.limitsPick(
      provider: live?.provider ?? startsWith?.provider, account: live?.account ?? startsWith?.account,
      accounts: state.claudeAccounts, board: state.usageLimits)
  }

  /// What the line and the sheet show for an agent (175623).
  struct LimitsPick: Equatable {
    var limits: ComposerLimits
    var isClaude: Bool
    /// The account whose figures show: the chain's, else (Claude Code) the active account's.
    var account: String?
  }

  /// The provider as scopekit's `ComposerLimits` wants it: Claude Code's family (`Claude Code`,
  /// `claude`, `claude-code/opus`, none yet) as a `claude-code` label, another provider lowercased.
  static func limitsProvider(_ provider: String?) -> String {
    let label = (provider ?? "").lowercased().replacingOccurrences(of: " ", with: "-")
    // `claude` is the demo's, and an old MICA's, name for Claude Code.
    if label.isEmpty || label == "claude" { return ComposerLimits.claudeCode }
    return ComposerLimits.isClaudeCode(label) ? label : splitProvider(label).provider ?? label
  }

  static func limitsPick(
    provider: String?, account: String?, accounts: ClaudeAccounts?, board: [MicaUsageLimits]
  ) -> LimitsPick {
    let name = limitsProvider(provider)
    let chain = account.flatMap { $0.isEmpty ? nil : $0 }
    let isClaude = ComposerLimits.isClaudeCode(name)
    return LimitsPick(
      limits: ComposerLimits.forAgent(
        provider: name, account: chain, accounts: accounts, board: board),
      isClaude: isClaude, account: chain ?? (isClaude ? accounts?.active?.name : nil))
  }

  static func limits(
    provider: String?, account: String?, accounts: ClaudeAccounts?, board: [MicaUsageLimits]
  ) -> ComposerLimits {
    limitsPick(provider: provider, account: account, accounts: accounts, board: board).limits
  }

  /// The Starts on line may show: before the transcript knows its provider, or once the agent
  /// sleeps (a Stop keeps the last provider, which would leave the stale live line).
  static func showsStartsWith(_ transcript: MicaTranscript) -> Bool {
    transcript.provider == nil || transcript.isAsleep
  }

  /// "Starts on claude-code (anthropic1) › large (opus)": what an agent not running yet will
  /// start with, in the live line's trail, as the Mac's `TranscriptStatus.startsWith`
  /// (isos-5, item 184507); nil with nothing to say.
  static func startsWithLine(_ startsWith: HarnessStartsWith?) -> String? {
    guard let startsWith, !startsWith.isEmpty,
      let trail = trail(
        provider: startsWith.provider, account: startsWith.account, tier: startsWith.tier,
        model: startsWith.model)
    else { return nil }
    return "Starts on " + trail
  }

  /// The status block's words (items 051920, 142724, 085024): the chain (`claude-code (work)
  /// › large (opus-5-5)`), then the context fill (`62% of context`), which the bar draws;
  /// each nil when there is nothing to say.
  static func statusLines(
    provider: String?, model: String? = nil, account: String?, tier: String? = nil,
    contextPercent: Int?, contextEstimate: Bool = false
  ) -> (runsOn: String?, context: String?) {
    (
      trail(provider: provider, account: account, tier: tier, model: model),
      contextPercent.map { ComposerStatusView.contextText($0, estimate: contextEstimate) }
    )
  }

  /// "claude-code (work) › large (opus-5-5) · 62% of context": `statusLines` read as one,
  /// the context after the chain; nil when there is none of them.
  static func statusLine(
    provider: String?, model: String? = nil, account: String?, tier: String? = nil,
    contextPercent: Int?, contextEstimate: Bool = false
  ) -> String? {
    let lines = statusLines(
      provider: provider, model: model, account: account, tier: tier,
      contextPercent: contextPercent, contextEstimate: contextEstimate)
    let parts = [lines.runsOn, lines.context].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: dot)
  }

  /// Between the joined line's parts, and the agent row's.
  nonisolated static let dot = " · "

  /// The chain, `claude-code (anthropic2) › large (opus-5-5)`: `chainSteps` joined by
  /// scopekit's `StatusChain.text` (item 142724), as the Mac's `TranscriptStatus.trail`.
  /// Nil when there is none of them.
  nonisolated static func trail(
    provider: String?, account: String?, tier: String?, model: String? = nil
  ) -> String? {
    StatusChain.text(chainSteps(provider: provider, account: account, tier: tier, model: model))
  }

  /// The chain's steps (item 085024, the user 2026-12-05): the provider's label in lower case,
  /// with the Claude account in brackets after it, then the tier with the model in brackets:
  /// `claude-code (anthropic2)`, `large (opus-5-5)`.
  /// - the label, never the display name (the agent row keeps that, `trailSteps`); an older
  ///   MICA's `Claude Code` reads `claude-code`; a tier-run agent's `claude-code/opus` is
  ///   split at its first `/`, and its model used when MICA sent none
  /// - the account as for `trailSteps`: Claude Code's family alone, its shown name
  nonisolated static func chainSteps(
    provider: String?, account: String?, tier: String?, model: String? = nil
  ) -> [String] {
    let (provider, labelModel) = splitProvider(provider)
    var steps: [String] = []
    if let provider, !provider.isEmpty {
      let label = provider == ProviderDisplayName.claudeCode ? "claude-code" : provider.lowercased()
      let account =
        ProviderDisplayName.isClaudeCode(provider)
        ? account.flatMap { $0.isEmpty ? nil : ClaudeAccountName.shown($0) } : nil
      steps.append(account.map { "\(label) (\($0))" } ?? label)
    }
    if let tierAndModel = StatusChain.tierAndModel(
      tier: tier, model: StatusChain.modelName(model) ?? labelModel)
    {
      steps.append(tierAndModel)
    }
    return steps
  }

  /// Name, account, then tier and model, for the agent row (item
  /// 051920, fx-agents-arch `docs/product-backlog/20261203051920-composer-status-order.md`;
  /// item 142724 for the tier and model):
  /// - the provider by the name MICA sends, else the label's guess (`ProviderDisplayName`)
  /// - the account only when the provider's label is Claude Code's family
  ///   (`ProviderDisplayName.isClaudeCode`, whatever name it shows), MICA's name for it (never
  ///   an email), already cleaned and cut by scopekit (`UntrustedText`)
  /// - the tier with the model in brackets, by `StatusChain.tierAndModel`: `large (opus-5-5)`,
  ///   the model as the config names it, lowercase, `claude-` dropped; a label with one in it
  ///   (`claude-code/opus`, as a tier-run agent's comes) is split at its first `/`, and its
  ///   model used when MICA sent none
  ///
  /// The agent list's row (`HarnessRowText.detail`) alone uses them (isos-5); the status
  /// line has its own (`chainSteps`).
  nonisolated static func trailSteps(
    provider: String?, displayName: String? = nil, account: String?, tier: String?,
    model: String? = nil
  ) -> [String] {
    let (provider, labelModel) = splitProvider(provider)
    let hasProvider = !(provider ?? "").isEmpty
    let name =
      hasProvider ? provider.map { ProviderDisplayName.of($0, displayName: displayName) } : nil
    let steps = [
      name,
      // Claude Code's alone: no other provider has a Claude account (item 051920). Decided by
      // the label, as a `display-name` is the user's free text. The account's name shown, not the
      // stored one: `default` reads `anthropic1` (scopekit 20.3.0).
      hasProvider && provider.map(ProviderDisplayName.isClaudeCode) == true
        ? account.flatMap { $0.isEmpty ? nil : ClaudeAccountName.shown($0) } : nil,
      StatusChain.tierAndModel(tier: tier, model: StatusChain.modelName(model) ?? labelModel),
    ]
    return steps.compactMap(\.self)
  }

  /// `claude-code/opus` → (`claude-code`, `opus`); a label with no `/` as it is, no model.
  nonisolated static func splitProvider(_ label: String?) -> (provider: String?, model: String?) {
    guard let label, let slash = label.firstIndex(of: "/") else { return (label, nil) }
    let model = String(label[label.index(after: slash)...])
    return (String(label[..<slash]), model.isEmpty ? nil : model)
  }

  // MARK: Acting

  // `send` sends at the prompt and queues otherwise (`HarnessAgentWatch.submit`).

  /// `refocusing`: the new field takes the keyboard, as after a tap on Send; dictation sends
  /// without it.
  /// Under the composer while Send adds to the queued message (the Mac's "⌥↩ new message").
  static let appendHint = "Adds to the queued message · Hold Send for a new one"

  /// `asNew`: queue it as an entry of its own, not added to the last queued one.
  private func send(_ watch: HarnessAgentWatch, refocusing: Bool = true, asNew: Bool = false) {
    if let command = ScopeCommand.parse(draft.text) {
      // The app's own: it never reaches the agent. One it acts on empties the field; one
      // it only explains stays there to be fixed, as a shell line does.
      if command.acts { _ = draft.take() }
      perform(command)
      return
    }
    if HarnessAgentWatch.isShellLine(draft.text) {
      failure = HarnessAgentWatch.noShellNote
      return
    }
    // Sent or queued: the field empties at once, ready for the next message, which
    // queues behind it while MICA works. Refused outright, the text stays.
    if watch.submit(draft.text, editorContext: editorContext(watch), asNew: asNew) {
      _ = draft.take()
      if refocusing { refocus() }
      followNow += 1
    }
  }

  /// A scope command, typed or from the Options menu.
  private func perform(_ command: ScopeCommand) {
    switch command {
    case .textSize(let smaller):
      textSize = ScopeCommand.nextTextSize(textSize, smaller: smaller)
    case .copyTranscript:
      UIPasteboard.general.string = transcript?.plainText ?? ""
    case .elsewhere(let name):
      failure = ScopeCommand.elsewhereNote(name)
    case .usage(let note):
      failure = note
    }
  }

  /// What the screen says while its agent is away after FXMacroscope relaunched: waiting
  /// for the Mac's resume queue, or not coming back (Restart works in both).
  @ViewBuilder private func awayLine(_ away: HarnessAgentWatch.Away) -> some View {
    switch away {
    case .waiting:
      Label {
        Text(Self.waitingWords)
      } icon: {
        ProgressView().controlSize(.small)
      }
      .font(.footnote)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity)
      .accessibilityIdentifier("agent-waiting")
    case .notBack:
      Text(Self.notBackWords)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("agent-not-back")
    }
  }

  static let waitingWords = "Waiting for the Mac to bring this agent back…"
  static let notBackWords = "This agent isn't running on the Mac now. Restart resumes it."

  /// A transcript from FXDictate: appended to the draft, and sent at once by
  /// `DictateButton.sendsAtOnce`'s rule (as Send would: queued while MICA works).
  private func dictated(_ text: String) {
    let sends = DictateButton.sendsAtOnce(
      inFront: dictatedInFront, draftBlank: draft.isBlank, focused: composerFocused)
    dictatedInFront = false
    if sends { draft.text = "" }
    draft.insertDictated(text)
    if sends, let watch, !draft.isBlank { send(watch, refocusing: false) }
  }

  /// The new field takes the keyboard once it's on screen.
  private func refocus() {
    Task { @MainActor in composerFocused = true }
  }

  private func decide(_ watch: HarnessAgentWatch, _ answer: String) {
    if watch.decide(answer, comment: comment) {
      comment = ""
      showingDetail = false
      followNow += 1
    }
  }

  /// Stop After This Turn (`stop`) or Carry On; a refusal shows in the alert.
  private func setStop(_ stop: Bool) {
    guard let harness = state.harness(ref.pairingID) else { return }
    Task {
      if let refusal = await harness.setStopAfterTurn(stop, for: ref.session) {
        failure = HarnessRowText.couldNot(
          stop ? "stop it after this turn" : "let it carry on", refusal)
      }
    }
  }

  private func stop() {
    guard let harness = state.harness(ref.pairingID) else { return }
    Task {
      if let text = await harness.stop(ref.session) { failure = text }
    }
  }

  /// The session as Restart needs it: from the list while it's listed, else what the
  /// screen kept, so an ended session restarts too, and one whose id names another agent
  /// now (`away`) resumes its conversation without touching that agent (`detached`).
  private var restartTarget: HarnessConnection.RestartTarget? {
    if watch?.away == nil, let listed = state.harness(ref.pairingID)?.restartTarget(ref.session) {
      return listed
    }
    guard let shownLocation else { return nil }
    return HarnessConnection.RestartTarget(
      session: ref.session, kind: HarnessKinds.agent, location: shownLocation,
      conversation: shownConversation, detached: watch?.away != nil)
  }

  /// What the hub is doing to the session's agent, from its summary.
  private var agentEnding: HarnessConnection.AgentEnding? {
    guard watch?.away == nil else { return nil }
    return state.harness(ref.pairingID)?.agentEnding(ref.session)
  }

  /// Whether Restart can go: in place where the hub offers it (it needs no conversation
  /// from here), else by resuming the conversation, which must be known.
  private var canRestart: Bool {
    guard let target = restartTarget else { return false }
    if state.harness(ref.pairingID)?.canRestartInPlace(target) == true { return true }
    return target.conversation != nil
  }

  /// Keep Awake, ticked or not (`/stay-awake-on`, `/stay-awake-off`); a refusal's reason
  /// goes in the transcript.
  private func setStayAwake(_ on: Bool, on harness: HarnessConnection) {
    let session = ref.session
    Task {
      if let refusal = await harness.setStayAwake(session, on: on) {
        let reason = refusal.hasSuffix(".") ? String(refusal.dropLast()) : refusal
        watch?.transcript.note("Couldn't change whether it sleeps: \(reason).")
      }
    }
  }

  /// Wakes the agent (`unpause`): it comes back idle at its prompt. A refusal's reason
  /// goes in the transcript, as Sleep's does.
  private func unpause(on harness: HarnessConnection) {
    let session = ref.session
    Task {
      if let refusal = await harness.unpause(session) {
        let reason = refusal.hasSuffix(".") ? String(refusal.dropLast()) : refusal
        watch?.transcript.note("Couldn't wake it: \(reason).")
      }
    }
  }

  /// The summary saying what the agent is doing.
  private var agentState: HarnessSessionSummary? { liveSummary }

  /// Restarts the session (after the Mac's question while it runs), then shows the new
  /// one in this screen's place.
  private func restart() {
    guard let harness = state.harness(ref.pairingID), let target = restartTarget else { return }
    let status: SessionStatusKind? =
      watch?.hasEnded == true || watch?.away != nil
      ? nil : HarnessRowText.status(agentState)
    let old = DetailRoute.agent(ref)
    restartFlow.begin(target, title: title, status: status, on: harness) { session in
      actions.replaceDetail(old, .agent(HarnessSessionRef(pairingID: harness.id, session: session)))
    }
  }
}

/// The agent's on-idle queue, in the order its entries will go: each line, with an
/// envelope on mail's, a computer on another client's (the Mac's), and ✕ to take back a
/// watcher's (any watcher's: the harness allows it).
struct HarnessQueueList: View {
  let entries: [HarnessQueuedLine]
  /// Sends the harness hasn't answered, or whose summary hasn't come: shown at once (175627).
  var sends: [MicaTranscript.QueuedSend] = []
  let withdrawing: Set<String>
  let me: Int?
  var putBack: (Int) -> Void = { _ in }
  let unqueue: (HarnessQueuedLine) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Sends at Micah's next prompts")
        .font(.caption2)
        .foregroundStyle(.secondary)
      ForEach(entries) { entry in
        HStack(spacing: 6) {
          Image(systemName: icon(entry))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(width: 16)
            .accessibilityLabel(source(entry))
          Text(entry.text)
            .font(.callout)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
          if entry.isWithdrawable {
            Button {
              unqueue(entry)
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(withdrawing.contains(entry.id))
            .accessibilityLabel("Take Back")
            .accessibilityHint("Recall this message to the composer")
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.composerFill, in: RoundedRectangle(cornerRadius: 10))
        .opacity(withdrawing.contains(entry.id) ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("queued-line")
      }
      ForEach(sends) { send in sendingChip(send) }
    }
  }

  /// A send waiting for the harness: secondary text with a spinner; "not sent" is a button
  /// that puts the text back in the field.
  private func sendingChip(_ send: MicaTranscript.QueuedSend) -> some View {
    HStack(spacing: 6) {
      if send.state == .notSent {
        Image(systemName: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
          .frame(width: 16)
      } else {
        ProgressView().controlSize(.mini).frame(width: 16)
      }
      Text(send.text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(Self.label(send.state)).font(.caption2).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(Color.composerFill, in: RoundedRectangle(cornerRadius: 10))
    .contentShape(Rectangle())
    .onTapGesture { if send.state == .notSent { putBack(send.id) } }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(send.state == .notSent ? .isButton : [])
    .accessibilityIdentifier("sending-line")
  }

  static func label(_ state: MicaTranscript.QueuedSend.State) -> String {
    switch state {
    case .sending: "sending"
    case .slow: "sending (slow)"
    case .notSent: "not sent · tap to put back"
    }
  }

  private func icon(_ entry: HarnessQueuedLine) -> String {
    if entry.source == "mail" { return "envelope" }
    if HarnessAgentWatch.isAnotherClients(entry, me: me) { return "desktopcomputer" }
    return "clock"
  }

  private func source(_ entry: HarnessQueuedLine) -> String {
    if entry.source == "mail" { return "Mail" }
    if HarnessAgentWatch.isAnotherClients(entry, me: me) { return "Queued from another client" }
    return "From this phone"
  }
}

/// The streaming reply and the working line, in a body of their own: the streamed text,
/// its rate and the arc's dots change with every chunk, and Observation tracks what a body
/// reads, so reading them here keeps the screen's body (and its rows) out of each chunk.
/// `grew` runs when the streamed text changes, to follow the live end.
private struct LiveTail<Content: View>: View {
  let transcript: MicaTranscript?
  let grew: () -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: TranscriptLook.entryGap) { content() }
      // Only when the tail's height changes (a new line, the reply starting or ending): a
      // chunk that fits the last line moves nothing, so it asks for no scroll (item 231937).
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _, _ in grew() }
  }
}

/// The transcript's rows in a stack: lazy (item 231937), so a streamed chunk lays out the rows
/// near the screen, not all of them. Under the UI tests it is a plain stack: with the new
/// look's taller rows the lazy one left the last rows out of the accessibility tree (the
/// screenshot showed them; the resumed-agent test never found them), so every row is built.
private struct TranscriptRowStack<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    if DemoScenario.uiTesting {
      VStack(alignment: .leading, spacing: TranscriptLook.entryGap) { content() }
    } else {
      LazyVStack(alignment: .leading, spacing: TranscriptLook.entryGap) { content() }
    }
  }
}
