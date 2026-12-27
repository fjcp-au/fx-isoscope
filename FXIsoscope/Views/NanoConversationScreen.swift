import MacroHarness
import MacsRemoteAPI
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import NanoChat
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One nano conversation (a plain chat with an API provider, no harness): the transcript,
/// the composer with FXDictate, and in the title bar the model's menu. For an id that has
/// gone (deleted, or never saved) it says so.
struct NanoConversationScreen: View {
  @Environment(AppState.self) private var state
  let id: String

  var body: some View {
    if let session = state.nano.session(id: id) {
      NanoConversationView(session: session)
    } else {
      ContentUnavailableView(
        "Conversation not available", systemImage: "bubble.left",
        description: Text("It was deleted from this iPhone."))
        .accessibilityIdentifier("nano-unavailable")
    }
  }
}

/// The conversation's screen for a live session. The send and Stop buttons, the inline error
/// with Retry, the cut-off mark and the model's menu all act on the session.
struct NanoConversationView: View {
  @Environment(AppState.self) private var state
  let session: NanoChatSession

  @State private var draft = ComposerDraft()
  @State private var isReadingUp = false
  @State private var heldAfter: Int?
  @State private var followNow = 0
  @State private var toTopNow = 0
  @State private var typingModel = false
  @State private var typedModel = ""
  @State private var dictatedInFront = false
  @State private var pickingRepo = false
  @State private var renaming = false
  @State private var typedName = ""
  @State private var repoError: String?
  @FocusState private var composerFocused: Bool

  @AppStorage("transcriptTextSize") private var textSize = 15.0

  private static let endID = -2

