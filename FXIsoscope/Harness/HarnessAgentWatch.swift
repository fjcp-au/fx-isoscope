import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Observation

/// The phone watching one agent session through its harness: one watcher among the
/// session's panels (the Mac's, another phone's). The transcript is MicroProtocol's own
/// `MicaTranscript`, fed the session's `event` lines exactly as the Mac's pane is fed
/// them, so replays (clear, or prepend for "show earlier"), live entries, refusals and
/// gates resolved by another watcher all behave as they do on the Mac.
///
/// Messages for a busy agent go on the harness's on-idle queue (fx-macroharness 0.9.0), which
/// every watcher sees: the summary's `queued` is shown here, a watcher's entry can be taken
/// back, and the harness sends each at the agent's next prompt.
///
/// `HarnessConnection` routes the session's traffic and summary here, and sends what this
/// returns.
@MainActor
@Observable
final class HarnessAgentWatch {
  let session: HarnessSessionID
  let transcript = MicaTranscript()
  /// The harness has answered the attach (or the start): the catch-up is on its way.
  private(set) var isAttached = false
  /// The session ended, for every watcher.
  private(set) var hasEnded = false
  /// It ended because MICA deleted its conversation: its screen goes back to the list.
  private(set) var conversationDeleted = false

  func conversationWasDeleted() {
    conversationDeleted = true
  }

  /// Where the agent is when its session id no longer names it (FXMacroscope relaunched:
  /// `HarnessConnection`'s new-client check found its conversation under no id, or under
  /// another id the screen is moving to). Nil while the id is its own.
  enum Away: Equatable {
    /// The Mac's resume queue may still bring it back: the screen says so and waits.
    case waiting
    /// The queue is done and it didn't come back.
    case notBack
  }
  /// Set while the session id names another session, or none: nothing attaches this watch
  /// or feeds it another session's summary, and its screen offers no Stop or Pause.
  private(set) var away: Away?

  /// The session id no longer names this agent: the transcript stays as it was, and the
  /// screen waits for the connection to find the agent again (`relocations`).
  func wentAway() {
    releaseReplay()
    isAttached = false
    isCatchingUp = false
    isBehind = false
    attachments += 1
    if away == nil { log("waiting for the agent to come back") }
    away = .waiting
  }

  /// The Mac's resume queue finished without bringing the agent back.
  func notBack() {
    guard away == .waiting else { return }
    log("the agent didn't come back")
    away = .notBack
  }
  /// How it ended, once `session-ended` has said (nil before, and after only a
  /// `session-ending`).
  private(set) var exit: HarnessExit?
  /// Why the phone couldn't watch it (the attach was refused), for the screen.
  private(set) var problem: String?
  /// The lines waiting for the agent's next prompts, in the order they'll go (the summary's
  /// `queued`); empty once the session has ended, since its queue goes unsent.
  private(set) var queued: [HarnessQueuedLine] = []
  /// The entries being taken back, until the harness answers.
  private(set) var withdrawing: Set<String> = []
  /// A line taken back off the queue, for the composer's field: only once the harness has
  /// confirmed it (`unqueued`), so it can't end up both sent and in the field. A fresh
  /// value each time.
  private(set) var recalled: Recalled?

  struct Recalled: Equatable {
    let id: Int
    let text: String
  }

  /// The last returned text and recalled line a composer has taken (`takeReturned`,
  /// `takeRecalled`). The watch outlives its screen (kept sessions), so a screen coming
  /// back sees the old values again: each goes into a field only once.
  @ObservationIgnored private var takenReturned = 0
  @ObservationIgnored private var takenRecalled = 0

  // MARK: A folder session's shells

  /// Its open shells, in order, from the summary (nil: not a folder session, or its
  /// harness runs `--no-shells`). Each one's screen (`HarnessShellScreen`) shares this watch.
  private(set) var shells: [HarnessShell]?
  /// One terminal model per shell, fed the shell's frames.
  private(set) var shellTerminals: [String: HarnessTerminalWatch] = [:]

  /// A folder session has shells: each is a row under the agent in the tree.
  var isFolderSession: Bool { shells != nil }

  /// The terminal model of shell `name`, if it is open.
  func terminal(_ name: String) -> HarnessTerminalWatch? { shellTerminals[name] }

  /// A transcript row's link to a command (its screen then opens shell `run.shell`'s): the
  /// shell's terminal is asked to scroll to the command and flash its lines, as soon as a
  /// host shows it. A command that has scrolled out of the shell's scrollback (or one from
  /// an earlier start) still opens its shell, with no scroll.
  func showCommand(_ run: ShellRun) {
    shellTerminals[run.shell]?.reveal(run.id)
  }

