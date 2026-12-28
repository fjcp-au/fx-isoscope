import Foundation

/// The demo's shared windows, scenario by scenario: what the screenshots show and the UI
/// tests drive.
enum DemoWindows {
  static let air = DemoHarness.Mac(id: "demo-air", name: "Sam's MacBook Air")
  /// Macs list by name, and the first window opens first: "Studio Mac mini" sorts after
  /// "Sam's MacBook Air", so fx-agents (the Air's) is the window the app opens on.
  static let mini = DemoHarness.Mac(id: "demo-mini", name: "Studio Mac mini")
  /// A pairing link with this token is refused, as a stale QR code's is.
  static let refusedToken = "expired"

  static let longCommand =
    "run-shell: " + Array(repeating: "xcodebuild test -scheme FXIsoscope -destination 'platform=iOS Simulator,name=iPhone 18 Pro'", count: 8)
    .joined(separator: " && ")
  /// The Rust port's question: markdown, as an `ask-human` request is (mitp's contract),
  /// so the card is seen to render it (code spans, a list).
  static let question =
    "Which crate should hold the wire types?\n\n"
    + "- `macroharness-core`, beside the harness\n"
    + "- a new **micro-wire** crate, which the phone's tests can read alone"
  static let longQuestion =
    "Which crate should hold the wire types? "
    + Array(repeating: "macroharness-core keeps them beside the harness, but a new crate lets the phone's tests read them without the rest.", count: 10)
    .joined(separator: " ")

  /// The demo's reminders (scheduled prompts), as the `scheduled-prompts` line carries
  /// them: Rust port's due in an hour, Release notes' every weekday morning; `next_due` is
  /// from now, with its offset.
  static func scheduledPrompts(now: Date = .now) -> [[String: Any]] {
    let format = ISO8601DateFormatter()
    format.timeZone = .current
    return [
      [
        "id": "sp-demo-1", "stamp": "20261110-140000", "name": "Rust port",
        "address": "mitp/rust-port", "label": "Check the crate split",
        "prompt": "Check whether the wire types build in both crates, and reply to arch.",
        "schedule": ["at": format.string(from: now.addingTimeInterval(3600))],
        "created": format.string(from: now.addingTimeInterval(-600)),
        "next_due": format.string(from: now.addingTimeInterval(3600)),
      ],
      [
        "id": "sp-demo-2", "stamp": "20261111-080000", "name": "Release notes",
        "label": "", "prompt": "Read the overnight mail and update the release notes.",
        "schedule": ["calendar": "weekdays 09:00"],
        "created": format.string(from: now.addingTimeInterval(-86_400)),
        "next_due": format.string(from: now.addingTimeInterval(20 * 3600)),
      ],
    ]
  }

