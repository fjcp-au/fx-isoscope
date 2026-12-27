import MacroHarness
import MacsSharedCore
import MamaProtocol
import MicroProtocol
import SwiftUI

/// The Mailer row (the window's macromail) at the top of a window's list: the tray in its navigation state's look
/// (fx-agents-arch `docs/2026-12-01-navigation-states-design.md`), with no count and no dot;
/// the state's words ("Holding 2") are spoken.
struct MacromailRow: View {
  let state: NavState

  static let symbol = "tray.2"

  var body: some View {
    Label {
      Text("Mailer")
    } icon: {
      NavIconView(symbol: Self.symbol, look: state.look)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Mailer, \(state.words)")
  }

  /// The row's state, from scopekit's `NavState.macromail`.
  /// - Parameters:
  ///   - running: the harness lists a mover.
  ///   - held: what its summary says it holds.
  ///   - monitor: the mover's own state, while the Macromail screen watches it; it wins.
  /// The list doesn't hear deliveries, so the phone has no Delivering and no halo.
  static func state(running: Bool, held: Int?, monitor: MacromailMonitor? = nil) -> NavState {
    if let monitor {
      return .macromail(phase: monitor.phase, heldCount: monitor.heldCount, lastDelivery: nil)
    }
    return .macromail(phase: running ? .watching : .off, heldCount: held ?? 0, lastDelivery: nil)
  }
}

extension HarnessConnection {
  /// The Macromail row's state: the watched mover's own while the screen is attached to it,
  /// else the list's mover and its held count.
  var macromailState: NavState {
    let watch = moverSession.flatMap { movers[$0.session] }
    return MacromailRow.state(
      running: moverSession != nil, held: heldMailCount,
      monitor: watch?.isAttached == true ? watch?.monitor : nil)
  }
}

/// A window's Mailer, its macromail (arch's `docs/phone-mail-and-reports-design.md`): the state of the
/// mover FXMacroscope runs for the window, the messages it holds, and what it delivered.
///
/// - **Joins, never starts:** the phone attaches to the window's running `mover` session
///   and detaches when this screen goes (`HarnessConnection.watchMover`). With none running
///   it says so (FXMacroscope moves the mail).
/// - **The state is scki's `MacromailMonitor`**, fed the mover's own lines by
///   `HarnessMoverWatch`; the stderr detail and the microbox table are left out.
/// - **A message** (held or delivered) opens in the file viewer, on its microspace and its
///   path under `.microspace/mail/`; a delivery whose inbox copy has been filed opens the
///   `archive/` copy. A harness refusal is shown as it came.
/// - **Deliver Now and Restart** are the mover's two requests, never a stop and start.
struct MacromailScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  let ref: HarnessMacromailRef

  @State private var watch: HarnessMoverWatch?
  /// The mover session `watch` is for.
  @State private var watched: HarnessSessionID?
  @State private var attachment = Attachment()
  @State private var opening = false
  @State private var failure: String?

  /// Detaches when the screen's state goes, which is when the screen is popped or replaced
  /// (not when a viewer is pushed over it: the log stays). `release` is set once the phone
  /// has attached; the copies SwiftUI makes of the initial state never have one.
  final class Attachment: @unchecked Sendable {
    var release: (@Sendable () -> Void)?
    deinit { release?() }
  }

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  var body: some View {
    List {
      if let watch {
        content(watch)
      } else {
        Section {
          ContentUnavailableView {
            Label("Mail Isn't Moved", systemImage: "tray.2")
          } description: {
            Text("FXMacroscope moves it.")
          }
          .accessibilityIdentifier("macromail-not-running")
        }
        .listRowBackground(Color.clear)
      }
    }
    .textCase(nil)
    .navigationTitle("Mailer")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: harness?.moverSession?.session) { follow() }
    // The names of the agents a message is for come from the full conversation list.
    .task { await harness?.conversations.refresh() }
    .onChange(of: watch?.recent.first?.id) { Task { await harness?.conversations.refresh() } }
    // The agent rows follow who is live, so the list is fetched again as the mail moves.
    .onChange(of: watch?.monitor.microboxes.map(\.inbox)) {
      Task { await harness?.conversations.refresh() }
    }
    .alert(
      "Couldn't open the message",
      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
  }