  private func makeTerminal(_ name: String) -> HarnessTerminalWatch {
    let watch = HarnessTerminalWatch(session: session, shell: name) { [weak self] payload, refused in
      self?.sendInput(payload, refused)
    }
    watch.attached()
    return watch
  }

  private func updateShells(_ new: [HarnessShell]?) {
    if new != shells { shells = new }
    guard let new else {
      shellTerminals = [:]
      return
    }
    for shell in new {
      let terminal = shellTerminals[shell.name] ?? makeTerminal(shell.name)
      if shellTerminals[shell.name] == nil { shellTerminals[shell.name] = terminal }
      if terminal.busy != shell.busy { terminal.busy = shell.busy }
    }
    for name in shellTerminals.keys where !new.contains(where: { $0.name == name }) {
      shellTerminals[name] = nil
    }
  }

  /// The text the harness refused (`transcript.returnedText`), once: nil if a composer
  /// has taken it already.
  func takeReturned() -> String? {
    guard let returned = transcript.returnedText, returned.id > takenReturned else { return nil }
    takenReturned = returned.id
    return returned.text
  }

  /// The line taken back off the queue (`recalled`), once: nil if a composer has taken it
  /// already.
  func takeRecalled() -> String? {
    guard let recalled, recalled.id > takenRecalled else { return nil }
    takenRecalled = recalled.id
    return recalled.text
  }

  /// Sends one MicroProtocol inbound line as the session's `input`; the closure it's given
  /// hears the harness's refusal, if it refuses it.
  typealias SendInput = (_ payload: String, _ refused: @escaping @Sendable (String) -> Void) -> Void
  @ObservationIgnored private let sendInput: SendInput
  /// The harness's typed calls about the session (`queue`, `unqueue`, `pause`), each
  /// waiting for its answer; the refusal comes back as a `HarnessCallFailure`.
  @ObservationIgnored private let calls: HarnessSessionCalls
  /// Answers the approval `ask` names with `decide` (fx-macroharness 1.8.0): the harness's
  /// refusal in words, nil when it took it. Nil closure: no way to (a demo, a test).
  typealias DecideByAsk = @Sendable (_ ask: String, _ decision: ApprovalDecision) async -> String?
  @ObservationIgnored private let decideByAsk: DecideByAsk?
  /// Answers the approval `ask` names with one of its choices (`decide` with `choice`,
  /// fx-macroharness 1.141.0): the harness's refusal in words, nil when it took it. Used only
  /// where `decidesChoiceInHarness(ask:)`. Nil closure: no way to (a demo, a test).
  typealias DecideChoice = @Sendable (_ ask: String, _ choice: String) async -> String?
  @ObservationIgnored private let decideChoice: DecideChoice?
  /// The ask of the open approval whose choices the harness knows: the latest summary's
  /// `pending` carried `choices` for it. Nil when none does.
  @ObservationIgnored private(set) var choiceAsk: String?
  /// The open `shell` gate has been interrupted already.
  @ObservationIgnored private var declinedShell = false
  /// A whole replay (a first open's, a resume's or a reconnect's catch-up), held from its
  /// `history-begin` until it ends and then applied at once, in one main-actor turn: over a
  /// drawn transcript, applying it line by line would blank the screen until
  /// `history-done` (`MicaTranscript` clears at `history-begin`); on a first open, it would
  /// redraw the screen line by line (045059). Nil when none is held.
  @ObservationIgnored private var heldReplay: [HarnessMessage]?

  // MARK: Hearing from it

  /// When the phone last heard from the session (any line), attached to it, or asked again:
  /// "Connecting…" gives way to "no response" once this is `WorkLine.patience` old.
  @ObservationIgnored private(set) var lastHeard = Date()
  /// The clock `lastHeard` and the log's intervals are timed by; tests set their own.
  @ObservationIgnored var clock: () -> Date = { Date() }
  /// Where the watch's times go (`ConnectionLog`); its connection names the window too.
  @ObservationIgnored var log: (String) -> Void
  /// When the latest attach was asked for, and when the replay being held began: the log
  /// says how long each took.
  @ObservationIgnored private var attachAskedAt: Date?
  @ObservationIgnored private var replayBegunAt: Date?
  /// An approval or question is on show and the log has said so.
  @ObservationIgnored private var gateLogged = false

