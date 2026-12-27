import MacroHarness
import MacsSharedCore
import SwiftUI

/// What the Resuming entry and its view show, worked out from scopekit's `ResumeQueue` (its words and
/// its judgement of which buttons are on, used as they are): a plain value, so the strip's
/// states are tested without drawing it. As the Mac's `ResumeStripContent`; fx-agents-arch's
/// `docs/resume-after-relaunch-design.md`, "What the user sees" and "The Mac and the phone".
struct ResumeStripContent: Equatable {
  /// "Resuming: 2 running, 3 queued, 1 held".
  var headline: String
  /// The queue's own state (paused, held and why); nil when simply running.
  var note: String?
  /// The buttons that are on, in the order they are drawn.
  var buttons: [Action]
  var rows: [Row]
  /// The Resuming row's navigation state: scopekit's `NavState.resuming` of the queue.
  var state: NavState

  enum Action: Equatable, Hashable {
    case pause, resumeNow, startAll, skipAll
    /// Emergency Provider for All, and Emergency Off for All (em-isos-1): the window's
    /// switch, offered here as on the gauge, so limited entries can resume on the provider.
    case emergencyOn, emergencyOff

    var title: String {
      switch self {
      case .pause: ResumeControls.pauseTitle
      case .resumeNow: ResumeControls.resumeNowTitle
      case .startAll: ResumeControls.startAllTitle
      case .skipAll: ResumeControls.skipAllTitle
      case .emergencyOn: EmergencyStatus.onForAllTitle
      case .emergencyOff: EmergencyStatus.offForAllTitle
      }
    }

    var identifier: String {
      switch self {
      case .pause: "resume-pause"
      case .resumeNow: "resume-now"
      case .startAll: "resume-start-all"
      case .skipAll: "resume-skip-all"
      case .emergencyOn: "resume-emergency-on"
      case .emergencyOff: "resume-emergency-off"
      }
    }
  }

  struct Row: Equatable, Identifiable {
    var id: String
    var name: String
    /// The entry's state in plain words ("held: …", "skipped", "starting").
    var words: String
    var state: ResumeEntryState
    var canSkip: Bool
    var canStartNow: Bool
    /// The start button's title: "Try now" for a limited entry (after a top-up, or before
    /// its window resets), else "Start this one" (scopekit's `ResumeEntryControls.startTitle`).
    var startTitle: String = ResumeEntryControls.startNowTitle
  }

  /// Nil when the entry is not shown (nothing listed: nothing to resume, or the queue is done).
  /// The emergency buttons follow the queue's, each when `emergency` offers it.
  @MainActor
  init?(_ queue: ResumeQueue, emergency: EmergencyStatus = EmergencyStatus()) {
    guard queue.showsStrip else { return nil }
    headline = queue.stripText
    note = queue.note
    state = .resuming(queue.snapshot)
    var buttons: [Action] = []
    if queue.canPause { buttons.append(.pause) }
    if queue.canResumeNow { buttons.append(.resumeNow) }
    if queue.canStartAll { buttons.append(.startAll) }
    if queue.canSkipAll { buttons.append(.skipAll) }
    buttons += Self.emergencyButtons(emergency)
    self.buttons = buttons
    rows = queue.entries.map { entry in
      let controls = queue.controls(for: entry)
      return Row(
        id: entry.id, name: Self.name(of: entry), words: Self.words(for: entry, in: queue),
        state: entry.state, canSkip: controls.skip, canStartNow: controls.startNow,
        startTitle: ResumeEntryControls.startTitle(for: entry))
    }
  }

  /// What a row calls its agent: the harness's display name, else its address, else
  /// "Agent"; never the stamp (an older harness sends neither name nor address).
  static func name(of entry: ResumeEntry) -> String {
    let name = entry.displayName
    return name == entry.stamp ? "Agent" : name
  }

  /// An entry's words: scopekit's, with its shells' names after them (item 085833, as the
  /// Mac's `ResumingContent.words(for:in:)`). Scopekit names them for a queued or starting
  /// entry; a held, skipped or failed one gets them here.
  @MainActor
  static func words(for entry: ResumeEntry, in queue: ResumeQueue) -> String {
    let words = queue.words(for: entry)
    return words + shellsWords(entry, after: words)
  }

  /// What an entry's shells add after `words`: nothing for a queued or starting entry, whose
  /// words already name them, or for an entry with none; " Its shells: build, tests." after
  /// words that end a sentence, else ", with its shells: build, tests".
  static func shellsWords(_ entry: ResumeEntry, after words: String) -> String {
    guard !entry.shells.isEmpty, entry.state != .queued, entry.state != .starting else {
      return ""
    }
    let names = entry.shells.joined(separator: ", ")
    return words.hasSuffix(".") ? " Its shells: \(names)." : ", with its shells: \(names)"
  }

  /// The resumer's rule (item 085833; fx-agents-arch's
  /// `docs/2026-12-02-resume-running-shells-design.md`, "When the resumer resumes agents
  /// today"): when the harness brings agents back, and when it doesn't. The top of the
  /// Resuming view, empty queue or not.
  // A word-for-word copy of the Mac's `ResumingContent.ruleLines` (fx-macroscope's
  // `ResumingViews.swift`, macs-34): keep them in step until arch's item 20261202131934
  // moves the text to scopekit.
  static let ruleLines = [
    "At each start, the harness queues:",
    "• each agent that was mid-turn (working, waiting on the AI or a tool, or at an approval)",
    "• each agent with lines you queued for it",
    "• each agent with shells marked to come back, which run again",
    "• each microspace's standing agents, started idle",
    "• each agent a usage limit stopped, once the limit lifts",
    "It never resumes:",
    "• an idle agent: mail starts it when mail comes",
    "• an agent you stopped, or whose tab you closed",
    "• an agent that ended itself",
    "It holds for you: a cut older than 24 hours, a crash loop, a full microspace, a locked"
      + " conversation, or [harness] resume = \"ask\".",
    "A quit is not a stop: quitting FXMacroscope or closing a macrospace resumes its agents"
      + " next time.",
  ]

