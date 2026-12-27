import MacroHarness
import MacsSharedCore
import SwiftUI

/// An agent's reminders (its scheduled prompts, scopekit 20.3.0 and 20.4.0, arch's sidebar
/// design): a row each under the agent's row, the alarm in its state's look (Due green,
/// Waiting blue), then its label and countdown (`in 12m`, or `due 20:00`). A tap opens the reminder's detail,
/// with Cancel when the hub offers it.
enum ReminderLook {
  /// The rows' and the detail's symbol, the Mac's: `alarm`, filled in either state.
  static let symbol = "alarm"
  static let title = "Reminder"
  static let goneWords = "This reminder is no longer scheduled."
  static let cancelTitle = "Cancel Reminder"
  static let turnOffTitle = "Turn Off Reminder"
  static let turnOnTitle = "Turn On Reminder"
  /// Why a switch wasn't sent: the hub's hello doesn't list `reminder-switch`.
  static let switchNotOffered = "this Mac’s harness can’t switch reminders"
  /// Why Cancel wasn't sent: the hub's hello doesn't list `reminders`.
  static let notOffered = "this Mac’s harness can’t cancel reminders"

  /// A reminder row's accessibility identifier: by the agent's stamp and the reminder's id.
  nonisolated static func rowID(stamp: String, id: String) -> String {
    "reminder-row:" + stamp + ":" + id
  }

  /// The row's text, as a screen reader says it: the row's own words (`NavState.reminder`),
  /// and a countdown's clock time: `Check the build · in 12m, at 20:00`, or
  /// `Check the build · due 20:00` (reminder countdown design, isos-5).
  nonisolated static func rowText(
    _ prompt: ScheduledPrompt, now: Date, timeZone: TimeZone = .current
  ) -> String {
    let state = NavState.reminder(prompt, now: now, timeZone: timeZone)
    let words = state.words
    // No time to say: the words fall back to the state's name, which the value says.
    guard words != state.name else { return prompt.shownLabel }
    let clock = prompt.clockText(now: now, timeZone: timeZone)
    let at = words.hasPrefix("in ") && !clock.isEmpty ? ", at " + clock : ""
    return prompt.shownLabel + " · " + words + at
  }

  /// When it last ran, for the detail: `Wed 3 Dec 09:00`, or `Not yet`.
  nonisolated static func lastRanText(
    _ prompt: ScheduledPrompt, timeZone: TimeZone = .current
  ) -> String {
    guard let text = prompt.lastRan, let date = wireDate(text) else { return "Not yet" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEE d MMM HH:mm"
    return formatter.string(from: date)
  }

  /// The wire's date-times: RFC 3339 with an offset, with or without fractional seconds.
  nonisolated static func wireDate(_ text: String) -> Date? {
    if let date = ISO8601DateFormatter().date(from: text) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text)
  }
}

/// A reminder under its agent's row: the alarm in the agent's icon column, in its state's
/// look, then its label and time. It ticks every few seconds, so it turns Due on time.
struct HarnessReminderRow: View {
  let prompt: ScheduledPrompt
  /// Off draws dimmed; off while its agent is inactive draws as the agent's off row does:
  /// an outline icon and quiet words (140744).
  var reminderState: ReminderState = .on
  @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = HarnessSidebarRow.iconColumn

  var body: some View {
    TimelineView(.periodic(from: .now, by: 5)) { context in
      let state = NavState.reminder(prompt, now: context.date)
      HStack(spacing: 8) {
        NavIconView(
          symbol: ReminderLook.symbol,
          look: reminderState == .inactive
            ? NavLook(tone: state.look.tone, filled: false) : state.look
        )
        .opacity(reminderState == .off ? 0.4 : 1)
          .frame(width: iconColumn)
          .accessibilityIdentifier("reminder-state")
        Text(prompt.shownLabel)
          .font(.caption)
          .foregroundStyle(reminderState == .on ? .primary : .secondary)
          .opacity(reminderState == .off ? 0.5 : 1)
          .lineLimit(1)
          .layoutPriority(1)
        Spacer(minLength: 4)
        Text(state.words)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .layoutPriority(2)
        Color.clear.frame(height: 1).trailingColumn(.status)  // empty, as an agent row's
      }
      .contentShape(Rectangle())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(ReminderLook.rowText(prompt, now: context.date))
      .accessibilityValue(reminderState == .on ? state.name : state.name + ", " + reminderState.words)
    }
  }
}