  /// What the `wide` scenario adds to a conversation: each row wants more width than the
  /// screen has, in a way of its own, and the screen must still scroll only up and down.
  static var wideHistory: [DemoSession.Entry] { [
    .assistant(
      "A code block with a long line, and a longer one that has no spaces:\n\n```swift\n"
        + "let message = \"" + String(repeating: "a long line of code that goes on and on ", count: 6) + "\"\n"
        + "let path = \"" + String(repeating: "/Users/me/Development/fx-agents/scopes", count: 4) + "\"\n```\n"),
    .assistant(
      "| Path | Note |\n| --- | --- |\n| "
        + String(repeating: "FXIsoscope/Views/HarnessAgentScreen", count: 5) + ".swift | one |\n"
        + "| short | " + String(repeating: "a note with many words ", count: 8) + " |\n"),
    .assistant(
      "The file is at /Users/me/Development/fx-agents/scopes/fx-isoscope/FXIsoscope/Views/HarnessAgentScreen.swift"
        + " and the page is https://github.com/fjcp-au/fx-isoscope/blob/main/FXIsoscope/Views/HarnessAgentScreen.swift?plain=1#L100-L200 today."),
    .assistant(
      "- " + String(repeating: "FXIsoscopeUITests/NotificationTapUITests", count: 4) + "\n"
        + "1. " + String(repeating: "FXIsoscopeUITests/NotificationTapUITests", count: 4) + "\n"),
    .tool(
      "run-shell",
      arguments: [
        "command": "xcodebuild test -scheme FXIsoscope -destination 'platform=iOS Simulator,name=iPhone 18 Pro' "
          + String(repeating: "-only-testing:FXIsoscopeUITests/NotificationTapUITests ", count: 4)
      ]),
    .assistant(
      "| Notifications | Authorization | Registration | Environment | Credentials | Certificates | Provisioning |\n"
        + "| --- | --- | --- | --- | --- | --- | --- |\n"
        + "| Notifications | Authorization | Registration | Environment | Credentials | Certificates | Provisioning |\n"
        + "\n# " + String(repeating: "Heading", count: 12) + "\n\n> " + String(repeating: "quoted", count: 30)
        + "\n\nInline `" + String(repeating: "code_with_underscores_", count: 6) + "` and a [link text "
        + String(repeating: "long", count: 20) + "](https://example.com/" + String(repeating: "path", count: 30) + ").\n"),
    .user("Please look at " + String(repeating: "/Users/me/Development/fx-agents/scopes/", count: 5) + "fx-isoscope"),
    .compaction(
      summary: "The user asked for a long path " + String(repeating: "/Users/me/Development/fx-agents/scopes/", count: 5)
        + " and a reply. Then " + String(repeating: "more words here ", count: 20),
      preTokens: 180_000, postTokens: 12_000),
    .tool(
      "run-shell",
      arguments: [
        "command": "echo " + String(repeating: "/Users/me/Development/fx-agents/scopes/", count: 5) + "\nls -la " + String(repeating: "x", count: 150)
      ]),
  ] }

  static func make(_ scenario: DemoScenario) -> [DemoHarness] {
    guard scenario != .unpaired else { return [] }
    let agents = fxAgents(scenario)
    agents.offline = scenario == .offline
    return [agents, fxResearch(), fxHome(), scratch()]
  }