  /// `ruleLines` as one text.
  static var rule: String { ruleLines.joined(separator: "\n") }

  /// The emergency buttons the window offers: on while a provider is named, off while some
  /// agent is switched.
  static func emergencyButtons(_ emergency: EmergencyStatus) -> [Action] {
    (emergency.offersOn ? [.emergencyOn] : []) + (emergency.offersOff ? [.emergencyOff] : [])
  }
}

/// The Resuming entry at the top of a window's list after FXMacroscope is relaunched (backlog
/// 110447, the user's option B): one row, as the Audit trail's; it opens `ResumingScreen`. The
/// list leaves it out while there is nothing to resume (the phone has less room). Its icon is
/// the navigation state's look (fx-agents-arch `docs/2026-12-01-navigation-states-design.md`):
/// no badge and no motion; the finer state is words.
struct ResumingRow: View {
  let state: NavState

  static let symbol = "arrow.clockwise.circle"

  var body: some View {
    Label {
      Text("Resumer")
    } icon: {
      NavIconView(symbol: Self.symbol, look: state.look)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Self.label(state))
  }

  static func label(_ state: NavState) -> String { "Resumer, \(state.words)" }
}

/// The Resumer view: what the harness is resuming, what is queued, what is held and why,
/// with Pause, Resume now and Skip (one, or all). The harness decides everything; this shows
/// its queue and sends the requests. Once the queue empties it says so. The resumer's rule
/// heads it either way (item 085833).
struct ResumingScreen: View {
  @Environment(AppState.self) private var state
  let ref: HarnessResumeRef

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }
  private var queue: ResumeQueue? { harness?.resumeQueue }

  var body: some View {
    Group {
      if let harness, let queue,
        let content = ResumeStripContent(queue, emergency: harness.emergencyStatus)
      {
        ResumingList(queue: queue, content: content) { on in _ = harness.setEmergencyForAll(on) }
      } else {
        List {
          Section { ResumingRule(openByDefault: true) }
          Section {
            ContentUnavailableView("Nothing to Resume", systemImage: "arrow.clockwise.circle")
          }
        }
      }
    }
    .navigationTitle("Resumer")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// The resumer's rule at the top of the Resuming view (item 085833, as the Mac's): a "When
/// agents resume" disclosure, open with nothing to resume and closed while there are entries,
/// so the list keeps the screen; once the user opens or closes it, it stays so while shown.
struct ResumingRule: View {
  let openByDefault: Bool
  /// The user's choice; nil until he makes one, so it follows `openByDefault`.
  @State private var open: Bool?

  static let title = "When agents resume"

  var body: some View {
    DisclosureGroup(
      isExpanded: Binding(get: { open ?? openByDefault }, set: { open = $0 })
    ) {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(ResumeStripContent.ruleLines, id: \.self) { line in
          Text(line)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
    } label: {
      Text(Self.title).font(.subheadline.weight(.semibold))
    }
    .accessibilityIdentifier("resuming-rule")
  }
}

/// The Resuming view's list: the resumer's rule, folded; the headline and the queue's note,
/// the queue's buttons, then each entry with its own Start now and Skip.
private struct ResumingList: View {
  let queue: ResumeQueue
  let content: ResumeStripContent
  /// Sends Emergency Provider for All (`true`) or Emergency Off for All.
  let setEmergencyForAll: (Bool) -> Void

  var body: some View {
    List {
      Section { ResumingRule(openByDefault: false) }
      Section {
        VStack(alignment: .leading, spacing: 6) {
          Text(content.headline)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("resume-headline")
          if let note = content.note {
            Text(note)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("resume-note")
          }
        }
        if !content.buttons.isEmpty {
          HStack(spacing: 12) {
            ForEach(content.buttons, id: \.self) { button in
              Button(button.title) { press(button) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier(button.identifier)
            }
          }
        }
      }
      Section {
        ForEach(content.rows) { row in rowView(row) }
      }
    }
    .accessibilityIdentifier("resume-strip")
  }

  private func rowView(_ row: ResumeStripContent.Row) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 10) {
        Text(row.name)
          .font(.footnote.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        if row.canStartNow {
          Button(row.startTitle) { start(row) }
            .buttonStyle(.borderless)
            .font(.footnote)
        }
        if row.canSkip {
          Button(ResumeEntryControls.skipTitle) { skip(row) }
            .buttonStyle(.borderless)
            .font(.footnote)
        }
      }
      Text(row.words)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("resume-entry-\(row.id)")
  }

  private func press(_ button: ResumeStripContent.Action) {
    switch button {
    case .pause: queue.pause()
    case .resumeNow: queue.resumeNow()
    case .startAll: queue.startAll()
    case .skipAll: queue.skipAll()
    case .emergencyOn: setEmergencyForAll(true)
    case .emergencyOff: setEmergencyForAll(false)
    }
  }

  private func entry(_ row: ResumeStripContent.Row) -> ResumeEntry? {
    queue.entries.first { $0.id == row.id }
  }

  private func start(_ row: ResumeStripContent.Row) {
    if let entry = entry(row) { queue.start(entry) }
  }

  private func skip(_ row: ResumeStripContent.Row) {
    if let entry = entry(row) { queue.skip(entry) }
  }
}
