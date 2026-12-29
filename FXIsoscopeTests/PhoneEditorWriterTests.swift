import EditorCore
import Foundation
import MacroHarness
import MacsSharedCore
import MicroProtocol
import Testing
import UIKit

@testable import FXIsoscope

/// The phone as an editor's writer (phone editor step 6): the status it shows (never a
/// "Saved" it can't know), Take Over and the Mac taking the role back, a lost edit, the
/// merge question, the invisible characters, auto-indent, and the editor chip on a message
/// (the focus the editor leaves behind, and when a message carries it).
@MainActor
struct PhoneEditorWriterTests {
  // MARK: A document, as the controller drives it

  private final class Probe {
    var sent: [EditorInput] = []
  }

  private func take(_ document: EditorDocument, _ json: String) throws {
    document.take(try #require(EditorEvent(line: json)))
  }

  private static let text = "# Notes\n  indented\n"

  /// An editor the Mac writes (the phone a reader), at revision 1, saved.
  private func readerDocument() throws -> (EditorDocument, Probe) {
    let document = EditorDocument(prefix: "t")
    let probe = Probe()
    document.send = { probe.sent.append($0) }
    let lines = [
      #"{"type":"editor-state","state":"ok","rev":1,"saved_rev":1}"#,
      #"{"type":"editor-role","role":"reader"}"#,
      ##"{"type":"editor-content","rev":1,"path":"docs/notes.md","media_type":"text/markdown","length":19,"size":19,"sha256":"aa","modified":"2026-11-12T23:40:00+11:00","chunk":0,"chunks":1,"data":"# Notes\n  indented\n"}"##,
    ]
    for line in lines { try take(document, line) }
    return (document, probe)
  }

  private func writerDocument() throws -> (EditorDocument, Probe) {
    let (document, probe) = try readerDocument()
    document.takeOver()
    try take(document, #"{"type":"editor-role","role":"writer"}"#)
    return (document, probe)
  }

  // MARK: Take Over and handing back

  @Test func aReaderCantEditUntilItTakesOver() throws {
    let (document, probe) = try readerDocument()
    #expect(!document.isWriter)
    #expect(!document.canEdit)
    document.takeOver()
    guard case .takeOver = probe.sent.last else {
      Issue.record("Take Over sent nothing: \(probe.sent)")
      return
    }
    #expect(!document.canEdit, "the role is the Mac's to give")
    try take(document, #"{"type":"editor-role","role":"writer"}"#)
    #expect(document.isWriter)
    #expect(document.canEdit)
  }

  @Test func theMacTakingOverMakesTheWriterAReaderAgain() throws {
    let (document, _) = try writerDocument()
    #expect(document.canEdit)
    try take(document, #"{"type":"editor-role","role":"reader"}"#)
    #expect(!document.isWriter)
    #expect(!document.canEdit)
    #expect(document.text == Self.text, "the text stays")
  }

  // MARK: Resuming within the watcher grace

  @Test func aResumedStreamSendsTheStepsStillWaiting() throws {
    let sent = Locked<[String]>([])
    let watch = HarnessEditorWatch(session: "e1") { payload, _ in
      sent.withLock { $0.append(payload) }
    }
    watch.startedHere = true  // the text comes unasked
    watch.attached()
    let lines = [
      #"{"type":"editor-state","state":"ok","rev":1,"saved_rev":1}"#,
      #"{"type":"editor-role","role":"writer"}"#,
      ##"{"type":"editor-content","rev":1,"path":"docs/notes.md","media_type":"text/markdown","length":19,"size":19,"sha256":"aa","modified":"2026-11-12T23:40:00+11:00","chunk":0,"chunks":1,"data":"# Notes\n  indented\n"}"##,
    ]
    for line in lines {
      watch.receive(.event(session: "e1", payload: line))
    }
    #expect(watch.document.edit([EditorChange(from: 8, to: 8, text: "x")]))
    let before = sent.current.count
    watch.attached()  // the stream came back within the grace: still the writer
    #expect(watch.document.isWriter)
    let resent = sent.current.dropFirst(before)
    #expect(resent.count == 1)
    #expect(resent.first?.contains("editor-edit") == true, "the unconfirmed step goes again")
  }

  // MARK: The status

  @Test func theStatusIsTheDocumentsWhileTheConnectionIsUp() throws {
    let (document, _) = try writerDocument()
    #expect(document.edit([EditorChange(from: 8, to: 8, text: "x")]))
    #expect(PhoneEditorStatus.text(document, online: true) == EditorPresentation.status(document))
  }

  @Test func stepsWaitingOnADeadLinkAreNotSaved() throws {
    let (document, _) = try writerDocument()
    #expect(document.edit([EditorChange(from: 8, to: 8, text: "x")]))
    #expect(!document.unconfirmed.isEmpty)
    #expect(PhoneEditorStatus.text(document, online: false) == "Not saved")
  }

  @Test func aDeadLinkWithNothingWaitingSaysWhatTheDocumentSays() throws {
    let (document, _) = try writerDocument()
    #expect(PhoneEditorStatus.text(document, online: false) == EditorPresentation.status(document))
  }

  @Test func aReaderIsNeverNotSaved() throws {
    let (document, _) = try readerDocument()
    #expect(PhoneEditorStatus.text(document, online: false) != "Not saved")
  }

  @Test func aFailedSaveIsNotSaved() throws {
    let (document, _) = try writerDocument()
    try take(document, #"{"type":"editor-state","state":"save-failed","rev":1,"saved_rev":0}"#)
    #expect(PhoneEditorStatus.text(document, online: true) == "Not saved")
  }

  // MARK: A refused edit

  @Test func aLostEditIsSaidUntilItIsAcknowledged() throws {
    let (document, _) = try writerDocument()
    #expect(document.edit([EditorChange(from: 8, to: 8, text: "x")]))
    // The Mac answers with the text it has: the step was dropped.
    try take(
      document,
      ##"{"type":"editor-content","rev":3,"path":"docs/notes.md","media_type":"text/markdown","length":19,"size":19,"sha256":"aa","modified":"2026-11-12T23:40:00+11:00","chunk":0,"chunks":1,"data":"# Notes\n  indented\n"}"##)
    #expect(document.lostEdits)
    document.acknowledgeLostEdits()
    #expect(!document.lostEdits)
  }

  // MARK: The merge question

  @Test func theMergeQuestionNamesTheTimeTheFileChanged() {
    let merge = EditorMerge(
      yoursRev: 3, sha256: "aa", modified: "2026-11-12T23:40:00+11:00", disk: "x", differences: [])
    let question = EditorMergeText.question(merge)
    #expect(question.hasPrefix("This file changed on the Mac at "))
    #expect(question.hasSuffix(" while you were editing it."))
  }

  @Test func theMergeQuestionWithoutATimeStillAsks() {
    let merge = EditorMerge(yoursRev: 3, sha256: "aa", modified: "", disk: "x", differences: [])
    #expect(EditorMergeText.question(merge) == "This file changed on the Mac while you were editing it.")
  }

  // MARK: Auto-indent

  @Test func returnKeepsTheLinesIndent() {
    let text = Self.text as NSString
    let end = NSRange(location: 18, length: 0)  // after "  indented"
    let edit = EditorTextEdits.newline(text, end)
    #expect(edit.text == "\n  ")
    #expect(edit.range == end)
    #expect(edit.selection == NSRange(location: 18 + 3, length: 0))
  }

  @Test func returnOnALineOfOnlyIndentTrimsItAndKeepsTheIndent() {
    let text = "a\n    " as NSString
    let edit = EditorTextEdits.newline(text, NSRange(location: 6, length: 0))
    #expect(edit.range == NSRange(location: 2, length: 4))
    #expect(edit.text == "\n    ")
  }

  @Test func returnOnAnUnindentedLineAddsNothing() {
    let edit = EditorTextEdits.newline(Self.text as NSString, NSRange(location: 7, length: 0))
    #expect(edit.text == "\n")
  }

  /// The text view's own wiring (025306, moved from a screen test): Return on an unindented line
  /// is our own "\n" edit, and the text view asks the delegate about it again; it must not be taken
  /// for the keystroke a second time.
  @Test func returnOnAnUnindentedLineBreaksOnceInTheTextView() throws {
    let (document, _) = try writerDocument()
    let controller = EditorTextController()
    let view = controller.makeView(document: document, path: "docs/notes.md")
    let window = UIWindow(windowScene: try HostedScene.scene())
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    view.frame = window.bounds
    window.rootViewController?.view.addSubview(view)
    #expect(view.isEditable, "the writer's text takes edits")
    view.textSelection = NSRange(location: 0, length: 0)
    view.insertText("\n")
    #expect(view.text == "\n" + Self.text, "one line break, no indent: \(String(describing: view.text))")
    view.removeFromSuperview()
  }

  // MARK: Invisible characters

  @Test func invisibleCharactersAreFound() {
    let text = "a\u{200B}b\u{FEFF}c" as NSString
    let found = EditorInvisibleBars.invisibles(in: text)
    #expect(found.map { $0.0.location } == [1, 3])
  }

  @Test func plainTextHasNoInvisibleCharacters() {
    #expect(EditorInvisibleBars.invisibles(in: "plain, text\n" as NSString).isEmpty)
    #expect(EditorInvisibleBars.invisibles(in: "" as NSString).isEmpty)
  }

  // MARK: The editor chip

  private func focus(
    _ document: EditorDocument, at location: Int, after previous: HarnessEditorFocus? = nil,
    in microspace: String = "scopes/fx-isoscope"
  ) -> HarnessEditorFocus? {
    HarnessEditorFocus.make(
      document: document, path: "docs/notes.md", microspace: microspace,
      selection: NSRange(location: location, length: 0), after: previous)
  }

  @Test func theSameCursorKeepsItsFocusAndAMovedOneIsANewFocus() throws {
    let (document, _) = try readerDocument()
    let first = try #require(focus(document, at: 2))
    #expect(first.generation == 1)
    #expect(focus(document, at: 2, after: first) == first)
    let moved = try #require(focus(document, at: 5, after: first))
    #expect(moved.generation == 2)
  }

  @Test func aSelectionOutsideTheTextIsNoFocus() throws {
    let (document, _) = try readerDocument()
    #expect(focus(document, at: 500) == nil)
  }

  @Test func theFocusGoesOnlyToAnAgentOfItsMicrospace() throws {
    let (document, _) = try readerDocument()
    let focus = try #require(focus(document, at: 2))
    #expect(focus.context(forAgentAt: "scopes/fx-isoscope") != nil)
    #expect(focus.context(forAgentAt: "scopes/fx-macroscope") == nil)
    #expect(focus.context(forAgentAt: nil) == nil)
  }

  private func connection() -> HarnessConnection {
    let fake = FakeHarness()
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  @Test func aMessageCarriesTheContextOnlyWhenTheSettingAndTheAgentAllowIt() throws {
    let (document, _) = try readerDocument()
    let harness = connection()
    let location = "scopes/fx-isoscope"
    #expect(harness.editorContext(forAgentAt: location, sends: true, reads: true) == nil, "no focus yet")
    harness.noteEditorFocus(
      document: document, path: "docs/notes.md", microspace: location,
      selection: NSRange(location: 2, length: 0))
    #expect(harness.editorContext(forAgentAt: location, sends: true, reads: true) != nil)
    #expect(harness.editorContext(forAgentAt: location, sends: false, reads: true) == nil, "setting off")
    #expect(harness.editorContext(forAgentAt: location, sends: true, reads: false) == nil, "MICA can't read it")
    #expect(harness.editorContext(forAgentAt: "elsewhere", sends: true, reads: true) == nil)
  }

  @Test func aDismissedChipStaysAwayUntilTheCursorMoves() throws {
    let (document, _) = try readerDocument()
    let harness = connection()
    let location = "scopes/fx-isoscope"
    harness.noteEditorFocus(
      document: document, path: "docs/notes.md", microspace: location,
      selection: NSRange(location: 2, length: 0))
    harness.dismissEditorFocus()
    #expect(harness.editorContext(forAgentAt: location, sends: true, reads: true) == nil)
    harness.noteEditorFocus(
      document: document, path: "docs/notes.md", microspace: location,
      selection: NSRange(location: 2, length: 0))
    #expect(
      harness.editorContext(forAgentAt: location, sends: true, reads: true) == nil,
      "the same place is the same focus")
    harness.noteEditorFocus(
      document: document, path: "docs/notes.md", microspace: location,
      selection: NSRange(location: 6, length: 0))
    #expect(harness.editorContext(forAgentAt: location, sends: true, reads: true) != nil)
  }

  // MARK: A message with the context

  @Test func aQueuedMessageSendsTheContextAsJSON() async throws {
    let (document, _) = try readerDocument()
    let context = try #require(
      EditorContext.editor(
        path: "docs/notes.md", text: document.storage, selected: NSRange(location: 2, length: 0)))
    let sent = Locked<[String?]>([])
    var calls = HarnessSessionCalls.none
    calls.queueLine = { _, _, context, _ in
      sent.withLock { $0.append(context) }
      return .success("q1")
    }
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { _, _ in }
    watch.attached()
    // The transcript sends a context only to a MICA that said it reads one.
    watch.receive(
      .event(
        session: "s1",
        payload: #"{"type":"hello","protocol":2,"version":"1.70.0","features":["editor-context"]}"#))
    #expect(watch.transcript.readsEditorContext)
    #expect(watch.submit("explain this", editorContext: context))
    #expect(await eventually { !sent.current.isEmpty })
    let text = try #require(sent.current.first ?? nil)
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(object["path"] as? String == "docs/notes.md")
  }

  @Test func aQueuedMessageWithNoContextSendsNone() async {
    let sent = Locked<[String?]>([])
    var calls = HarnessSessionCalls.none
    calls.queueLine = { _, _, context, _ in
      sent.withLock { $0.append(context) }
      return .success("q1")
    }
    let watch = HarnessAgentWatch(session: "s1", calls: calls) { _, _ in }
    watch.attached()
    #expect(watch.submit("hello"))
    #expect(await eventually { !sent.current.isEmpty })
    #expect(sent.current.first == .some(nil))
  }

  @Test func theContextTextIsNilForNoContext() {
    #expect(HarnessAgentWatch.contextText(nil) == nil)
  }
}