  // MARK: Content

  @ViewBuilder private func content(_ watch: HarnessMoverWatch) -> some View {
    let presentation = watch.presentation
    Section {
      VStack(alignment: .leading, spacing: 4) {
        Label(presentation.label, systemImage: Self.symbol(presentation.tone))
          .foregroundStyle(Self.color(presentation.tone))
          .font(.headline)
          .accessibilityIdentifier("macromail-state")
        Text(MacromailPresentation.lastDeliveryText(watch.monitor.lastDelivery))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("macromail-last-delivery")
        if let problem = watch.problem ?? watch.actionProblem {
          Text(problem).font(.footnote).foregroundStyle(.red)
        }
      }
      HStack {
        Button("Deliver Now", systemImage: "paperplane") { watch.deliverNow() }
          .accessibilityIdentifier("macromail-deliver-now")
        Spacer()
        Button("Restart", systemImage: "arrow.clockwise") { watch.restart() }
          .accessibilityIdentifier("macromail-restart")
      }
      .buttonStyle(.borderless)
      .disabled(!watch.isAttached || watch.hasEnded)
    }
    if !watch.held.isEmpty {
      Section("Held") {
        ForEach(watch.held, id: \.id) { hold in
          Button { open(path: hold.path, fallbackToArchive: false) } label: { holdRow(hold) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("macromail-held-\(hold.id)")
        }
      }
    }
    let mailboxes = MacromailPresentation.mailboxes(
      watch.monitor.microboxes, conversations: harness?.conversations.items ?? [],
      root: harness?.root)
    // A section per mailbox, headed by its address and unread count, its agents as plain
    // rows (item 023946), so the list draws its own insets.
    ForEach(mailboxes) { box in
      Section {
        ForEach(box.rows) { row in
          countRow(
            MacromailPresentation.recipientText(row), unread: row.unread,
            receiver: row.isReceiver
          )
          .foregroundStyle(row.live ? .primary : .secondary)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(MacromailPresentation.recipientLabel(row))
        }
      } header: {
        // An address, as written: never in the header's capitals.
        countRow(box.title, unread: box.unread)
          .textCase(nil)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("macromail-box-\(box.title)")
      }
    }
    Section("Recent") {
      let entries = watch.recent
      if entries.isEmpty {
        Text("Nothing since this phone connected.")
          .foregroundStyle(.secondary)
      }
      ForEach(entries) { entry in
        logRow(entry)
      }
    }
  }

  private func holdRow(_ hold: Hold) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(MacromailPresentation.holdTitle(hold)).font(.body)
      if let addresses = MacromailPresentation.holdAddressesText(hold) {
        Text(addresses).font(.footnote).foregroundStyle(.secondary)
      }
      Text(hold.explanation).font(.footnote).foregroundStyle(.orange)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }

  /// A name with its unread count at the trailing end (none when nothing waits); the
  /// receiver's envelope after the name (`MacromailPresentation.receiverSymbol`).
  private func countRow(_ text: String, unread: Int, receiver: Bool = false) -> some View {
    HStack {
      Text(text).lineLimit(1).truncationMode(.middle)
      if receiver {
        Image(systemName: MacromailPresentation.receiverSymbol)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if unread > 0 {
        Text("\(unread)").monospacedDigit().foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private func logRow(_ entry: MacromailMonitor.Entry) -> some View {
    switch entry.kind {
    case .delivered(let delivery):
      let conversations = harness?.conversations.items ?? []
      Button { open(path: delivery.toPath, fallbackToArchive: true) } label: {
        logLine(
          entry.time,
          MacromailPresentation.deliveryText(delivery, conversations: conversations),
          symbol: MacromailPresentation.deliverySymbol(delivery),
          color: delivery.isUrgent ? .red : .green, urgent: delivery.isUrgent)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        MacromailPresentation.deliveryLabel(
          delivery, conversations: conversations,
          time: entry.time.formatted(date: .omitted, time: .standard)))
      .accessibilityAddTraits(.isButton)
    case .held(let hold):
      Button { open(path: hold.path, fallbackToArchive: false) } label: {
        logLine(
          entry.time,
          MacromailPresentation.holdTitle(hold) + " (" + hold.explanation + ")",
          symbol: "exclamationmark.circle", color: .orange)
      }
      .buttonStyle(.plain)
    case .withdrawn(let id, _):
      logLine(entry.time, "No longer held: \(id)", symbol: "arrow.uturn.right.circle", color: .secondary)
    case .error(let message):
      logLine(entry.time, message, symbol: "xmark.octagon", color: .red)
    case .note(let text):
      logLine(entry.time, text, symbol: "info.circle", color: .secondary)
    }
  }

  private func logLine(
    _ time: Date, _ text: String, symbol: String, color: Color, urgent: Bool = false
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(color)
      VStack(alignment: .leading, spacing: 2) {
        if urgent {
          Text("Urgent").font(.caption.weight(.semibold)).foregroundStyle(.red)
        }
        Text(text)
        Text(time.formatted(date: .omitted, time: .standard))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contentShape(Rectangle())
  }

  private static func symbol(_ tone: MacromailPresentation.Tone) -> String {
    switch tone {
    case .running: "checkmark.circle"
    case .held: "exclamationmark.circle"
    case .stopped: "stop.circle"
    case .failed: "xmark.octagon"
    }
  }

  private static func color(_ tone: MacromailPresentation.Tone) -> Color {
    switch tone {
    case .running: .green
    case .held: .orange
    case .stopped: .secondary
    case .failed: .red
    }
  }

  // MARK: Watching

  /// Joins the window's mover (never starts one), or lets go of the one it had when it's
  /// gone or another (FXMacroscope restarted it, so it has a new session id).
  private func follow() {
    guard let harness else { return }
    guard let session = harness.moverSession?.session else {
      release()
      return
    }
    if watched == session, watch != nil { return }
    release()
    watch = harness.watchMover(session)
    watched = session
    attachment.release = { [weak harness] in
      Task { @MainActor in harness?.unwatchMover(session) }
    }
  }

  private func release() {
    attachment.release?()
    attachment.release = nil
    watch = nil
    watched = nil
  }

  // MARK: Opening a message

  /// Opens the message at the mover's absolute `path` in the viewer, on its microspace.
  /// `fallbackToArchive`: a delivery's inbox copy may have been filed since (the Mac does
  /// the same), so when the viewer says the file is missing, the `archive/` copy opens.
  private func open(path: String, fallbackToArchive: Bool) {
    guard let harness, !opening else { return }
    guard let root = harness.root,
      let target = MacromailPresentation.target(for: path, root: root)
    else {
      failure = "That message isn't inside this window's folder."
      return
    }
    opening = true
    Task {
      defer { opening = false }
      switch await harness.openViewer(location: target.location, path: target.path) {
      case .failure(let problem):
        failure = problem.message
      case .success(var session):
        if fallbackToArchive, await Self.isMissing(session, on: harness),
          let archived = target.archived,
          case .success(let other) = await harness.openViewer(
            location: archived.location, path: archived.path)
        {
          if await Self.isMissing(other, on: harness) {
            _ = await harness.stop(other)
          } else {
            _ = await harness.stop(session)
            session = other
          }
        }
        actions.openDetail(.viewer(HarnessViewerRef(pairingID: harness.id, session: session)))
      }
    }
  }

  /// Whether the viewer on `session` says its file is missing: waits up to two seconds
  /// for its summary to say anything.
  private static func isMissing(
    _ session: HarnessSessionID, on harness: HarnessConnection
  ) async -> Bool {
    for _ in 0..<20 {
      if let state = harness.summary(session)?.state {
        return state == ViewerState.missing.rawValue
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }
}