  var body: some View {
    content
      .safeAreaInset(edge: .bottom, spacing: 0) { controls }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          header.centredInTheBar().contentShape(Rectangle()).onTapGesture { toTopNow += 1 }
        }
        ToolbarItem(placement: .topBarTrailing) { optionsMenu }
      }
      .task {
        // A conversation just made: ready to type into (once).
        if state.focusNanoComposerOn == session.id {
          state.focusNanoComposerOn = nil
          refocus()
        }
      }
      .onAppear {
        FXDictateClient.shared.onTranscript = { dictated($0) }
        FXDictateClient.shared.returnURL = OpenedURL.dictationReturn
      }
      .task(id: session.conversation.providerID) {
        // The model menu's list, fresh each time the conversation opens (no Refresh Models).
        await state.nano.fetchModelsIfAble(for: session.conversation.providerID)
      }
      .alert("Use Another Model", isPresented: $typingModel) {
        TextField("Model id", text: $typedModel)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        Button("Use") { session.setModel(typedModel) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("It applies from the next message.")
      }
      .alert("Rename", isPresented: $renaming) {
        TextField("Name", text: $typedName)
        Button("Rename") { state.nano.rename(session.id, to: typedName) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Leave it empty to go back to the first message.")
      }
      .fileImporter(isPresented: $pickingRepo, allowedContentTypes: [.folder]) { result in
        do {
          try state.nano.repos.attach(try result.get(), to: session.id)
        } catch {
          repoError = error.localizedDescription
        }
      }
      .alert(
        "Couldn't attach the repo",
        isPresented: Binding(get: { repoError != nil }, set: { if !$0 { repoError = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(repoError ?? "")
      }
      .sheet(
        item: Binding(
          get: { session.pushConfirmation.question },
          // Swiped away: a Cancel, recorded as dismissed.
          set: { if $0 == nil { session.pushConfirmation.answer(false, outcome: .dismissed) } })
      ) { question in
        PushConfirmationSheet(question: question) { session.pushConfirmation.answer($0) }
      }
  }

  /// The picker's button, with the hint that saves a wrong pick: the folder's name is the repo's
  /// name in Working Copy's git commands, so it must be the repo's own top folder.
  private func attachButton(_ title: String) -> some View {
    Button {
      pickingRepo = true
    } label: {
      // A menu shows the second Text as the item's subtitle.
      Text(title)
      Text("Pick the repo's top folder, under Working Copy")
      Image(systemName: "folder.badge.plus")
    }
  }

  // MARK: The transcript

  private var rows: [TranscriptRow] { session.rows }

  private var column: some View {
    let style = TranscriptStyle(bodySize: textSize)
    return VStack(alignment: .leading, spacing: TranscriptLook.entryGap) {
      TranscriptRowsView(rows: rows)
      if let streaming = session.streamingText, !streaming.isEmpty {
        StreamingAnswer(text: streaming)
      } else if session.isStreaming {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Thinking…").foregroundStyle(.secondary)
        }
        .font(style.secondary)
        .accessibilityIdentifier("nano-waiting")
      }
      problemLine(style: style)
      Color.clear.frame(height: 1).id(Self.endID).ignoresStatusBarTap().scrollsOnlyVertically()
    }
    .environment(\.transcriptStyle, style)
    .transcriptColumn()
    .containerRelativeFrame(.horizontal)
    // No identifier on the column: a container's would replace its children's
    // (`nano-problem`, `nano-retry`, `nano-waiting`).
  }

  /// An error in plain words under the last message, or the mark on an answer that was cut
  /// off, with Retry (which sends the last message again).
  @ViewBuilder private func problemLine(style: TranscriptStyle) -> some View {
    if !session.isStreaming {
      let words = session.failureWords ?? (session.lastAnswerCutOff ? "This answer was cut off." : nil)
      if let words {
        VStack(alignment: .leading, spacing: 6) {
          Label(words, systemImage: "exclamationmark.triangle")
            .font(style.secondary)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("nano-problem")
          if session.canRetry {
            Button("Retry", systemImage: "arrow.clockwise") {
              session.retry()
              followNow += 1
            }
            .font(style.secondary)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("nano-retry")
          }
        }
      }
    }
  }

  private var content: some View {
    ScrollViewReader { proxy in
      ScrollView { column }
        .onChange(of: rows.last?.entry, initial: true) { _, _ in
          if !isReadingUp { scrollToEnd(proxy) }
        }
        .onChange(of: session.streamingText) { _, _ in
          if !isReadingUp { scrollToEnd(proxy) }
        }
        .onChange(of: session.failureWords) { _, _ in
          if !isReadingUp { scrollToEnd(proxy) }
        }
        .onChange(of: followNow) { _, _ in follow(proxy) }
        .onChange(of: toTopNow) { _, _ in
          guard let first = rows.first?.id else { return }
          withAnimation { proxy.scrollTo(first, anchor: .top) }
        }
        // Its rows are all there at the first layout, so the opening `scrollTo` above is
        // lost: sent to the end again until it gets there (arch backlog 20261122081552).
        .followsLiveEnd(
          isHeld: $isReadingUp, changed: { held in heldAfter = held ? rows.last?.entry : nil },
          toEnd: { scrollToEnd(proxy) }, refollow: { scrollToEnd(proxy) })
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .bottom) {
          if isReadingUp {
            JumpToLatestButton(
              newCount: TranscriptFollow.newCount(rows.compactMap(\.entry), after: heldAfter)
            ) { follow(proxy) }
          }
        }
        .overlay {
          if rows.isEmpty && !session.isStreaming {
            ContentUnavailableView(
              "New conversation", systemImage: "bubble.left",
              description: Text("Type a message to start."))
              .allowsHitTesting(false)
              .accessibilityIdentifier("nano-conversation-empty")
          }
        }
    }
  }

  private func scrollToEnd(_ proxy: ScrollViewProxy, forced: Bool = false) {
    DispatchQueue.main.async {
      guard forced || !isReadingUp else { return }
      proxy.scrollTo(Self.endID, anchor: .bottom)
    }
  }

  private func follow(_ proxy: ScrollViewProxy) {
    isReadingUp = false
    heldAfter = nil
    scrollToEnd(proxy, forced: true)
  }

  // MARK: The title bar

  /// The conversation's title, with its model below; a tap on it opens the model's menu.
  private var header: some View {
    Menu {
      modelMenu
    } label: {
      VStack(spacing: 1) {
        Text(title)
          .font(.headline)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .truncationMode(.tail)
          .accessibilityIdentifier("session-title")
        HStack(spacing: 3) {
          Text(modelName)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityIdentifier("nano-model")
          Image(systemName: "chevron.down").imageScale(.small)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .foregroundStyle(.primary)
    }
    .accessibilityLabel("Model")
    .accessibilityValue(modelName)
    .accessibilityIdentifier("nano-model-menu")
  }

  private var title: String {
    if let name = state.nano.names[session.id] { return name }
    return session.conversation.messages.isEmpty ? "New Agent" : session.conversation.title
  }

  private var modelName: String {
    let model = session.conversation.model
    if model.isEmpty { return "No model" }
    return state.nano.models(for: session.conversation.providerID)
      .first { $0.id == model }?.displayName ?? model
  }

  @ViewBuilder private var modelMenu: some View {
    let provider = session.conversation.providerID
    let current = session.conversation.model
    let known = state.nano.models(for: provider)
    let ids = Self.menuIDs(known.map(\.id), current: current)
    Picker(
      "Model",
      selection: Binding(get: { current }, set: { session.setModel($0) })
    ) {
      ForEach(ids, id: \.self) { model in
        Text(known.first { $0.id == model }?.displayName ?? model).tag(model)
      }
    }
    Button("Another Model…", systemImage: "character.cursor.ibeam") {
      typedModel = ""
      typingModel = true
    }
  }

  /// The model ids the menu lists: the provider's, with the conversation's own first when
  /// the list doesn't have it (a typed-in id, or a list not fetched yet).
  static func menuIDs(_ listed: [String], current: String) -> [String] {
    current.isEmpty || listed.contains(current) ? listed : [current] + listed
  }

  private var optionsMenu: some View {
    Menu {
      ControlGroup {
        Button("Smaller", systemImage: "textformat.size.smaller") {
          textSize = max(11, textSize - 1)
        }
        Button("Larger", systemImage: "textformat.size.larger") {
          textSize = min(22, textSize + 1)
        }
      }
      Button("Rename…", systemImage: "pencil") {
        typedName = state.nano.names[session.id] ?? (session.conversation.messages.isEmpty ? "" : title)
        renaming = true
      }
      .accessibilityIdentifier("nano-rename")
      Button("Copy Whole Transcript", systemImage: "doc.on.doc") {
        UIPasteboard.general.string = plainText
      }
      if let repo = state.nano.repos.name(for: session.id) {
        Section("Repo: \(repo)") {
          attachButton("Attach Another Repo…")
          Button("Detach \(repo)", systemImage: "folder.badge.minus", role: .destructive) {
            state.nano.repos.detach(session.id)
          }
        }
      } else {
        attachButton("Attach a Repo…")
      }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .accessibilityLabel("Options")
  }

  /// The conversation as plain text, for Copy Whole Transcript.
  private var plainText: String {
    session.conversation.messages
      .map { ($0.role == .user ? "You: " : "Micah: ") + $0.text }
      .joined(separator: "\n\n")
  }

  // MARK: The composer

  private var controls: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        TextField("Message", text: $draft.text, axis: .vertical)
          .id(draft.field)  // a fresh field on each send (`ComposerDraft`)
          .lineLimit(1...5)
          .textInputAutocapitalization(.sentences)
          .focused($composerFocused)
          .returnSends { if !draft.isBlank && !session.isStreaming { send() } }
          .padding(.leading, 12)
          .padding(.trailing, DictateButton.isDrawn(isDemo: state.isDemo) ? 42 : 12)
          .padding(.vertical, 8)
          .background(
            composerFocused ? Color.humanInput : Color.composerFill,
            in: RoundedRectangle(cornerRadius: 18)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 18)
              .strokeBorder(composerFocused ? Color.accentColor.opacity(0.5) : Color(uiColor: .separator), lineWidth: 1)
          )
          .accessibilityIdentifier("message-field")
          .trailingMic { DictateButton(inFront: $dictatedInFront) }
        if session.isStreaming {
          Button {
            session.stop()
          } label: {
            Image(systemName: HarnessAgentScreen.interruptSymbol)
              .font(.system(size: 30))
              .frame(width: 30, height: 30)
          }
          .tint(.orange)
          .accessibilityLabel("Stop")
          .accessibilityIdentifier("nano-stop")
        } else {
          Button {
            send()
          } label: {
            Image(systemName: "arrow.up.circle.fill")
              .font(.system(size: 30))
              .frame(width: 30, height: 30)
          }
          .disabled(draft.isBlank)
          .accessibilityLabel("Send")
          .accessibilityIdentifier("nano-send")
        }
      }
      if composerFocused && SoftwareKeyboard.shared.isShown {
        KeyboardGrabber { composerFocused = false }
          .padding(.horizontal, -12)
          .padding(.bottom, -10)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(.bar)
  }

  // MARK: Acting

  /// Sends the draft. Refused (it says why, in the transcript's problem line), the text stays.
  private func send(refocusing: Bool = true) {
    if session.send(draft.text) {
      _ = draft.take()
      if refocusing { refocus() }
      followNow += 1
    }
  }

  /// A transcript from FXDictate, by `DictateButton.sendsAtOnce`'s rule.
  private func dictated(_ text: String) {
    let sends = DictateButton.sendsAtOnce(
      inFront: dictatedInFront, draftBlank: draft.isBlank, focused: composerFocused)
    dictatedInFront = false
    if sends { draft.text = "" }
    draft.insertDictated(text)
    if sends, !draft.isBlank, !session.isStreaming { send(refocusing: false) }
  }

  private func refocus() {
    Task { @MainActor in composerFocused = true }
  }
}
