import MacsSharedCore
import MicroProtocol
import SwiftUI

/// The agent's latest tool call in full (arch design
/// `2026-12-02-tool-details-pane-design.md`): the arguments and output that leave the
/// transcript (item `20261125131708`), pushed on the agent screen's stack (item 142116, the
/// new-look mockup: no half-height sheet), from a tapped call or Options > Show Details.
/// The large title is the tool's name; the parts sit in inset rounded cards.
/// It follows `MicaTranscript.latestCall` live, the output streaming in while the call runs;
/// read-only and monospaced, as the transcript's lines are.
///
/// - **Its parts:** a heading line (the tool, where it ran, how it ended), the arguments as
///   `key: value` lines, then the output and its cut note.
/// - **On one call (utools-isos-2):** a tapped tool line, or its menu's Show Call Details,
///   opens it on that call (`pinned`), and its Follow button goes back to the latest.
struct ToolCallDetailScreen: View {
  let transcript: MicaTranscript?
  let style: TranscriptStyle
  /// The entry of the call shown instead of the latest; nil follows the latest.
  @Binding var pinned: Int?

  var body: some View {
    let call = transcript.flatMap { Self.shown($0, pinned: pinned) }
    return Group {
      if let transcript, let call {
        ScrollView {
          content(call, sandboxed: Self.sandboxed(call, in: transcript))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        ContentUnavailableView(
          "No Details", systemImage: "wrench.and.screwdriver",
          description: Text("The agent's tool calls show here as it makes them."))
      }
    }
    .detailPage(title: call.map { Self.title($0) } ?? "Details")
    .toolbar {
      if let transcript, Self.isPinned(transcript, pinned: pinned) {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Follow") { pinned = nil }
            .accessibilityHint("Shows the latest call, live.")
        }
      }
    }
  }

  /// The page title: the tool's name as the Mac's band shows it (`run-shell`), from the
  /// display name (`RUN SHELL`).
  nonisolated static func title(_ call: CallDetail) -> String {
    call.name.lowercased().replacingOccurrences(of: " ", with: "-")
  }

  /// The call to show: the pinned entry's, else the latest (also when the pinned row has
  /// been trimmed away).
  static func shown(_ transcript: MicaTranscript, pinned: Int?) -> CallDetail? {
    pinned.flatMap { transcript.callDetail(forEntry: $0) } ?? transcript.latestCall
  }

  /// The screen shows a pinned call, so it offers Follow: not when the pinned row has been
  /// trimmed away, since it follows the latest then.
  static func isPinned(_ transcript: MicaTranscript, pinned: Int?) -> Bool {
    pinned.flatMap { transcript.callDetail(forEntry: $0) } != nil
  }

  private func content(_ call: CallDetail, sandboxed: Bool?) -> some View {
    let font = Font.system(size: style.secondarySize, design: .monospaced)
    return VStack(alignment: .leading, spacing: TranscriptLook.cardGap) {
      Text(Self.heading(call, sandboxed: sandboxed))
        .font(font.weight(.semibold))
        .foregroundStyle(call.ok == false ? .red : .primary)
        .accessibilityIdentifier("tool-call.heading")
        .padding(.horizontal, 4)
      if !call.argumentLines.isEmpty {
        section("Arguments") {
          ForEach(Array(call.argumentLines.enumerated()), id: \.offset) { _, line in
            Text(line).font(font).accessibilityIdentifier("tool-call.argument")
          }
        }
      }
      section("Output") {
        Text(Self.output(call)).font(font)
          .foregroundStyle(call.output.isEmpty ? TranscriptLook.secondaryInk : TranscriptLook.primaryInk)
          .accessibilityIdentifier("tool-call.output")
        if let note = call.cutNote {
          Text(note).font(.caption).foregroundStyle(TranscriptLook.secondaryInk)
        }
      }
    }
    .textSelection(.enabled)
  }

  private func section<Rows: View>(_ title: String, @ViewBuilder _ rows: () -> Rows) -> some View {
    DetailCard(heading: title, content: rows)
  }

  /// The call's entry's sandboxing, as its banner said it; nil when it didn't say.
  static func sandboxed(_ call: CallDetail, in transcript: MicaTranscript) -> Bool? {
    transcript.entries.first { $0.id == call.entryID }?.sandboxed
  }

  /// The heading line: `RUN SHELL · Sandboxed · Done · exit code 0`. The name is the call's
  /// display name, as the replay gives it (upper case, spaces for hyphens). Each part after
  /// it is a status fragment, so starts with a capital; the summary keeps its own case.
  nonisolated static func heading(_ call: CallDetail, sandboxed: Bool?) -> String {
    var parts = [call.name]
    if let sandboxed { parts.append(sandboxed ? "Sandboxed" : "Unsandboxed") }
    parts.append(status(call))
    if !call.summary.isEmpty { parts.append(call.summary) }
    return parts.joined(separator: " · ")
  }

  /// How the call stands: Running, Done, Failed, or No result (a replay cut short).
  nonisolated static func status(_ call: CallDetail) -> String {
    if call.running { return "Running" }
    switch call.ok {
    case true?: return "Done"
    case false?: return "Failed"
    case nil: return "No result"
    }
  }

  /// The output, or what stands in for none.
  nonisolated static func output(_ call: CallDetail) -> String {
    guard call.output.isEmpty else { return call.output }
    return call.running ? "No output yet." : "No output."
  }
}