  init(
    session: HarnessSessionID, calls: HarnessSessionCalls = .none,
    decideByAsk: DecideByAsk? = nil, decideChoice: DecideChoice? = nil,
    sendInput: @escaping SendInput
  ) {
    self.session = session
    self.decideByAsk = decideByAsk
    self.decideChoice = decideChoice
    self.sendInput = sendInput
    self.calls = calls
    log = { line in ConnectionLog.record("\(session) \(line)") }
    transcript.started()
  }

  /// The phone has asked the harness to attach it (again).
  func attachAsked() {
    let now = clock()
    attachAskedAt = now
    lastHeard = now
    log("attach asked")
  }

  /// The user asked again ("Retry" under "no response"): the clock starts over.
  func heardNothingYet() {
    lastHeard = clock()
  }

  /// ` in 1.27 s`, the time since `start`; empty when there's no start.
  private func since(_ start: Date?) -> String {
    start.map { " in " + ConnectionLog.seconds(clock().timeIntervalSince($0)) } ?? ""
  }

  /// `, 1.27 s after the attach`; empty when no attach was asked for, or when it was over a
  /// minute ago (a gate on a long-attached agent isn't about the attach).
  private var afterAttach: String {
    guard let start = attachAskedAt else { return "" }
    let gap = clock().timeIntervalSince(start)
    return gap < 60 ? ", " + ConnectionLog.seconds(gap) + " after the attach" : ""
  }

  /// Logs an approval or question when it first shows, and resets when it's gone.
  private func noteGate() {
    let asking: String? =
      switch transcript.gate {
      case .approve?: "approval"
      case .reply?: "question"
      default: nil
      }
    if let asking, !gateLogged {
      gateLogged = true
      log("\(asking) shown\(afterAttach)")
    } else if asking == nil {
      gateLogged = false
    }
  }

  // MARK: Harness → phone

  /// One of the session's lines: an event (a MicroProtocol line), a diagnostic, or a gate
  /// another watcher answered. A whole replay is held until it ends (`heldReplay`), and the
  /// screen says "Catching up" meanwhile, a first open's included (045059's isos-1). A
  /// second whole replay begun inside a held one replaces it: the old one's MICA lines are
  /// dropped unshown (the new one brings them again), its shells' frames kept in order (the
  /// harness won't send those again), and the new one is held to its own end (104248, cause 2).
  func receive(_ message: HarnessMessage) {
    lastHeard = clock()
    if let held = heldReplay, Self.beginsWholeReplay(message) {
      let frames = held.filter(Self.isShellFrame)
      log("catch-up begun again (\(held.count - frames.count) lines dropped, \(frames.count) shell frames kept)")
      hold(message, carrying: frames)
      return
    }
    if var held = heldReplay {
      held.append(message)
      guard Self.endsReplay(message) else {
        heldReplay = held
        return  // nothing applied: no gate to look at
      }
      heldReplay = nil
      applyWhole(held)  // one main-actor turn: one redraw, never blank
      isCatchingUp = false
      log("caught up\(since(replayBegunAt)) (\(held.count) lines)")
    } else if Self.beginsWholeReplay(message) {
      log("catch-up begun\(afterAttach)")
      hold(message)
      return
    } else {
      apply(message)
    }
    // Once per line or replay applied, not per line of a replay.
    declineShellGate()
    noteGate()
  }

  /// Holds the whole replay `begin` begins, in place of any held before it, with `frames`
  /// (shell frames kept from the one it replaces) after its begin.
  private func hold(_ begin: HarnessMessage, carrying frames: [HarnessMessage] = []) {
    replayBegunAt = clock()
    heldReplay = [begin] + frames
    if !isCatchingUp { isCatchingUp = true }
    isBehind = false  // it's on its way
    letGoIfQuiet()
  }

