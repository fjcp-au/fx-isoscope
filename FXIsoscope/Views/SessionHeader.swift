import MacroHarness
import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI

/// An open session's header, at the top of its screen (11 Nov; arch backlog
/// `20261110111305-isos-session-title-new-style`): the session's name, as its row in the
/// list shows it; below it, the microspace's path from the macrospace's root, drawn as the
/// list's section headers draw it (`SectionHeading`: the folders grey, the name bright),
/// then the state and the working directory. The same for agent sessions, terminals and
/// viewers, on the phone and the iPad.
struct SessionHeader: View {
  let title: String
  let heading: HarnessLocation.Heading
  var state: String? = nil
  /// The state's colour (an ended session's, as its row); grey when nil.
  var stateTone: Color? = nil
  /// Where it works within the microspace (`docs/`); nil at its root.
  var workdir: String? = nil
  /// "Home: $/tools/fx-x/" (`HarnessRowText.home`) for an agent whose home isn't the
  /// microspace's root; nil for the rest.
  var home: String? = nil
  /// The microspace's icon beside the subtitle. Off on an agent's screen (22 Nov;
  /// arch backlog 20261121202706), whose subtitle, the microspace's name alone, takes the
  /// whole width and shrinks to fit rather than being cut (`SessionHeaderText.subtitleFits`).
  var showsSymbol = true

