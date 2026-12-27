import NanoChat
import SwiftUI

/// "On this iPhone": the window of the phone's own nanoagents (plain chats with an API
/// provider, no harness behind them). Its conversations, newest first, each titled by its
/// first message; a swipe deletes one; New Agent opens an empty conversation with the
/// default provider and its default model. With no provider set up yet, it says where to
/// set one.
struct NanoWindowScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.sharedWindowActions) private var actions
  let openSettings: () -> Void
  /// The car note being sent to an agent: the sheet is on the list, not on a section of it.
  @State private var sending: CarNote?

  private var agents: NanoAgents { state.nano }

  var body: some View {
    Group {
      if agents.providers.isEmpty {
        ContentUnavailableView {
          Label("No Provider Yet", systemImage: "iphone")
        } description: {
          Text(
            "Agents on this iPhone work through an AI provider, straight from this phone. "
              + "Add a provider and its API key in Settings, under Agents on This iPhone.")
            .accessibilityIdentifier("nano-no-provider")
        } actions: {
          Button("Open Settings", action: openSettings)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("nano-open-settings")
        }
      } else {
        list
      }
    }
    .navigationTitle("On This iPhone")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var list: some View {
    List {
      Section {
        if agents.summaries.isEmpty {
          Text("No conversations yet. Start one with New Agent.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("nano-empty")
        }
        ForEach(agents.summaries, id: \.id) { summary in
          DetailLink(.nano(NanoRef(id: summary.id))) {
            NanoConversationRow(summary: summary, isCar: agents.isCar(summary.id))
          }
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
              delete(summary)
            } label: {
              Label("Delete", systemImage: "trash")
            }
          }
          .accessibilityIdentifier("nano-row")
        }
      } header: {
        HStack(spacing: 8) {
          Text("Agents")
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
          Spacer()
          Button("New Agent", systemImage: "plus.circle", action: newAgent)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(RowColumns.glyphFont)
            .disabled(!agents.canStartConversation)
            .accessibilityIdentifier("nano-new-agent")
        }
      }
      CarNotesSection(notes: CarNotes.shared, agents: agents) { sending = $0 }
    }
    .sheet(item: $sending) { note in
      CarNoteSendSheet(note: note, notes: CarNotes.shared)
    }
    .listStyle(.plain)
    .refreshable { agents.reload() }
    .onAppear { agents.reload() }
    .accessibilityIdentifier("nano-list")
  }

  private func newAgent() {
    guard let session = agents.newSession() else { return }
    state.focusNanoComposerOn = session.id
    actions.openDetail(.nano(NanoRef(id: session.id)))
  }

  private func delete(_ summary: NanoConversationSummary) {
    actions.closeDetail(.nano(NanoRef(id: summary.id)))
    agents.delete(id: summary.id)
  }
}

/// One conversation in the list: its title, and under it when it last moved and the model
/// (a car first when it was spoken in the car).
struct NanoConversationRow: View {
  let summary: NanoConversationSummary
  /// Whether it was spoken in the car (CarPlay): marked with a car.
  var isCar = false

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(summary.title)
        .lineLimit(1)
      HStack(spacing: 6) {
        if isCar {
          Image(systemName: "car.fill")
            .accessibilityLabel("In the car")
        }
        Text(summary.lastActivity.formatted(.relative(presentation: .named)))
        if !summary.model.isEmpty {
          Text("·")
          Text(summary.model).lineLimit(1)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The switcher's card for "On this iPhone": its latest conversations, drawn small.
struct NanoWindowCard: View {
  let agents: NanoAgents
  let isCurrent: Bool

  /// Titles the miniature shows before "+ N more".
  private static let maxRows = 8

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      miniature
        .frame(height: 150, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
          RoundedRectangle(cornerRadius: 14)
            .strokeBorder(
              isCurrent ? Color.accentColor : Color(uiColor: .separator),
              lineWidth: isCurrent ? 3 : 0.5)
        }
      HStack(spacing: 4) {
        Image(systemName: "iphone").font(.caption)
        Text("On This iPhone")
          .font(.footnote.weight(.medium))
          .lineLimit(1)
      }
      Text(summaryLine)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("On This iPhone, \(summaryLine)")
    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
  }

  private var summaryLine: String {
    if agents.providers.isEmpty { return "No provider yet" }
    let count = agents.summaries.count
    return count == 1 ? "1 conversation" : "\(count) conversations"
  }

  private var miniature: some View {
    let shown = agents.summaries.prefix(Self.maxRows)
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(shown), id: \.id) { summary in
        HStack(spacing: 5) {
          Image(systemName: "bubble.left")
            .font(.system(size: 7))
            .foregroundStyle(.secondary)
            .frame(width: 6)
          Text(summary.title)
            .font(.system(size: 10))
            .lineLimit(1)
        }
      }
      if agents.summaries.count > shown.count {
        Text("+ \(agents.summaries.count - shown.count) more")
          .font(.system(size: 9))
          .foregroundStyle(.secondary)
      }
      if agents.summaries.isEmpty {
        Text(agents.providers.isEmpty ? "Set up a provider in Settings" : "No conversations yet")
          .font(.system(size: 10))
          .foregroundStyle(.secondary)
      }
    }
    .padding(10)
  }
}