  /// Whether the transcript on show is from before a gap: the phone lost its attachment
  /// (a new client after a long time away, so a notification's tap opens on what was
  /// shown last), or a replay is held. Until its whole replay is in, what MICA is waiting
  /// for may be long gone or not there yet, so the screen says so and holds its controls
  /// (13 Nov: a tap showed "a few messages back in time", with no approval).
  /// Cleared when a whole replay is in, `catchUpPatience` after attaching with none
  /// begun (the screen then says it's behind, `isBehind`), or `replayPatience` into a begun replay gone quiet, so a catch-up that never
  /// comes (or never ends) doesn't hold the screen.
  private(set) var isCatchingUp = false
  /// The catch-up didn't begin within `catchUpPatience` of attaching: the controls work
  /// again, but the transcript on show is still from before the gap, so the screen says
  /// "Not caught up with the Mac." with a Retry (104248, cause 1, arch's option A). Cleared
  /// when a whole replay begins, the attachment is lost (a Retry), or the agent ends, goes
  /// away or can't be watched.
  private(set) var isBehind = false
  /// How long after attaching a catch-up may take to begin; tests shorten it.
  @ObservationIgnored var catchUpPatience: Duration = .seconds(15)
  /// Bumped at each attach and loss, so only the latest attach's patience runs out.
  @ObservationIgnored private var attachments = 0
  /// How long a begun replay may go quiet (no line at all) before the screen lets go of
  /// "Catching up" (the work line's patience); tests shorten it. The hold stays, so the
  /// replay still draws whole if it ends.
  @ObservationIgnored var replayPatience: TimeInterval = WorkLine.patience
  /// Bumped at each replay begun, so only the latest replay's patience runs out.
  @ObservationIgnored private var replays = 0

  /// Clears `isCatchingUp` once the replay just begun has heard nothing for
  /// `replayPatience`, so a replay that stalls doesn't hold the screen (review 20261129075339).
  private func letGoIfQuiet() {
    replays += 1
    let replay = replays
    Task { [weak self] in
      var wait = self?.replayPatience ?? 0
      while true {
        try? await Task.sleep(for: .seconds(wait))
        guard let self, self.replays == replay, self.heldReplay != nil, self.isCatchingUp
        else { return }
        let quiet = self.clock().timeIntervalSince(self.lastHeard)
        guard quiet < self.replayPatience else {
          self.isCatchingUp = false
          self.log("catch-up went quiet\(self.since(self.replayBegunAt))")
          return
        }
        wait = self.replayPatience - quiet
      }
    }
  }

  /// A `history-begin` that replaces what's shown: any reason but `more` (older entries,
  /// prepended) and `start` (a fresh process's, which doesn't clear).
  private static func beginsWholeReplay(_ message: HarnessMessage) -> Bool {
    guard case .event(_, let payload) = message,
      case .historyBegin(_, let reason, _)? = MicaMessage(line: payload)
    else { return false }
    return reason.isWhole && reason != .start
  }

  /// The line that ends a replay, as `MicaTranscript` sees it: its `history-done`, or any
  /// line that isn't one of its `history` lines.
  private static func endsReplay(_ message: HarnessMessage) -> Bool {
    guard case .event(_, let payload) = message else { return true }
    if isShellFrame(message) { return false }  // not MICA's line
    switch MicaMessage(line: payload) {
    case .history?: return false
    default: return true
    }
  }

  /// A shell's frame (`shell-output`, `shell-size`, ...), held with a replay but not part of it.
  private static func isShellFrame(_ message: HarnessMessage) -> Bool {
    guard case .event(_, let payload) = message else { return false }
    return SessionFrame(payload: payload).isShellFrame
  }

  /// Applies whatever replay is held, as far as it got (the session ended, or the watch
  /// lost its attachment, mid-replay).
  private func releaseReplay() {
    guard let held = heldReplay else { return }
    heldReplay = nil
    applyWhole(held)
    declineShellGate()
    noteGate()
  }

  /// Applies a held replay's lines. A whole replay redraws the transcript, so a shell gate
  /// at its end is a new one to decline, even if one was declined before it (live, its lines
  /// in between would have reset `declinedShell`).
  private func applyWhole(_ held: [HarnessMessage]) {
    declinedShell = false
    for line in held { apply(line) }
  }

  private func apply(_ message: HarnessMessage) {
    switch message {
    case .event(_, let payload):
      switch SessionFrame(payload: payload) {
      case .shell(let event):
        // The shell's own frame goes to its terminal.
        if shellTerminals[event.shell] == nil, shells != nil {
          shellTerminals[event.shell] = makeTerminal(event.shell)
        }
        shellTerminals[event.shell]?.receive(event)
        // A command's row leads to its shell (its line's `goToShell` action).
        transcript.apply(shell: event)
      case .shellSkipped:
        break  // a newer frame: skipped
      case .mica, .viewer, .editor:
        // A session with no viewer has no view frames; one that has sends them to its
        // document first (`HarnessViewerWatch.receive`).
        let line = MicaMessage(line: payload)
        transcript.apply(line.map(MicaOutput.message) ?? .stray(payload))
      }
    case .diagnostic(_, let text):
      transcript.apply(.diagnostic(text))
    case .gateResolved(_, let gate):
      transcript.gateResolved(gate)
    default:
      break
    }
  }