  /// fx-agents, on the MacBook Air: every kind of session, mail, and inactive rows.
  private static func fxAgents(_ scenario: DemoScenario) -> DemoHarness {
    let root = "/Users/me/Development/fx-agents"
    let harness = DemoHarness(
      mac: air, host: "home-mac.local", port: 8801, root: root, token: "demo-agents")
    // Its window colour, so the demo shows the swatch and the band; the others have none.
    harness.color = "navy"
    harness.microspaces = [
      ".", "scopes/fx-isoscope", "scopes/fx-macroscope", "tools/fx-microharness", "tools/fx-microskills",
    ]
    // The tests' microspace lists the link, beside the README they find.
    harness.linkMicrospace = "scopes/fx-isoscope"
    // The folders New Microspace… browses: microspaces, folders holding them, and a few
    // plain folders that could become one.
    harness.folderTree = [
      ".": ["notes", "scopes", "tools"],
      "notes": ["notes/drafts"],
      "scopes": ["scopes/fx-isoscope", "scopes/fx-macroscope", "scopes/sketches"],
      "scopes/fx-isoscope": ["scopes/fx-isoscope/docs"],
      "tools": ["tools/fx-microharness", "tools/fx-microskills"],
    ]
    harness.add(.mover(held: 2))
    let approval = DemoSession.agent(
      at: "scopes/fx-isoscope", title: "Phone notifications", stamp: "20261111-090000",
      history: [
        .user("Add phone notifications, then run the tests."),
        // The audit trail's call (DemoSession.audit), for Show in Transcript (AuditUITests).
        .tool("run-shell", arguments: ["command": "git status --short"], callID: "toolu_d1"),
        // A file link, for the transcript's link and Copy Link (AgentUITests).
        .assistant(
          "Notifications are in. The unit tests are next.\n\n[docs/functional-design.md](docs/functional-design.md)"),
      ] + (scenario == .wide ? wideHistory : []),
      state: "approval",
      gate: .approve(
        command: scenario == .longAsk
          ? longCommand
          : scenario == .twoCommands
            ? "run-shell: xcodebuild test -scheme FXIsoscope\ngit status --short"
            : "run-shell: xcodebuild test -scheme FXIsoscope",
        detail: #"{"command":"xcodebuild test -scheme FXIsoscope","timeout":600}"#))
    approval.afterApproval = "All the unit tests passed."
    // Approved, it reaches the network (a quiet line under its row), and is refused twice:
    // once with a rule to copy, once for a reason no rule changes.
    approval.runNetwork = [
      (
        "net: allowed developerservices2.apple.com:443 × 3",
        ["verdict": "allowed", "host": "developerservices2.apple.com", "port": 443, "count": 3]
      ),
      (
        "net: DENIED uploads.github.com:443 --- denied by the sandbox network rules",
        [
          "verdict": "denied", "host": "uploads.github.com", "port": 443,
          "rule": #"{ action = "allow", op = "network", host = "uploads.github.com", port = 443 }"#,
          "reason": "denied by the sandbox network rules",
        ]
      ),
      (
        "net: DENIED 203.0.113.7:22 --- a raw IP address",
        ["verdict": "denied", "host": "203.0.113.7", "port": 22, "reason": "a raw IP address"]
      ),
    ]
    // Approved, the tests print as they run (`tool-output`), into the row while expanded.
    approval.runOutput = [
      ("stdout", "Build settings from command line:\n"),
      ("stdout", "CompileSwift normal arm64 (in target 'FXIsoscope')\n"),
      ("stderr", "warning: Metadata extraction skipped\n"),
      ("stdout", "Test Suite 'FXIsoscopeTests' started\n"),
      ("stdout", "Testing 40%\rTesting 80%"),
      ("stdout", "\rTesting 100%\n"),
      ("stdout", "Test Suite 'FXIsoscopeTests' passed\n"),
    ]
    approval.hasShell = true
    approval.runsInShell = scenario == .shellRun
    harness.add(approval)
    harness.add(
      .agent(
        at: "tools/fx-microharness", title: "Rust port", stamp: "20261110-140000",
        history: [
          .user("Port the wire types to Rust."),
          .assistant("Two crates could hold them."),
        ],
        state: "waiting",
        gate: .reply(scenario == .longAsk ? longQuestion : question)))
    let notes = DemoSession.agent(
      at: "tools/fx-microharness", title: "Release notes", stamp: "20261111-080000",
      history: [
        .user("Draft the release notes."),
        // A call with no other action: a tap on its line opens its details (ToolCallUITests).
        .tool("web-search", arguments: ["query": "semver release notes"], callID: "toolu_notes_search"),
        .toolResult(
          "web-search", callID: "toolu_notes_search", ok: true, content: "1. Semantic Versioning 2.0.0"),
        .tool(
          "write-file",
          arguments: [
            "path": "docs/release-notes.md",
            "content": "# Release notes\n\n## 1.15.0\n\n- Folders as sections\n- Pause from the phone\n",
          ],
          callID: "toolu_notes_write"),
        .toolResult(
          "write-file", callID: "toolu_notes_write", ok: true,
          content: "wrote docs/release-notes.md: 7 lines"),
        .tool(
          "edit-file",
          arguments: [
            "path": "docs/release-notes.md", "expected_sha": "3f2a9c1b7d4e",
            "old_string": "- Pause from the phone", "new_string": "- Pause a session from the phone",
          ],
          callID: "toolu_notes_edit"),
        // Its result, for the detail screen (ToolCallUITests).
        .toolResult(
          "edit-file", callID: "toolu_notes_edit", ok: true,
          content: "edited docs/release-notes.md: 1 replacement, now 7 lines"),
        .assistant("Drafted in docs/release-notes.md."),
      ],
      cwd: "docs")
    if scenario == .streaming {
      notes.state = "approval"
      notes.gate = .approve(command: "run-shell: git push --tags", detail: "")
      notes.afterApproval = "Pushed v1.15.0."
      notes.writesOutput = true
      for turn in 1...30 { _ = notes.entry(.assistant("Earlier entry \(turn): checked another section.")) }
    }
    if scenario == .streamLoad {
      notes.loadChunks = DemoScenario.loadChunks
      for turn in 1...DemoScenario.loadRows() {
        _ = notes.entry(.assistant("Earlier entry \(turn): checked another section."))
      }
    }
    if scenario == .progress {
      notes.progress = ["done": 3, "total": 7, "label": "tests"]
      // At its home: with a package, a row away from home draws "./docs/" after the bar
      // (153922 gave every demo agent a package), and the bar test wants the bar alone.
      notes.cwd = nil
    }
    // MICA restarted since the user's last line: the next one sent carries the note.
    notes.nextContext =
      "[now: 2026-11-11 09:41:00+11:00 (Wed)]\n[restart: MICA restarted at 09:40, a new version]\n[cwd: $/docs]"
    harness.add(notes)
    let publish = DemoSession.agent(
        at: "scopes/fx-macroscope", title: "Publish hardening", stamp: "20261111-070000",
        history: [
          // A compaction early on: one quiet row, opening to its summary.
          .compaction(
            summary: "The user asked for the share listener to be **hardened**. Done so far: "
              + "the pairing token is checked first.",
            preTokens: 266_842, postTokens: 5_623),
          .user("Harden the share listener."),
          .assistant("Working through the endpoints."),
          // The harness's own line after a cut-off turn: its note alone, no empty row.
          .note(
            context: "[now: 2026-11-11 07:12:00+11:00 (Wed)]\n"
              + "[resumed: the turn was cut off at 07:10; the curl call's effect is unknown]\n[cwd: $/]"),
        ],
        state: "working", gate: nil)
    // Mid-turn thinking, for the Model Output sheet (ModelOutputUITests, item 094510).
    publish.thinking = "Checking the listener's token first."
    harness.add(publish)

    harness.add(
      .viewer(
        path: "docs/notes.md", microspace: "scopes/fx-isoscope",
        text: "# Notes\n\nThe demo's notes, **in Markdown**.\n\n- One\n- Two\n\n- [x] Done\n- [ ] To do\n"))
    // A file's view and the agent attached to the file (item 084222), which has a shell
    // open. A list link and a table link, in the file and in the reply: 043612's screenshots.
    harness.add(
      .viewer(
        path: "docs/plan.md", microspace: "scopes/fx-isoscope",
        text: "# Plan\n\n- Ship the file sessions\n- Read the [release notes](https://example.com/notes)\n\n"
          + "| Step | Where |\n| --- | --- |\n| Check | [the checklist](https://example.com/checklist) |\n"))
    let planning = DemoSession.attachedAgent(
      toFile: "docs/plan.md", microspace: "scopes/fx-isoscope", title: "Plan", stamp: "20261112-090000",
      history: [
        .user("Tidy the plan."),
        .assistant(
          "The plan is tidied.\n\n- It links the [design](https://example.com/design)\n\n"
            + "| Part | Where |\n| --- | --- |\n| Tests | [the test plan](https://example.com/tests) |\n"),
      ])
    planning.hasShell = true
    harness.add(planning)
    if scenario == .fileAgent {
      harness.add(
        DemoSession.attachedAgent(
          toFile: "README.md", microspace: "scopes/fx-isoscope", title: "Readme", stamp: "20261112-100000",
          history: [.user("Tidy the README."), .assistant("The README is tidied.")]))
    }
    if scenario == .marks {
      // The mail receiver (set below) with mail waiting, awake and starred: both envelopes,
      // the cup and the star after its name.
      let analysis = DemoSession.agent(
        at: "scopes/fx-isoscope", title: "coord-analysis", stamp: "20261112-110000",
        history: [.user("Analyse."), .assistant("Done.")])
      analysis.staysAwake = true
      analysis.starred = true
      analysis.mail = 2
      harness.add(analysis)
      for (title, stamp) in [("coord-code", "20261112-110100"), ("coord-design", "20261112-110200"),
        // Too long for one line: it wraps to two (120153).
        ("coordinator-of-the-code-review-and-analysis-work", "20261112-110300"),
      ] {
        harness.add(
          DemoSession.agent(
            at: "scopes/fx-isoscope", title: title, stamp: stamp,
            history: [.user("Work."), .assistant("Done.")]))
      }
    }
    // An editor opened on the Mac: the phone lists it greyed out, and doesn't open it.
    harness.add(.editor(path: "docs/design.md", microspace: "scopes/fx-isoscope"))
    harness.mail = [("scopes/fx-macroscope", "20261109-140000", 2)]
    // Reminders: a row under Rust port's row and one under Release notes'.
    harness.scheduled = [("tools/fx-microharness", scheduledPrompts())]
    harness.inactive = [
      DemoConversation(location: "scopes/fx-isoscope", stamp: "20261101-100000", short: "old-idea"),
      DemoConversation(
        location: "tools/fx-microharness", stamp: "20261105-120000", short: "sandbox-review",
        daysAgo: 1, activeElsewhere: true),
    ]
    // Mail recipients: nominated for a running session and an inactive conversation, and
    // one following the user's latest conversation.
    harness.recipients = [
      "scopes/fx-isoscope": ("20261111-090000", true),
      "tools/fx-microharness": ("20261105-120000", true),
      "scopes/fx-macroscope": ("20261111-070000", false),
    ]
    if scenario == .marks { harness.recipients["scopes/fx-isoscope"] = ("20261112-110000", true) }
    // Every harness serves the scratch rows (fx-macroharness 1.92.0), though only the scratch
    // window lists them: the phone leaves them out here.
    harness.scratchSpaces = [("\(DemoHarness.scratchRoot)/scratch-20261110-0930", "Tax receipts")]
    return harness
  }

  /// fx-research, on the MacBook Air too.
  private static func fxResearch() -> DemoHarness {
    let harness = DemoHarness(
      mac: air, host: "home-mac.local", port: 8802, root: "/Users/me/fx-research",
      token: "demo-research")
    harness.microspaces = [".", "papers"]
    harness.recipients = ["papers": ("20261111-060000", true)]
    // The microspace's one agent, under the microspace's own row; its busy shell is a row
    // under it (Active).
    let reading = DemoSession.agent(
      at: "papers", title: "Reading list", stamp: "20261111-060000",
      history: [
        .user("Sort the reading list."),
        // A call that showed its output (item 084235): a card under its line (ShownCardUITests).
        .tool("output-show", arguments: ["command": "cat reading-list.md"], callID: "toolu_reading_show"),
        .toolResult(
          "output-show", callID: "toolu_reading_show", ok: true, content: "exit code 0",
          show: [
            "format": "markdown", "base": "$/",
            "text": "## By topic\n\n- **Agents:** *Building effective agents*\n- **Sandboxes:** *Seatbelt profiles*\n",
          ]),
        .assistant("Sorted by topic."),
      ])
    reading.hasShell = true
    reading.shellBusy = true
    harness.add(reading)
    return harness
  }

  /// The scratch macrospace's own window, on the MacBook Air: the only one that lists scratch
  /// microspaces. Its harness lists the demo's one twice, as the real one does: walked (by
  /// its folder's name) and as a scratch row (absolute, with its title).
  private static func scratch() -> DemoHarness {
    let harness = DemoHarness(
      mac: air, host: "home-mac.local", port: 8803, root: DemoHarness.scratchRoot,
      token: "demo-scratch")
    harness.microspaces = ["scratch-20261110-0930"]
    harness.scratchSpaces = [("\(DemoHarness.scratchRoot)/scratch-20261110-0930", "Tax receipts")]
    return harness
  }

  /// fx-home, on the Mac mini.
  private static func fxHome() -> DemoHarness {
    let harness = DemoHarness(
      mac: mini, host: "home-mini.local", port: 8801, root: "/Users/me/fx-home",
      token: "demo-home")
    harness.microspaces = [".", "backups"]
    harness.add(
      .agent(
        at: "backups", title: "Backups", stamp: "20261111-050000",
        history: [.user("Check last night's backups."), .assistant("Checking them now.")],
        state: "working", gate: nil))
    // Mail and nothing asking: its switcher card opens the list at the mail.
    harness.mail = [("backups", "20261111-050000", 1)]
    return harness
  }

  /// A window shared just now at an address no demo window has: an empty macrospace,
  /// named after the host, taking the link's token (unless it's `refusedToken`).
  static func fresh(host: String, port: Int, token: String) -> DemoHarness {
    let name = host.split(separator: ".").first.map(String.init) ?? host
    let harness = DemoHarness(
      mac: DemoHarness.Mac(id: "demo-" + name, name: name), host: host, port: port,
      root: "/Users/me/" + name, token: token == refusedToken ? "not-" + token : token)
    harness.microspaces = ["."]
    return harness
  }
}
