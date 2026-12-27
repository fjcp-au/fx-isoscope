import MacroHarness
import MacsSharedCore
import MacsSharedSwiftUI
import SwiftUI

/// The Auditor row at the top of a window's list (navigation states design): `lock.shield`
/// from scopekit's Audit trail table, blue and filled when kept, red and filled when altered,
/// a blue outline when not kept. No badge: what is new since either app last opened the trail
/// (`unseen`) is words after the title, hidden at 0.
struct AuditRow: View {
  let state: NavState
  var unseen = 0

  static let symbol = "lock.shield"

  var body: some View {
    HStack {
      Label {
        Text("Auditor")
      } icon: {
        NavIconView(symbol: Self.symbol, look: state.look)
      }
      Spacer()
      if unseen > 0 {
        Text("\(unseen) unseen")
          .font(.footnote.monospacedDigit())
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("audit-unseen")
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Self.label(state))
  }

  /// The row's state: scopekit's table, from the anchor's alarms; the Mac's own check of the
  /// chain (the banner's other source) makes it Altered too, at the first break it names.
  static func state(kept: Bool, alarms: [AuditAlarm], chain: AuditChain?, unseen: Int) -> NavState {
    let state = NavState.auditTrail(kept: kept, alarms: alarms, unseen: unseen)
    guard kept, alarms.isEmpty,
      let banner = AuditPresentation.banner(alarms: alarms, chain: chain)
    else { return state }
    return NavState(
      "Altered", .waitingOnYou, words: banner.seqs.first.map { "Altered at \($0)" } ?? "Altered")
  }

  /// `Auditor, Intact, 3 unseen`, `Auditor, Altered at 1234`.
  static func label(_ state: NavState) -> String { "Auditor, \(state.words)" }
}

/// What the audit log's warnings say, for the window list and the Audit screen alike: the
/// red "Audit log altered" banner (an anchor alarm, or the Mac's own check), a check that
/// couldn't be made, a refusal as the harness wrote it, and an anchor this iPhone couldn't
/// read. Nothing when all is well.
struct AuditWarnings: View {
  let harness: HarnessConnection
  /// Whether to show the refusal (the Audit screen does; the window list doesn't).
  var showsRefusal = false
  @State private var confirming = false
  @State private var confirmingSetAside = false

  var body: some View {
    let audit = harness.audit
    let warnings = Self.warnings(harness)
    if let banner = warnings.banner {
      VStack(alignment: .leading, spacing: 6) {
        Label(banner.title, systemImage: "exclamationmark.shield.fill")
          .font(.headline)
        ForEach(banner.lines, id: \.self) { line in
          Text(line).font(.footnote)
        }
        // Accepting starts the record again from a chain, so it waits for one.
        if !audit.alarms.isEmpty, audit.chain != nil {
          Button("Accept the log as it is now…") { confirming = true }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)
            .tint(.white)
            .accessibilityIdentifier("audit-accept")
        }
      }
      .foregroundStyle(.white)
      .listRowBackground(Color.red)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("audit-banner")
      .confirmationDialog(
        "Accept the audit log as it is?", isPresented: $confirming, titleVisibility: .visible
      ) {
        Button("Accept the Log", role: .destructive) { harness.acceptAuditLog() }
      } message: {
        Text("This iPhone forgets what it noticed and checks the log from now on as it is now.")
      }
    }
    if let unverified = warnings.unverified {
      Label(unverified, systemImage: "questionmark.circle")
        .font(.footnote)
        .foregroundStyle(.red)
        .accessibilityIdentifier("audit-unverified")
    }
    if let problem = warnings.anchorProblem {
      VStack(alignment: .leading, spacing: 4) {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.red)
        Button("Start a New Anchor…") { confirmingSetAside = true }
          .font(.footnote)
          .buttonStyle(.borderless)
          .accessibilityIdentifier("audit-set-aside")
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("audit-anchor-problem")
      .confirmationDialog(
        "Set this iPhone's record aside?", isPresented: $confirmingSetAside,
        titleVisibility: .visible
      ) {
        Button("Start a New Anchor", role: .destructive) { harness.setAuditAnchorAside() }
      } message: {
        Text("The damaged record is kept beside the new one, and the log is checked from now on as it is now. Any alarm stays until you accept the log.")
      }
    }
    if showsRefusal, let refusal = audit.refusal {
      VStack(alignment: .leading, spacing: 2) {
        Text(AuditPresentation.refusalTitle(refusal))
          .font(.footnote.weight(.semibold))
        if !refusal.detail.isEmpty {
          Text(refusal.detail)
            .font(.footnote)
            .textSelection(.enabled)
        }
      }
      .foregroundStyle(.secondary)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("audit-refusal")
    }
  }