  func attached() {
    isAttached = true
    problem = nil
    lastHeard = clock()
    log("attached\(since(attachAskedAt))")
    guard isCatchingUp else { return }
    attachments += 1
    let attachment = attachments
    let patience = catchUpPatience
    Task { [weak self] in
      try? await Task.sleep(for: patience)
      // Only while still waiting: a replay held, or one already in, isn't late.
      guard let self, self.attachments == attachment, self.isCatchingUp, self.heldReplay == nil
      else { return }
      self.isCatchingUp = false
      self.isBehind = true
      self.log("catch-up not begun\(self.since(self.attachAskedAt)): shown as behind")
    }
  }

  /// The harness no longer counts the phone among its watchers (a new client after a
  /// long drop): it keeps its transcript, which is stale until it attaches again and its
  /// catch-up is in.
  /// `connectionDropped` is false for a Retry (`reattach`): the connection is up and a
  /// send's POST is still running, so its chip is not "not sent".
  func lostAttachment(connectionDropped: Bool = true) {
    releaseReplay()
    if isAttached { log("attachment lost") }
    isAttached = false
    if connectionDropped {
      transcript.queuedSendsConnectionLost()
      settlesQueuedSends = true
    }
    attachments += 1
    isCatchingUp = !transcript.entries.isEmpty
    isBehind = false
  }

  /// The harness wouldn't attach the phone (the session has gone, say).
  func attachFailed(_ message: String) {
    releaseReplay()
    isCatchingUp = false
    isBehind = false
    problem = message
    log("attach refused\(since(attachAskedAt)): \(message)")
    transcript.note("Couldn't watch this agent: \(message).")
  }

  /// The session has ended; `exit` says how (nil from `session-ending`). The transcript
  /// takes only the first call, as `session-ending` comes before `session-ended`; a later
  /// `exit` is still kept, for the header.
  func ended(_ exit: HarnessExit?) {
    if let exit { self.exit = exit }
    guard !hasEnded else { return }
    releaseReplay()
    isCatchingUp = false
    isBehind = false
    hasEnded = true
    transcript.apply(.exited(exit?.code))
    transcript.clearQueue()
    queued = []
    harnessPausing = false
  }

  /// The session's summary changed: its queue may have, and whether a pause goes.
  func summaryChanged(_ summary: HarnessSessionSummary?) {
    guard !hasEnded else { return }
    updateShells(summary?.shells)
    // Each assigned only on a change: an equal summary (a `list` reply's, 045059's isos-4)
    // redraws nothing.
    let queued = summary?.queued ?? []
    if queued != self.queued { self.queued = queued }
    if settlesQueuedSends {
      settlesQueuedSends = false
      // Mail's entries are not a client's: a send matches only a client's.
      transcript.queuedSendsReconnected(
        queueTexts: queued.filter { $0.source != "mail" }.map(\.text),
        fieldIsEmpty: composerIsEmpty)
    }
    transcript.queuedSendsSummary()
    let pausing = summary?.pausing ?? false
    if pausing != harnessPausing { harnessPausing = pausing }
    choiceAsk = summary?.pending.flatMap { $0.choices == nil ? nil : $0.ask }  // not observed
  }

  /// Whether a choice for the approval `ask` goes to the harness (`decide` with `choice`):
  /// only when the harness has shown it knows choices for that ask (its summary's `pending`
  /// carried them). An older harness ignores `choice` and takes a plain approve, which would
  /// turn Cancel or Compact first into Send (macs/reviewer-2's F1), so otherwise the choice
  /// goes as input, which MICA reads as the choice.
  func decidesChoiceInHarness(ask: String) -> Bool { choiceAsk == ask }

  /// A `$` or `$$` line's `shell` gate reaches only the watcher who submitted the line,
  /// and that watcher runs it. The phone has no shell, so it interrupts the gate (anyone
  /// may) and says why. The composer refuses `$` lines first, so this is the fallback.
  private func declineShellGate() {
    guard case .shell = transcript.gate else {
      declinedShell = false
      return
    }
    guard !declinedShell else { return }  // once per gate: it stays open until resolved
    declinedShell = true
    transcript.note(Self.noShellNote)
    send(.interrupt)
  }

  static let noShellNote = "FXIsoscope can't run $ lines: run them on the Mac."

  // MARK: Phone → harness

  /// Whether `text` is a `$` or `$$` line, which the phone can't run.
  static func isShellLine(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("$")
  }

