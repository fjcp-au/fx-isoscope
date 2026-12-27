import SwiftUI
import UIKit

/// "Notes from the car": what was said after "note that …" while driving, newest first, each
/// marked sent or not. A note can be copied, shared, deleted, opened at the conversation it was
/// said in, or sent to an agent by hand. Nothing is sent by itself. Shown only when there are notes.
@MainActor
struct CarNotesSection: View {
  let notes: CarNotes
  let agents: NanoAgents
  /// Asks the screen to show the send sheet for a note (a sheet isn't put on a Section).
  let send: (CarNote) -> Void
  @Environment(\.sharedWindowActions) private var actions

  var body: some View {
    if !notes.notes.isEmpty {
      Section {
        ForEach(notes.notes) { note in
          CarNoteRow(note: note)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
              Button(role: .destructive) {
                notes.remove(note.id)
              } label: {
                Label("Delete", systemImage: "trash")
              }
            }
            .swipeActions(edge: .leading) {
              Button {
                send(note)
              } label: {
                Label("Send to Agent", systemImage: "paperplane")
              }
              .tint(.accentColor)
            }
            .contextMenu { menu(for: note) }
            .accessibilityIdentifier("car-note-row")
        }
      } header: {
        Text("Notes from the car")
          .font(.subheadline.weight(.semibold))
          .textCase(nil)
          .accessibilityIdentifier("car-notes-header")
      }
    }
  }

  @ViewBuilder
  private func menu(for note: CarNote) -> some View {
    Button("Send to Agent…", systemImage: "paperplane") { send(note) }
    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = note.text }
    ShareLink(item: note.text)
    if let id = note.conversation, agents.summaries.contains(where: { $0.id == id }) {
      Button("Open Conversation", systemImage: "bubble.left") {
        actions.openDetail(.nano(NanoRef(id: id)))
      }
    }
    Button("Delete", systemImage: "trash", role: .destructive) { notes.remove(note.id) }
  }
}

/// One note: its words, and under them when it was made and whether it went to an agent.
struct CarNoteRow: View {
  let note: CarNote

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(note.text)
      HStack(spacing: 6) {
        Image(systemName: "car.fill")
          .accessibilityHidden(true)
        Text(note.date.formatted(.relative(presentation: .named)))
        Text("·")
        if let sent = note.sent {
          Label("Sent \(sent.formatted(.relative(presentation: .named)))", systemImage: "checkmark")
            .labelStyle(.titleAndIcon)
        } else {
          Text("Not sent")
            .foregroundStyle(.orange)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}

/// "Send to agent…": the agents of every paired window, read now; choosing one sends the note
/// to it, "Note from the car, 2026-11-20 08:14+11:00: …". The note is marked sent only when it
/// was sent or queued; an agent that can't take it (waiting on an approval, stopped) says why
/// and the note stays unsent.
@MainActor
struct CarNoteSendSheet: View {
  let note: CarNote
  let notes: CarNotes
  @Environment(\.dismiss) private var dismiss

  private enum Load {
    case loading
    case loaded(SuiteSnapshot, [SuiteReader.Target])
    case noWindows
  }

  @State private var load = Load.loading
  @State private var busy = false
  @State private var refusal: String?

  var body: some View {
    NavigationStack {
      Group {
        switch load {
        case .loading:
          ProgressView("Looking for agents…")
        case .noWindows:
          ContentUnavailableView(
            "No windows to send to", systemImage: "macwindow",
            description: Text("Pair a window with this phone first."))
        case .loaded(let snapshot, let targets):
          list(snapshot, targets)
        }
      }
      .navigationTitle("Send to Agent")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("car-note-send-cancel")
        }
      }
    }
    .task { await read() }
  }

  private func list(_ snapshot: SuiteSnapshot, _ targets: [SuiteReader.Target]) -> some View {
    List {
      Section {
        Text(note.text).font(.callout)
      } footer: {
        if let refusal {
          Text("Not sent: \(refusal)")
            .foregroundStyle(.red)
            .accessibilityIdentifier("car-note-send-refusal")
        }
      }
      if snapshot.sessions.isEmpty {
        Section {
          Text("No agents are active.")
            .foregroundStyle(.secondary)
        }
      }
      ForEach(snapshot.windows) { window in
        if !window.sessions.isEmpty || !window.reachable {
          Section(window.name) {
            if !window.reachable {
              Text("This window couldn't be reached.")
                .foregroundStyle(.secondary)
            }
            ForEach(window.sessions) { session in
              Button {
                send(to: session, targets: targets)
              } label: {
                Text(session.title)
              }
              .disabled(busy)
              .accessibilityIdentifier("car-note-send-session")
            }
          }
        }
      }
    }
  }

  private func read() async {
    let (targets, _) = SuiteReader.targets()
    guard !targets.isEmpty else { return load = .noWindows }
    let snapshot = await SuiteReader.read(targets)
    load = .loaded(snapshot, targets)
  }

  private func send(to session: SuiteSnapshot.Session, targets: [SuiteReader.Target]) {
    guard let target = targets.first(where: { $0.pairing.id == session.pairingID }) else {
      refusal = "That window is no longer paired."
      return
    }
    busy = true
    refusal = nil
    Task {
      let outcome = await notes.send(note.id) { text in
        await SessionMessage.send(text, to: session, target: target)
      }
      busy = false
      if case .notSent(let why)? = outcome { refusal = why } else { dismiss() }
    }
  }
}