  /// Whether there is anything to show, so a list leaves out the section.
  static func hasAny(_ harness: HarnessConnection) -> Bool {
    !warnings(harness).isEmpty
  }

  /// What the connection's audit session and anchor file have to show.
  static func warnings(_ harness: HarnessConnection) -> AuditPresentation.Warnings {
    let audit = harness.audit
    return AuditPresentation.warnings(
      alarms: audit.alarms, chain: audit.chain, isUnverified: audit.isUnverified,
      anchorProblem: harness.auditAnchor.problem)
  }
}

/// A window's Auditor, its audit trail (arch's `docs/audit-trail-design.md`): every agent action and
/// every notification, newest first, a page at a time, following the live end while it is
/// open, with presets, a filter sheet and each entry's detail.
///
/// - **The session is the connection's** (`HarnessConnection.audit`): this screen only asks
///   it to show a filter or a preset (which sends the follow and the first page) and for
///   more pages.
/// - **The follow runs on after the screen closes:** the wire has no unfollow, so the
///   connection's session keeps it until the next `show` or a new client.
/// - **Opening it marks what it shows seen** (`AuditVisit`): the newest entry shown, after
///   each page, under All or the notable set only (a narrower filter would count off
///   entries never on screen); the rows above the mark it opened with stay bold for the visit.
/// - **It opens on Actions** (`AuditPreset.defaultPreset`: everything but the routine entries,
///   which the harness leaves out for the filter's `hide_routine`), whatever the session showed last; a
///   snapshot while it is open (a new client) shows again what it shows.
/// - **Opened from a tapped alert** (`ref.seq`), it scrolls to that entry's row once it is
///   loaded, tinted red.
struct AuditScreen: View {
  @Environment(AppState.self) private var state
  let ref: HarnessAuditRef
  @State private var editing: AuditFilter?
  @State private var visit = AuditVisit()
  /// The first snapshot of this visit has been shown (on the default preset).
  @State private var opened = false
  /// The tapped alert's row has been scrolled to.
  @State private var focused = false
  /// Older pages loaded to find the tapped alert's entry (bounded by `seekLimit`).
  @State private var seekPages = 0
  private static let seekLimit = 20

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  var body: some View {
    Group {
      if let harness, harness.servesAudit {
        list(harness)
      } else {
        ContentUnavailableView("No Audit Log", systemImage: "lock.shield")
      }
    }
    .textCase(nil)
    .navigationTitle("Auditor")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        if let audit = harness?.audit {
          let count = AuditPresentation.activeCount(audit.filter)
          Button {
            editing = audit.filter
          } label: {
            Image(
              systemName: count > 0
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
          }
          .accessibilityLabel(count > 0 ? "Filter, \(count) set" : "Filter")
          .accessibilityIdentifier("audit-filter")
        }
      }
    }
    .sheet(item: Binding(get: { editing.map(EditedFilter.init) }, set: { editing = $0?.filter })) {
      edited in
      if let audit = harness?.audit {
        AuditFilterSheet(
          filter: edited.filter,
          options: AuditPresentation.options(entries: audit.entries, filter: edited.filter)
        ) { chosen in
          editing = nil
          if let chosen { audit.show(chosen) }
        }
      }
    }
    .navigationDestination(for: HarnessAuditEntryRef.self) { entry in
      AuditEntryScreen(ref: entry).windowColorBar(window: entry.pairingID)
    }
    // Shown again whenever a snapshot arrives (opening, or a new client): the follow and
    // the newest page; the default preset on opening, then the filter the session holds,
    // through its preset when it is one.
    .task(id: harness?.audit.hasSnapshot) {
      guard let audit = harness?.audit, audit.hasSnapshot else { return }
      visit.open(audit)
      if !opened {
        opened = true
        audit.show(AuditPreset.defaultPreset)
      } else if let preset = AuditPreset.matching(audit.filter) {
        audit.show(preset)
      } else {
        audit.show(audit.filter)
      }
    }
    .onChange(of: harness?.audit.chain != nil) {
      if let audit = harness?.audit { visit.open(audit) }
    }
    // After each page (and each entry appended while open), and when the filter widens to
    // All: the newest shown is seen.
    .onChange(of: harness?.audit.entries.first?.seq, initial: true) {
      if let audit = harness?.audit { visit.shown(audit) }
    }
    .onChange(of: harness?.audit.filter) {
      if let audit = harness?.audit { visit.shown(audit) }
    }
  }

  @ViewBuilder
  private func list(_ harness: HarnessConnection) -> some View {
    let audit = harness.audit
    let rows = AuditTrailRows.rows(audit.visibleEntries)
    let focus = ref.seq.flatMap { seq in rows.first { Self.row($0, holds: seq) }?.id }
    ScrollViewReader { proxy in
    List {
      if AuditWarnings.hasAny(harness) || audit.refusal != nil {
        Section {
          AuditWarnings(harness: harness, showsRefusal: true)
        }
      }
      Section {
        AuditPresets(audit: audit)
      }
      .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
      if let seq = ref.seq, focus == nil, Self.gaveUpSeeking(seq, in: audit, pages: seekPages) {
        Section {
          Text("The alert's entry (#\(seq)) isn't in this view: the filter may hide it, or it is older than the pages loaded.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("audit-focus-missing")
        }
      }
      if let hint = AuditPresentation.firstKeptHint(audit.chain) {
        Section {
          Text(hint)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("audit-first-kept")
        }
      }
      Section {
        if rows.isEmpty {
          Text(emptyText(audit))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("audit-empty")
        }
        ForEach(rows) { row in
          if let nano = AuditEntryScreen.nanoConversation(row, in: state) {
            // A nanoagent's answer opens its conversation, while this iPhone still has it.
            DetailLink(.nano(NanoRef(id: nano))) {
              AuditEntryRow(row: row, isNew: visit.isNew(row.id))
            }
            .accessibilityIdentifier("audit-entry-\(row.id)")
          } else {
            NavigationLink(value: HarnessAuditEntryRef(pairingID: ref.pairingID, seq: row.id)) {
              AuditEntryRow(row: row, isNew: visit.isNew(row.id))
            }
            .listRowBackground(row.id == focus ? Color.red.opacity(0.12) : nil)
            .id(row.id)
            .accessibilityIdentifier("audit-entry-\(row.id)")
          }
        }
        if audit.next != nil {
          HStack {
            Spacer()
            if audit.isLoading {
              ProgressView()
            } else {
              Button("Load Older Entries") { audit.loadMore() }
                .disabled(!audit.canLoadMore)
                .accessibilityIdentifier("audit-load-more")
            }
            Spacer()
          }
          .onAppear { audit.loadMore() }
        }
      }
    }
    .accessibilityIdentifier("audit-list")
    .onChange(of: focus, initial: true) {
      guard let focus, !focused else { return }
      focused = true
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(200))
        withAnimation { proxy.scrollTo(focus, anchor: .center) }
      }
    }
    // The tapped alert's entry not on the pages loaded: older ones, until it is (or the
    // pages go past it, or the bound).
    .onChange(of: audit.entries.last?.seq, initial: true) { seekOlder(audit, focus: focus) }
    .onChange(of: audit.isLoading) { seekOlder(audit, focus: focus) }
    }
  }

  private func seekOlder(_ audit: AuditSession, focus: Int?) {
    guard let seq = ref.seq, focus == nil, !focused, audit.hasSnapshot, !audit.isLoading,
      seekPages < Self.seekLimit, let oldest = audit.entries.last?.seq, oldest > seq,
      audit.next != nil, audit.canLoadMore
    else { return }
    seekPages += 1
    audit.loadMore()
  }

  /// Whether the tapped alert's entry won't come: everything loaded down to it (or all there
  /// is) without it, or the pages' bound reached.
  static func gaveUpSeeking(_ seq: Int, in audit: AuditSession, pages: Int) -> Bool {
    guard audit.hasSnapshot, !audit.isLoading else { return false }
    if audit.next == nil || pages >= seekLimit { return true }
    guard let oldest = audit.entries.last?.seq else { return true }
    return oldest <= seq
  }

  /// Whether a row is, or holds folded under it, the entry `seq` (a sandbox denial under its
  /// tool call).
  static func row(_ row: AuditTrailRow, holds seq: Int) -> Bool {
    row.id == seq || row.sandboxDenials.contains { $0.seq == seq }
  }

  private func emptyText(_ audit: AuditSession) -> String {
    if !audit.hasSnapshot || audit.isLoading { return "Loading…" }
    return audit.filter.isEmpty ? "Nothing recorded yet." : "No entries match the filter."
  }
}