  /// Sends a message at the prompt, or an answer to a question; with neither open (MICA
  /// is busy), queues the message for its next prompt. False for a `$` line, an empty
  /// one, while an approval or a shell gate is open, or once the session has ended.
  ///
  /// `editorContext` (the file the phone's editor has open: the composer's chip) rides along
  /// as the transcript decides: on a message at the prompt, or on a queued one, never on a
  /// slash command, an answer or an empty line.
  ///
  /// A queued message is added to the last queued one (`appendTarget`) unless `asNew`, or
  /// there is none to add to; the harness says which entry it reached, and the summary
  /// shows the merged text.
  @discardableResult
  func submit(_ text: String, editorContext: EditorContext? = nil, asNew: Bool = false) -> Bool {
    guard !Self.isShellLine(text) else { return false }
    switch transcript.gate {
    case .prompt, .reply:
      guard let input = transcript.submit(text, editorContext: editorContext) else { return false }
      send(input)
      return true
    case .approve, .shell:
      return false
    case nil:
      guard !hasEnded, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return false
      }
      let appends = !asNew && appendTarget != nil
      // The chip shows at once (175627), before the harness answers.
      let send = transcript.addQueuedSend(
        text: text, appendTarget: appends ? appendTarget?.id : nil)
      queue(text, send: send, editorContext: editorContext, append: appends)
      return true
    }
  }

  /// The queued entry a message sent now would be added to: the last one a watcher queued,
  /// not a `$` line (scki's `QueuedEntries.lastAppendable`); nil while the agent is at a
  /// prompt (a message goes at once), or once the session has ended.
  var appendTarget: HarnessQueuedLine? {
    guard !hasEnded, transcript.gate == nil else { return nil }
    return QueuedEntries.lastAppendable(queued)
  }

  /// The context as JSON text, as `queue` carries it.
  static func contextText(_ context: EditorContext?) -> String? {
    guard let context,
      let data = try? JSONSerialization.data(withJSONObject: context.object, options: [.sortedKeys])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Puts `text` on the harness's queue for the agent's next prompt (sent at once if the
  /// prompt has opened meanwhile). Only a refused `queue` comes back to the composer.
  private func queue(
    _ text: String, send: Int? = nil, editorContext: EditorContext? = nil, append: Bool = false
  ) {
    let session = session
    let calls = calls
    let context = Self.contextText(
      transcript.queuedLineFields(text, editorContext: editorContext, shell: nil).editorContext)
    let sentAt = clock()
    let slow = queuedSlowAfter
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(slow))
      self?.transcript.tickQueuedSends(slowAfter: slow)
    }
    Task {
      let result = await calls.queueLine(session, text, context, append)
      let ms = Int(clock().timeIntervalSince(sentAt) * 1000)
      switch result {
      case .success(let id):
        // The chip stays until the first summary after this reply (`summaryChanged`).
        if let send { transcript.queuedSendReplied(send, queuedID: id) }
        // The reply (this POST's response) and the summary (the stream) are two connections,
        // so the summary may have come first: it already lists the line, or the agent took
        // it at once and its echo is in. Either way no summary is still due to drop the chip.
        if send != nil, queued.contains(where: { $0.id == id }) || echoed(text, since: sentAt) {
          transcript.queuedSendsSummary()
        }
        log("composer queue: id=\(id) reply_ms=\(ms) outcome=queued")
      case .failure(let failure):
        if let send {
          transcript.refusedQueuedSend(send, message: failure.message)
        } else {
          transcript.refused(.line(text), message: failure.message)
        }
        log("composer queue: reply_ms=\(ms) outcome=refused")
      }
    }
  }

  /// Whether the transcript holds the harness's echo of `text` from `since` on (the agent
  /// took the line at once).
  private func echoed(_ text: String, since: Date) -> Bool {
    let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return transcript.entries.contains { entry in
      guard let at = entry.at, at >= since else { return false }
      switch entry.content {
      case .submission(let echo), .harnessLine(let echo, _):
        return echo.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
      default: return false
      }
    }
  }

  /// Seconds with no reply before a send's chip says "sending (slow)"; it keeps waiting.
  @ObservationIgnored var queuedSlowAfter: TimeInterval = 5

  /// Whether the composer's field is empty: a reconnect puts a send that never arrived back
  /// in it only then. The screen sets it.
  @ObservationIgnored var composerIsEmpty = true

  /// A reconnect is in: the next summary settles the sends that were `notSent`.
  @ObservationIgnored private var settlesQueuedSends = false

  /// A click on a "not sent" chip: its text goes back in the field.
  func putBackQueuedSend(_ id: Int) { transcript.putBackQueuedSend(id) }

  /// Takes a watcher's entry back off the queue, unsent; once the harness confirms, its text
  /// comes back as `recalled`. Mail's entries can't be taken back.
  func unqueue(_ entry: HarnessQueuedLine) {
    guard entry.isWithdrawable, !hasEnded, withdrawing.insert(entry.id).inserted else { return }
    let session = session
    let calls = calls
    Task {
      let result = await calls.unqueue(session, entry.id)
      withdrawing.remove(entry.id)
      switch result {
      case .success:
        queued.removeAll { $0.id == entry.id }  // before the summary says so
        recalled = Recalled(id: (recalled?.id ?? 0) + 1, text: entry.text)
      case .failure(let failure):
        transcript.note("Couldn't take that back: \(failure.message).")
      }
    }
  }

  /// Whether another client (the Mac, say) queued the entry, as `me` (this phone's client
  /// id) sees it. Mail's entries have no client.
  static func isAnotherClients(_ entry: HarnessQueuedLine, me: Int?) -> Bool {
    guard let client = entry.client else { return false }
    return client != me
  }

  // MARK: Pause

  /// The harness owns pausing (fx-macroharness 1.5.0, "Pausing"): one `pause` request, and
  /// the harness sends MICA's blank Enters until it's away, the same for every client.
  /// Whether its pause is going, from the summary's `pausing`.
  private(set) var harnessPausing = false
  /// This phone's `pause` is unanswered.
  private(set) var pauseAsked = false

  /// A pause is going: asked and unanswered, or the harness says so. A `pausing` reply
  /// alone ends the asking, since a pause shorter than the summary's coalescing may never
  /// show `pausing`.
  var isPausing: Bool { pauseAsked || harnessPausing }

  /// Can be put to sleep (paused, on the wire), as the harness's rule: MICA idle at its
  /// prompt with nothing queued (here or on the harness's queue) and no pause going; so not
  /// asleep already, not mid-turn,
  /// not at an approval or a question. The harness checks again, and may refuse.
  var canPause: Bool {
    guard !hasEnded, away == nil, !isPausing, case .prompt? = transcript.gate else { return false }
    return transcript.activity == .idle && transcript.queuedMessages.isEmpty && queued.isEmpty
  }

  /// Asks the harness to pause the session; false when it isn't idle at its prompt. A
  /// refusal's reason goes in the transcript.
  @discardableResult
  func pause() -> Bool {
    guard canPause else { return false }
    pauseAsked = true
    // A MICA that names `pause` takes it at its prompt as one input (fx-microprotocol
    // 1.109.0, `docs/pause.md`): it goes away as a blank Enter past the threshold would,
    // with no stream of Enters from the harness. Others have the harness's own pause.
    if transcript.acceptsPause {
      send(.pause)
      // An accepted input gets no reply: the control is held a moment against a double tap.
      Task {
        try? await Task.sleep(for: .seconds(2))
        pauseAsked = false
      }
      return true
    }
    let session = session
    let calls = calls
    Task {
      let result = await calls.pause(session)
      pauseAsked = false
      if let refusal = Self.pauseRefusal(result) { transcript.note("Couldn't put it to sleep: \(refusal).") }
    }
    return true
  }

  /// Why the harness didn't pause it, from its answer to `pause`; nil when it did.
  nonisolated static func pauseRefusal(_ result: Result<Void, HarnessCallFailure>) -> String? {
    if case .failure(let failure) = result { failure.message } else { nil }
  }

  /// Answers the open approval: `y`, `5`, `r` or `n`, with an optional comment. A plain yes,
  /// no, five-minute pass or read pass goes by the gate's `ask` id when the harness stamped
  /// one (so it can only answer *this* approval, not a newer one that has since replaced
  /// it; the five-minute pass since 1.139.0, fx-macroharness 1.128.0's `five-minutes`); a
  /// comment has no `decide` form, so it, and an approval with no id, go today's way: the
  /// raw answer as input. `r` is the Chrome read pass: only an approval that offered it
  /// (`read_pass_host`) takes it; `5` only one that offers the five-minute pass (no read
  /// pass, not a `chrome-*` call); any other is refused here, never sent. A harness's
  /// refusal (an older one's "unknown variant" included) is said in its words, as "Not
  /// sent", never taken as a deny.
  @discardableResult
  func decide(_ answer: String, comment: String = "") -> Bool {
    let plain = comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if answer == "r", transcript.approvalOffer?.offersReadPass != true { return false }
    if answer == "5", case .approve(let command, _)? = transcript.gate,
      !(transcript.approvalOffer ?? ApprovalOffer()).offersFiveMinutes(command: command)
    {
      return false
    }
    // A gate's choice id (`MicaTranscript.gateChoices`: `send`, `compact`, ...) goes by
    // `decide` with `choice` where the harness knows the gate's choices, else as raw input
    // below; `y`, `n`, `r` and `5` are reserved here, so a choice of one of those ids would
    // be routed as that answer instead.
    let byAsk: ApprovalDecision? =
      switch answer {
      case "y": .approve
      case "n": .deny
      case "r": .readPass
      case "5": .fiveMinutes
      default: nil
      }
    // A gate with choices takes only its choices: a plain yes would be taken as its default
    // (Send, a costly re-read), so `y`, `n`, `r` and `5` are refused here, never sent.
    if byAsk != nil, transcript.gateChoices != nil { return false }
    if plain, let decision = byAsk, case .approve = transcript.gate,
      let ask = transcript.gateAsk, let decideByAsk,
      let input = transcript.decide(answer, comment: comment)
    {
      let agent = session
      AppLog.push.info(
        AppLog.approvalAction(source: "card", verdict: decision.rawValue, ask: ask, agent: agent))
      Task {
        let refusal = await decideByAsk(ask, decision)
        AppLog.push.info(
          AppLog.approvalOutcome(ask: ask, verdict: decision.rawValue, refusal: refusal))
        if let refusal {
          transcript.refused(input, message: refusal)
        }
      }
      return true
    }
    if plain, byAsk == nil, let ask = transcript.gateAsk, decidesChoiceInHarness(ask: ask),
      transcript.gateChoices?.items.contains(where: { $0.id == answer }) == true,
      let decideChoice, let input = transcript.decide(answer, comment: comment)
    {
      AppLog.push.info(
        AppLog.approvalAction(source: "card", verdict: answer, ask: ask, agent: session))
      Task {
        let refusal = await decideChoice(ask, answer)
        AppLog.push.info(AppLog.approvalOutcome(ask: ask, verdict: answer, refusal: refusal))
        if let refusal {
          transcript.refused(input, message: refusal)
        }
      }
      return true
    }
    let rawAsk = transcript.gateAsk
    guard let input = transcript.decide(answer, comment: comment) else { return false }
    // A comment, or a gate with no ask id (an older harness): raw input, no refusal to report.
    AppLog.push.info(
      AppLog.approvalAction(source: "card", verdict: answer, ask: rawAsk, agent: session))
    send(input)
    return true
  }

  /// Stops the turn, or withdraws from an open approval or question.
  @discardableResult
  func interrupt() -> Bool {
    guard let input = transcript.interrupt() else { return false }
    send(input)
    return true
  }

  /// Asks MICA for the entries before the oldest one shown ("show earlier").
  @discardableResult
  func loadEarlier() -> Bool {
    guard let input = transcript.requestEarlier() else { return false }
    send(input)
    return true
  }

  /// Takes the next step of a reveal of `reveal`'s call ("Show in Transcript"): asks MICA for an
  /// earlier page when the step says so. Waits while nothing is attached yet, as a session
  /// that hasn't started reads as unreachable (`CallReveal.next(in:)`).
  func step(_ reveal: inout CallReveal) -> CallReveal.Step {
    guard isAttached else { return .wait }
    let step = reveal.next(in: transcript)
    if case .loadEarlier(let input) = step { send(input) }
    return step
  }

  /// Sends one input. A message that lost the race to the prompt (another watcher answered
  /// it, or it closed meanwhile) goes on the queue instead of being dropped. Its row, drawn
  /// when it was sent, goes (`withdrawSentLine`, item 102447): the queued chip shows it
  /// meanwhile, and the queue's echo draws a fresh row where it really happened, with or
  /// without an `origin`. A queue that refuses it too says "Not sent" (`refused`).
  private func send(_ input: MicaInput) {
    sendInput(input.wireLine) { [weak self] message in
      Task { @MainActor in
        guard let self else { return }
        if case .line(let text, let context, _) = input, !text.isEmpty, !self.hasEnded {
          self.transcript.withdrawSentLine(input)
          self.queue(text, editorContext: context)
        } else {
          self.transcript.refused(input, message: message)
        }
      }
    }
  }
}