/// One reminder's detail: its whole prompt, schedule, next and last run, and Cancel Reminder
/// when the hub offers it. Once the harness's listing drops it (cancelled here, by its
/// agent or on the Mac), it says so.
struct ReminderScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @Environment(\.sharedWindowActions) private var actions
  let ref: HarnessReminderRef
  @State private var confirming = false
  @State private var failure: String?
  @State private var failureTitle = "Couldn't cancel the reminder"

  private var harness: HarnessConnection? { state.harness(ref.pairingID) }

  private var prompt: ScheduledPrompt? {
    harness?.reminders(forStamp: ref.stamp).first { $0.id == ref.id }
  }

  var body: some View {
    Group {
      if let prompt {
        TimelineView(.periodic(from: .now, by: 5)) { context in
          details(prompt, now: context.date)
        }
      } else {
        ContentUnavailableView {
          Label(ReminderLook.title, systemImage: ReminderLook.symbol)
        } description: {
          Text(ReminderLook.goneWords)
        }
        .accessibilityIdentifier("reminder-gone")
      }
    }
    .navigationTitle(ReminderLook.title)
    .navigationBarTitleDisplayMode(.inline)
    .alert(
      failureTitle,
      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
  }

  @ViewBuilder private func details(_ prompt: ScheduledPrompt, now: Date) -> some View {
    let nav = NavState.reminder(prompt, now: now)
    let reminderState = harness?.reminderState(prompt) ?? (prompt.enabled ? .on : .off)
    List {
      Section {
        Label {
          VStack(alignment: .leading, spacing: 2) {
            Text(prompt.shownLabel)
              .font(.headline)
            Text(nav.words == nav.name ? nav.name : nav.name + ", " + nav.words)
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        } icon: {
          NavIconView(symbol: ReminderLook.symbol, look: nav.look)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reminder-header")
        .opacity(reminderState == .off ? 0.5 : 1)
      }
      if !prompt.shownPrompt.isEmpty {
        Section("Prompt") {
          Text(prompt.shownPrompt)
            .textSelection(.enabled)
            .accessibilityIdentifier("reminder-prompt")
        }
      }
      Section {
        LabeledContent("State", value: reminderState.words)
          .accessibilityIdentifier("reminder-state-row")
        LabeledContent("Schedule", value: prompt.schedule.words())
        LabeledContent("Next", value: prompt.nextDueText(now: now))
        LabeledContent("Last Ran", value: ReminderLook.lastRanText(prompt))
        if !prompt.shownAgent.isEmpty {
          LabeledContent("Agent", value: prompt.shownAgent)
        }
      }
      if harness?.canCancelReminders == true || harness?.canSwitchReminders == true {
        Section {
          if harness?.canSwitchReminders == true, prompt.enabled || prompt.canSwitchOn(now: now) {
            // No confirm: one tap undoes it. A one-off whose time passed while off offers Cancel only.
            Button(
              prompt.enabled ? ReminderLook.turnOffTitle : ReminderLook.turnOnTitle,
              systemImage: prompt.enabled ? "bell.slash" : "bell"
            ) {
              switchReminder(prompt, on: !prompt.enabled)
            }
            .accessibilityIdentifier("reminder-switch")
            .disabled(harness?.status.isOnline != true)
          }
          if harness?.canCancelReminders == true {
            Button(ReminderLook.cancelTitle, systemImage: "xmark.circle", role: .destructive) {
              confirming = true
            }
            .accessibilityIdentifier("reminder-cancel")
            .disabled(harness?.status.isOnline != true)
          }
        }
      }
    }
    .confirmationDialog(
      "Cancel this reminder?", isPresented: $confirming, titleVisibility: .visible
    ) {
      Button(ReminderLook.cancelTitle, role: .destructive) { cancel(prompt) }
      Button("Keep It", role: .cancel) {}
    } message: {
      Text("Its agent won’t be prompted again.")
    }
  }

  private func switchReminder(_ prompt: ScheduledPrompt, on: Bool) {
    guard let harness else { return }
    if let refusal = harness.switchReminder(prompt, on: on, location: ref.microspace) {
      failureTitle = "Couldn't switch the reminder"
      failure = refusal
    }
  }

  private func cancel(_ prompt: ScheduledPrompt) {
    guard let harness else { return }
    failureTitle = "Couldn't cancel the reminder"
    if let refusal = harness.cancelReminder(prompt, location: ref.microspace) {
      failure = refusal
    } else if actions.isSplit {
      actions.closeDetail(.reminder(ref))  // the iPad's pane: `dismiss` doesn't close it
    } else {
      dismiss()
    }
  }
}