/// The presets above the filter, scki's `AuditPreset.allCases` (Actions, the default, first;
/// Security among them). Each shows the log through its filter (`AuditSession.show(_ preset:)`); the one the
/// filter matches is selected, none when the filter was set by hand. The full filter stays
/// in the toolbar.
struct AuditPresets: View {
  let audit: AuditSession

  var body: some View {
    let chosen = AuditPreset.matching(audit.filter)
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(AuditPreset.allCases, id: \.self) { preset in
          let selected = preset == chosen
          Button {
            audit.show(preset)
          } label: {
            Text(preset.title)
              .font(.subheadline.weight(selected ? .semibold : .regular))
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
              .background(
                Capsule().fill(selected ? Color.standardBlue : Color.secondary.opacity(0.15)))
              .foregroundStyle(selected ? Color.white : Color.primary)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityIdentifier("audit-preset-\(preset.rawValue)")
        }
      }
      .padding(.horizontal, 16)
    }
  }
}

/// A filter being edited, for `sheet(item:)`.
private struct EditedFilter: Identifiable {
  let filter: AuditFilter
  let id = UUID()
}

/// One row: the icon, what happened, its detail, who and when; bold when it is new this
/// visit; its icon red when it is an alert. Folded under it:
/// - a tool call's sandbox denials (one at the audit fence in red), and the push or banner
///   an alert raised
/// - a notification: where it was shown, and its outcome on the right
/// - a tool call: its approvals and script runs (a flag when a run disagrees), and a small
///   bell when a notification was raised for it
/// - a resume queue: what it held, skipped or failed
struct AuditEntryRow: View {
  let row: AuditTrailRow
  var isNew = false