  var body: some View {
    VStack(spacing: 1) {
      Text(title)
        .font(.headline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .truncationMode(.tail)
        .accessibilityIdentifier("session-title")
      // The microspace's name, centred under the title (1.105.0, the user, 15 Nov); its icon
      // hangs in the padding to the left, outside the centring, and the whole is faded so
      // the title is the emphasis. The padding keeps a long name clear of the toolbar.
      if showsSymbol {
        Text(SessionHeaderText.subtitlePath(heading))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
          .accessibilityIdentifier("session-subtitle")
          .overlay(alignment: .leading) {
            HeadingIconView(icon: heading.icon, textStyle: .caption, scale: .small)
              .foregroundStyle(.tertiary)
              .fixedSize()
              .alignmentGuide(.leading) { $0[.trailing] + 5 }
              .accessibilityHidden(true)
          }
          .padding(.horizontal, 20)
      } else {
        Text(SessionHeaderText.subtitlePath(heading))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(SessionHeaderText.subtitleFits)
          .truncationMode(.middle)
          .accessibilityIdentifier("session-subtitle")
      }
      if state != nil || workdir != nil || home != nil {
        HStack(spacing: 6) {
          if let state {
            Text(state)
              .font(.caption)
              .foregroundStyle(stateTone.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
              .lineLimit(1)
              .fixedSize()
          }
          if let workdir {
            WorkdirLabel(workdir: workdir)
          }
          if let home {
            Text(home)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .accessibilityIdentifier("session-home")
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
  }
}

/// An agent's own progress (`set-progress`, scki 6.24.1) at the top of its screen, under
/// the bar's title and microspace: the header's third and fourth rows (23 Nov; arch
/// backlog 20261122210201 and 20261123040919): the bar, wide, then its words ("3 of 7 ·
/// tests") whole, on up to two lines, since the list's rows draw the bar alone. A strip
/// under the navigation bar (`safeAreaBar`), not more of the principal item, which the bar
/// never grows to hold. Shown only while the agent has a progress; dimmed once stale (a
/// minute's tick: staleness only changes at 30 minutes, so no 10 s redraw of the screen).
struct AgentProgressStrip: View {
  let progress: HarnessAgentProgress

  /// The bar's width: the most of the narrowest phone a centred bar looks right at.
  static let barWidth: CGFloat = 160

  var body: some View {
    TimelineView(.everyMinute) { context in
      let stale = progress.isStale(now: context.date)
      VStack(spacing: 3) {
        if let fraction = progress.fraction {
          // The bar says how far, in percent; the words below say the rest, once.
          AgentProgressBar(
            fraction: fraction,
            text: Self.barValue(
              fraction, stale: progress.staleWordsWhenStale(now: context.date)),
            stale: stale, width: Self.barWidth, height: 5
          )
          .accessibilityIdentifier("session-progress-bar")
          .padding(.vertical, 2)
        }
        Text(progress.text)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .opacity(stale ? 0.5 : 1)
          // With no bar (a label alone), the words say it has gone stale.
          .accessibilityLabel(
            ([progress.spoken]
              + [progress.fraction == nil
                ? progress.staleWordsWhenStale(now: context.date) : nil]
              .compactMap { $0 }).joined(separator: ", "))
          .accessibilityIdentifier("session-progress-text")
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 20)
      .padding(.bottom, 6)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("session-progress")
    }
  }

  /// What a screen reader says for the bar: "43 percent", and scopekit's
  /// `HarnessAgentProgress.staleWords` ("not updated for 30 minutes") once stale.
  nonisolated static func barValue(_ fraction: Double, stale: String?) -> String {
    (["\(Int((min(1, max(0, fraction)) * 100).rounded())) percent"] + [stale].compactMap { $0 })
      .joined(separator: ", ")
  }
}

extension View {
  /// The header as a toolbar's principal item, kept to the width the bar can centre. The
  /// bar centres a principal item on the screen only while it fits between the same
  /// margins on both sides; a wider one (the Shared Windows and Options buttons take more
  /// room on the right than the back button does on the left) is pushed to the left, both
  /// lines of it (16 Nov). So it is held to the screen less twice the right side's
  /// room, and a longer title truncates (or shrinks a little) instead.
  func centredInTheBar(sideRoom: CGFloat = SessionHeader.sideRoom) -> some View {
    containerRelativeFrame(.horizontal) { width, _ in
      max(width - 2 * sideRoom, 100)
    }
  }
}

extension SessionHeader {
  /// What the buttons at the bar's right, with the bar's margin, take.
  static let sideRoom: CGFloat = 132
}

/// What a session's header says, kept from the views so it can be tested.
enum SessionHeaderText {
  /// The heading of `location`'s microspace on `harness`'s window, as its section shows it.
  @MainActor
  static func heading(_ location: String, on harness: HarnessConnection?) -> HarnessLocation.Heading {
    HarnessLocation.heading(
      location, folder: harness?.folders.items?.first { $0.location == location },
      macrospace: harness?.name ?? "")
  }

  /// An agent session's subtitle (1.102.0, the user, 15 Nov): the microspace's own name
  /// alone, with its icon; none of the folders above it. An attached agent's is its file's
  /// name (`about`; arch/leadarch, 2026-12-02), since its title is MICA's.
  static func agentHeading(_ heading: HarnessLocation.Heading, file: String? = nil)
    -> HarnessLocation.Heading
  {
    HarnessLocation.Heading(
      folders: [], name: file.flatMap { $0.isEmpty ? nil : $0 } ?? heading.name, icon: heading.icon)
  }

  /// The file an agent's subtitle names: the live summary's `about` while there is a summary
  /// (`.some(nil)` once detached), else the last one seen (`shown`); none when it would
  /// repeat the title, so the microspace shows instead.
  static func attachedFile(live: String??, shown: String?, title: String) -> String? {
    let file = live ?? shown
    return file == title ? nil : file
  }

  /// How far an agent's subtitle shrinks to show the microspace's whole name before it is
  /// cut (in the middle, as a last resort): a caption at this scale is still legible.
  static let subtitleFits: CGFloat = 0.6

  /// The subtitle's path: each folder regular, the name semibold, in the header's one faded
  /// colour (the header sets it).
  static func subtitlePath(_ heading: HarnessLocation.Heading) -> AttributedString {
    var path = AttributedString(
      heading.folders.map { $0 + HarnessLocation.Heading.separator }.joined())
    var name = AttributedString(heading.name)
    name.inlinePresentationIntent = .stronglyEmphasized
    path += name
    return path
  }

  /// A terminal's working directory as a row shows an agent's (`docs/`): its shell's
  /// folder (absolute, from OSC 7) below its microspace's; nil at the microspace's root,
  /// outside it, or unknown.
  static func terminalWorkdir(cwd: String?, location: String, root: String?) -> String? {
    guard let cwd, !cwd.isEmpty else { return nil }
    let base: String
    if location.hasPrefix("/") {
      base = location
    } else if let root {
      base = location == "." || location.isEmpty ? root : root + "/" + location
    } else {
      return nil
    }
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    guard cwd.hasPrefix(trimmed + "/") else { return nil }
    let below = cwd.dropFirst(trimmed.count + 1)
    return below.isEmpty ? nil : "\(below.hasSuffix("/") ? String(below.dropLast()) : String(below))/"
  }

  /// A viewer's state in words, as the header says it; nil while it shows the file.
  static func viewerState(_ state: ViewerState?, ended: Bool) -> String? {
    if ended { return "Closed" }
    switch state {
    case nil: return "Opening…"
    case .ok: return nil
    case .missing: return "File missing"
    case .refused: return "Not allowed"
    case .tooLarge: return "Too large"
    case .error: return "Error"
    }
  }

  /// What a screen reader says for the header.
  static func label(
    title: String, heading: HarnessLocation.Heading, state: String?, workdir: String?
  ) -> String {
    [title, heading.text, state, workdir].compactMap { $0 }.joined(separator: ", ")
  }
}