  var body: some View {
    let entry = row.entry
    let symbol = AuditPresentation.symbol(row)
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol.name)
        .foregroundStyle(symbol.isFailure ? Color.red : Color.accentColor)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(AuditPresentation.title(row))
            .fontWeight(isNew ? .semibold : nil)
            .lineLimit(1)
          if row.notifiedBy != nil {
            Image(systemName: "bell.fill")
              .font(.caption2)
              .foregroundStyle(.secondary)
              .accessibilityLabel("Notified")
              .accessibilityIdentifier("audit-bell")
          }
          Spacer(minLength: 8)
          if let outcome = row.notification?.outcome.text, !outcome.isEmpty {
            Text(outcome)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .accessibilityIdentifier("audit-outcome")
          }
          if entry.sandboxed == false {
            // The unsandboxed shell's yellow triangle (091434; `AuditPresentation.unsandboxedMark`).
            Image(systemName: AuditPresentation.unsandboxedMark.symbol)
              .foregroundStyle(AuditPresentation.unsandboxedMark.tone.color)
              .accessibilityLabel("Unsandboxed")
              .accessibilityIdentifier("audit-unsandboxed")
          }
        }
        if let detail = AuditPresentation.detail(row) {
          Text(detail)
            .font(.subheadline.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.tail)
        }
        if let notification = row.notification {
          ForEach(notification.deliveries, id: \.self) { line in
            Label(line, systemImage: "bell")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        if let queue = row.resumeQueue {
          ForEach(AuditPresentation.resumeProblems(queue), id: \.self) { line in
            Label(line, systemImage: "exclamationmark.circle")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        ForEach(row.approvals, id: \.seq) { approval in
          Label(AuditPresentation.title(approval), systemImage: AuditPresentation.symbol(approval).name)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        ForEach(row.scriptRuns, id: \.seq) { run in
          Label("Script run: \(AuditPresentation.title(run))", systemImage: "scroll")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        ForEach(row.sandboxDenials, id: \.seq) { denial in
          let words = AuditPresentation.denial(denial)
          Label(words.text, systemImage: "xmark.shield")
            .font(.caption)
            .foregroundStyle(words.isAlert ? Color.red : Color.secondary)
            .accessibilityIdentifier("audit-denial")
        }
        ForEach(row.alerts, id: \.seq) { alert in
          Label(AuditPresentation.title(alert), systemImage: "bell.badge")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("audit-alerted")
        }
        if row.mismatch != nil {
          Label("Script run doesn't match", systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .accessibilityIdentifier("audit-mismatch")
        }
        Text(AuditPresentation.caption(row))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(isNew ? "new" : "")
  }
}

/// An entry's detail: its fields (redacted ones as "redacted, N bytes"), what is folded
/// under it (a notification's entries and the tool call it was for, a tool call's approvals,
/// script runs and the notification raised for it, a resume queue's lists), and its
/// transcript when the conversation's agent is running.
struct AuditEntryScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  @Environment(\.dynamicTypeSize) private var typeSize
  let ref: HarnessAuditEntryRef

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  var body: some View {
    Group {
      if let harness, let row = Self.row(ref.seq, in: harness.audit) {
        detail(row, on: harness)
      } else {
        ContentUnavailableView {
          Label("Not Held", systemImage: "lock.shield")
        } description: {
          Text("That entry isn't among those loaded now.")
        }
        .accessibilityIdentifier("audit-entry-gone")
      }
    }
    .textCase(nil)
    .navigationTitle(harness.flatMap { Self.row(ref.seq, in: $0.audit) }?.notification != nil
      ? "Notification" : "Entry \(ref.seq)")
    .navigationBarTitleDisplayMode(.inline)
  }

  /// The row whose entry is `seq`, else that entry as a row of its own (one folded under
  /// another row, opened from it).
  static func row(_ seq: Int, in entries: [AuditEntry]) -> AuditTrailRow? {
    AuditTrailRows.rows(entries).first { $0.id == seq }
      ?? entries.first { $0.seq == seq }.map { AuditTrailRow(entry: $0) }
  }

  /// The row as the list folds it (`visibleEntries`), else the entry from all those held as a
  /// row of its own (a routine one, or one folded under another row).
  @MainActor
  static func row(_ seq: Int, in audit: AuditSession) -> AuditTrailRow? {
    AuditTrailRows.rows(audit.visibleEntries).first { $0.id == seq }
      ?? row(seq, in: audit.entries)
  }

  /// The nanoagent conversation a row's answer belongs to, when this iPhone still has it.
  @MainActor
  static func nanoConversation(_ row: AuditTrailRow, in state: AppState) -> String? {
    guard let id = row.nanoAnswer?.nano,
      state.nano.summaries.contains(where: { $0.id == id })
    else { return nil }
    return id
  }

  @ViewBuilder
  private func detail(_ row: AuditTrailRow, on harness: HarnessConnection) -> some View {
    List {
      if let mismatch = row.mismatch {
        Section {
          Label(mismatch, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .font(.footnote)
            .accessibilityIdentifier("audit-detail-mismatch")
        }
      }
      if let notification = row.notification {
        notificationSection(notification, on: harness)
      }
      if let queue = row.resumeQueue {
        resumeSections(queue)
      }
      if let answer = row.nanoAnswer {
        nanoSection(answer)
      }
      if let bell = row.notifiedBy {
        Section {
          NavigationLink(value: HarnessAuditEntryRef(pairingID: harness.id, seq: bell)) {
            Label("The Notification Raised for It", systemImage: "bell")
          }
          .accessibilityIdentifier("audit-open-notification")
        }
      }
      Section {
        if let session = running(row.entry.conversation, on: harness) {
          let agent = HarnessSessionRef(pairingID: harness.id, session: session)
          if let call = row.entry.callID {
            // The transcript opens at the call (`HarnessAgentScreen`'s reveal), so the
            // request is left for it before it opens.
            Button {
              state.callReveal = CallRevealRequest(ref: agent, callID: call)
              actions.openDetail(.agent(agent))
            } label: {
              HStack(spacing: RowColumns.spacing) {
                Label("Show in Transcript", systemImage: "text.bubble")
                  .frame(maxWidth: .infinity, alignment: .leading)
                RowChevron(shown: !actions.isSplit)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("audit-show-call")
          } else {
            DetailLink(.agent(agent)) {
              Label("Open the Conversation", systemImage: "text.bubble")
            }
            .accessibilityIdentifier("audit-transcript")
          }
        } else if row.entry.conversation != nil {
          Label("Its agent isn't running, so there's no transcript to open.", systemImage: "text.bubble")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      if let notification = row.notification {
        ForEach(notification.entries, id: \.seq) {
          fieldsSection($0, title: AuditPresentation.title($0))
        }
      } else if let answer = row.nanoAnswer {
        ForEach(answer.entries, id: \.seq) {
          fieldsSection($0, title: AuditPresentation.nanoEntryTitle($0))
        }
      } else {
        fieldsSection(row.entry, title: nil)
      }
      ForEach(row.approvals, id: \.seq) { fieldsSection($0, title: AuditPresentation.title($0)) }
      ForEach(row.scriptRuns, id: \.seq) { fieldsSection($0, title: "Script run: \(AuditPresentation.title($0))") }
    }
    .accessibilityIdentifier("audit-detail")
  }

  /// A notification's outcome, where it was shown, and the tool call it was for.
  @ViewBuilder
  private func notificationSection(_ notification: AuditNotification, on harness: HarnessConnection)
    -> some View
  {
    Section {
      let outcome = notification.outcome.text
      if !outcome.isEmpty {
        LabeledContent("Outcome", value: outcome)
          .accessibilityIdentifier("audit-detail-outcome")
      }
      if notification.wasOnScreen {
        Text("Asked (on screen)")
          .foregroundStyle(.secondary)
      }
      ForEach(notification.deliveries, id: \.self) { line in
        Label(line, systemImage: "bell")
      }
      if let call = notification.toolCall {
        NavigationLink(value: HarnessAuditEntryRef(pairingID: harness.id, seq: call)) {
          Label("The Tool Call It Was For", systemImage: "wrench.and.screwdriver")
        }
        .accessibilityIdentifier("audit-open-tool-call")
      }
    } header: {
      Text(notification.headline)
    }
  }

  /// A nanoagent's answer: how it ended, what it did, its push questions, and its
  /// conversation, when this iPhone still has it.
  @ViewBuilder
  private func nanoSection(_ answer: AuditNanoAnswer) -> some View {
    Section {
      if let status = answer.status {
        LabeledContent("Status", value: status)
          .foregroundStyle(answer.isProblem ? Color.red : Color.primary)
          .accessibilityIdentifier("audit-nano-status")
      }
      if let summary = answer.summary { LabeledContent("Did", value: summary) }
      if let model = answer.model { LabeledContent("Model", value: model) }
      if let repo = answer.repo { LabeledContent("Repo", value: repo) }
      if let duration = answer.duration { LabeledContent("Took", value: duration) }
      ForEach(answer.pushes) { push in
        Label("\(push.headline) \(push.outcomeText)", systemImage: "arrow.up.circle")
      }
      if let note = answer.reportedNote {
        Text(note).font(.footnote).foregroundStyle(.secondary)
      }
      if let id = state.nano.summaries.first(where: { $0.id == answer.nano })?.id {
        DetailLink(.nano(NanoRef(id: id))) {
          Label("Open the Conversation", systemImage: "iphone")
        }
        .accessibilityIdentifier("audit-nano-open")
      } else {
        Text("This conversation is no longer on this iPhone.")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    } header: {
      Text(answer.headline)
    }
  }

  /// A resume queue's report: the agents resumed, then those held, skipped and failed.
  @ViewBuilder
  private func resumeSections(_ queue: AuditResumeQueue) -> some View {
    Section {
      if let mode = queue.mode { LabeledContent("Mode", value: mode) }
      ForEach(queue.resumed, id: \.self) { Text($0) }
    } header: {
      Text("Resumed (\(queue.resumedCount))")
    }
    resumeItems("Held", queue.held, count: queue.heldCount)
    resumeItems("Skipped", queue.skipped, count: queue.skippedCount)
    resumeItems("Failed", queue.failed, count: queue.failedCount)
  }

  @ViewBuilder
  private func resumeItems(_ title: String, _ items: [AuditResumeQueue.Item], count: Int) -> some View {
    if count > 0 {
      Section {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          VStack(alignment: .leading, spacing: 2) {
            Text(item.agent)
            let why = [item.reason, item.detail].filter { !$0.isEmpty }.joined(separator: ": ")
            if !why.isEmpty {
              Text(why)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .accessibilityElement(children: .combine)
        }
      } header: {
        Text("\(title) (\(count))")
      }
    }
  }

  @ViewBuilder
  private func fieldsSection(_ entry: AuditEntry, title: String?) -> some View {
    Section {
      ForEach(AuditPresentation.fields(entry)) { field in
        Group {
          if AuditPresentation.stacksField(field.value, accessibilitySize: typeSize.isAccessibilitySize) {
            // A long value, or a large type size: the label above, the value at full width.
            VStack(alignment: .leading, spacing: 2) {
              Text(field.label)
                .font(.footnote)
                .foregroundStyle(.secondary)
              fieldValue(field, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          } else {
            LabeledContent(field.label) { fieldValue(field, alignment: .trailing) }
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audit-field-\(entry.seq)-\(field.key)")
      }
    } header: {
      if let title { Text(title) }
    }
  }

  private func fieldValue(_ field: AuditPresentation.Field, alignment: TextAlignment) -> some View {
    Text(field.value)
      .foregroundStyle(field.isRedacted ? Color.secondary : Color.primary)
      .italic(field.isRedacted)
      .multilineTextAlignment(alignment)
      .textSelection(.enabled)
  }

  /// The running agent session of the conversation (its stamp, or a directory name that
  /// begins with it); nil when none runs: the link shows only while its agent runs.
  private func running(_ conversation: String?, on harness: HarnessConnection) -> HarnessSessionID? {
    guard let conversation, !conversation.isEmpty else { return nil }
    return harness.agentSessions.first {
      guard let stamp = harness.summary($0.session)?.conversation else { return false }
      return stamp == conversation || stamp.hasPrefix(conversation + "-")
    }?.session
  }
}

/// The filter sheet: the lists (agents, microspaces, kinds, categories, outcomes) as
/// choices, sandboxed or not, a time range and free text. Done shows the log through it.
struct AuditFilterSheet: View {
  @State var filter: AuditFilter
  let options: AuditPresentation.FilterOptions
  /// The filter chosen; nil when cancelled.
  let finish: (AuditFilter?) -> Void

  @State private var since = Date().addingTimeInterval(-24 * 3600)
  @State private var until = Date()

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(
            "Text in the entry",
            text: Binding(get: { filter.text ?? "" }, set: { filter.text = $0.isEmpty ? nil : $0 })
          )
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("audit-filter-text")
        }
        choices("Kinds", options.kinds, \.kinds)
        choices("Outcomes", options.outcomes, \.outcomes)
        choices("Categories", options.categories, \.categories)
        choices("Agents", options.agents, \.agents)
        choices("Microspaces", options.microspaces, \.microspaces)
        Section {
          Picker("Sandboxed", selection: $filter.sandboxed) {
            Text("Either").tag(Bool?.none)
            Text("Sandboxed").tag(Bool?.some(true))
            Text("Unsandboxed").tag(Bool?.some(false))
          }
          .accessibilityIdentifier("audit-filter-sandboxed")
        }
        Section("Time") {
          Toggle("Since", isOn: Binding(
            get: { filter.since != nil },
            set: { filter.since = $0 ? AuditPresentation.wireTime(since) : nil }))
          if filter.since != nil {
            DatePicker("From", selection: $since)
              .onChange(of: since) { _, date in filter.since = AuditPresentation.wireTime(date) }
          }
          Toggle("Until", isOn: Binding(
            get: { filter.until != nil },
            set: { filter.until = $0 ? AuditPresentation.wireTime(until) : nil }))
          if filter.until != nil {
            DatePicker("To", selection: $until)
              .onChange(of: until) { _, date in filter.until = AuditPresentation.wireTime(date) }
          }
        }
        if !filter.isEmpty {
          Section {
            Button("Clear the Filter", role: .destructive) { filter = AuditFilter() }
              .accessibilityIdentifier("audit-filter-clear")
          }
        }
      }
      .textCase(nil)
      .navigationTitle("Filter")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { finish(nil) }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { finish(filter) }
            .accessibilityIdentifier("audit-filter-done")
        }
      }
    }
  }

  /// A list of choices, each a row that ticks when chosen; left out when there are none.
  @ViewBuilder
  private func choices(
    _ title: String, _ values: [String], _ path: WritableKeyPath<AuditFilter, [String]>
  ) -> some View {
    if !values.isEmpty {
      Section(title) {
        ForEach(values, id: \.self) { value in
          let chosen = filter[keyPath: path].contains(value)
          Button {
            if chosen {
              filter[keyPath: path].removeAll { $0 == value }
            } else {
              filter[keyPath: path].append(value)
            }
          } label: {
            HStack {
              Text(value).foregroundStyle(Color.primary)
              Spacer()
              if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
          }
          .accessibilityAddTraits(chosen ? .isSelected : [])
          .accessibilityIdentifier("audit-choice-\(value)")
        }
      }
    }
  }
}
