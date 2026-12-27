import EditorCore
import Foundation
import MicroProtocol
import Testing
import UIKit

@testable import FXIsoscope

/// Step 7 of the phone editor: the merge view's text and tints, Keep All, the accessibility of
/// the text, the visual marks, the replace offer, and the demo's merge.
@MainActor
struct PhoneEditorStep7Tests {
  private static func merge(
    disk: String = "x", modified: String = "2026-11-12T23:40:00+11:00",
    differences: [EditorDifference] = []
  ) -> EditorMerge {
    EditorMerge(
      yoursRev: 3, sha256: "aa", modified: modified, disk: disk, differences: differences)
  }

  private static func difference(_ yours: (Int, Int), _ disk: (Int, Int)) -> EditorDifference {
    EditorDifference(
      yours: EditorSpan(from: yours.0, to: yours.1), disk: EditorSpan(from: disk.0, to: disk.1))
  }

  // MARK: The merge's words

  @Test func theDiskCardIsTitledWithItsTime() {
    #expect(EditorMergeText.diskTitle(Self.merge()).hasPrefix("On disk, "))
    #expect(EditorMergeText.diskTitle(Self.merge(modified: "")) == "On disk")
  }

  @Test func thePositionCountsFromOne() {
    #expect(EditorMergeText.position(current: 1, count: 5) == "Difference 2 of 5")
  }

  @Test func steppingWrapsBothWays() {
    #expect(EditorMergeText.step(0, by: -1, count: 3) == 2)
    #expect(EditorMergeText.step(2, by: 1, count: 3) == 0)
    #expect(EditorMergeText.step(1, by: 1, count: 3) == 2)
    #expect(EditorMergeText.step(0, by: 1, count: 0) == 0)
  }

  @Test func theChosenSideIsGreenAndTheOtherRed() {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var alpha: CGFloat = 0
    let trait = UITraitCollection(userInterfaceStyle: .light)
    let chosen = EditorMergeText.colour(chosen: true, current: false).resolvedColor(with: trait)
    let other = EditorMergeText.colour(chosen: false, current: false).resolvedColor(with: trait)
    chosen.getRed(&red, green: &green, blue: nil, alpha: &alpha)
    #expect(green > red)
    other.getRed(&red, green: &green, blue: nil, alpha: &alpha)
    #expect(red > green)
  }

  @Test func theDifferenceInHandIsTintedStronger() {
    var weak: CGFloat = 0
    var strong: CGFloat = 0
    EditorMergeText.colour(chosen: true, current: false).getRed(nil, green: nil, blue: nil, alpha: &weak)
    EditorMergeText.colour(chosen: true, current: true).getRed(nil, green: nil, blue: nil, alpha: &strong)
    #expect(strong > weak)
  }

  // MARK: The cards

  @Test func aCardIsTheWholeLinesOfTheSpan() {
    let text = "one\ntwo\nthree\n" as NSString
    let card = EditorMergeText.card(text, span: EditorSpan(from: 5, to: 6))
    #expect(card == EditorMergeText.Card(text: "two", hidden: 0))
    let two = EditorMergeText.card(text, span: EditorSpan(from: 1, to: 10))
    #expect(two == EditorMergeText.Card(text: "one\ntwo\nthree", hidden: 0))
  }

  @Test func anEmptySpanIsACardWithNothing() {
    let card = EditorMergeText.card("one\n" as NSString, span: EditorSpan(from: 2, to: 2))
    #expect(card.text == nil)
  }

  @Test func aLongSpanShowsTheFirstLinesAndSaysHowManyAreHidden() {
    let lines = (0..<20).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let text = lines as NSString
    let card = EditorMergeText.card(text, span: EditorSpan(from: 0, to: text.length))
    #expect(card.hidden == 20 - EditorMergeText.cardLines)
    #expect(card.text?.components(separatedBy: "\n").count == EditorMergeText.cardLines)
  }

  @Test func aSpanPastTheEndIsClamped() {
    let card = EditorMergeText.card("ab" as NSString, span: EditorSpan(from: 1, to: 99))
    #expect(card.text == "ab")
  }

  // MARK: The tints

  @Test func aSpanTintsItself() {
    #expect(EditorMergeText.tintRange(EditorSpan(from: 2, to: 5), length: 10) == NSRange(location: 2, length: 3))
  }

  @Test func anEmptySpanTintsTheCharacterBeforeThePlace() {
    #expect(EditorMergeText.tintRange(EditorSpan(from: 4, to: 4), length: 10) == NSRange(location: 3, length: 1))
  }

  @Test func anEmptySpanAtTheStartTintsTheFirstCharacter() {
    #expect(EditorMergeText.tintRange(EditorSpan(from: 0, to: 0), length: 10) == NSRange(location: 0, length: 1))
    #expect(EditorMergeText.tintRange(EditorSpan(from: 0, to: 0), length: 0) == nil)
  }

  @Test func theTintsFollowTheChoicesAndTheDifferenceInHand() {
    let spans = [EditorSpan(from: 0, to: 2), EditorSpan(from: 5, to: 7)]
    let yours = EditorMergeText.tints(
      spans: spans, side: .yours, choices: [1: .disk], current: 1, length: 10)
    #expect(
      yours == [
        EditorMergeText.Tint(range: NSRange(location: 0, length: 2), chosen: true, current: false),
        EditorMergeText.Tint(range: NSRange(location: 5, length: 2), chosen: false, current: true),
      ])
    let disk = EditorMergeText.tints(
      spans: spans, side: .disk, choices: [1: .disk], current: 1, length: 10)
    #expect(disk.map(\.chosen) == [false, true])
  }

  // MARK: The choices

  @Test func keepAllMineAndTakeAllFromDiskSetEveryDifference() {
    let merge = Self.merge(differences: [Self.difference((0, 1), (0, 2)), Self.difference((4, 5), (6, 7))])
    let choices = EditorMergeChoices()
    choices.setAll(.disk, in: merge)
    #expect(choices.choices(in: merge) == [0: .disk, 1: .disk])
    choices.setAll(.yours, in: merge)
    #expect(choices.choices(in: merge) == [0: .yours, 1: .yours])
  }

  @Test func theMergedTextFollowsTheChoices() {
    let merge = Self.merge(
      disk: "a-3\nb\nc-9\n", differences: [Self.difference((0, 3), (0, 3)), Self.difference((6, 9), (6, 9))])
    let yours = "a-1\nb\nc-2\n"
    #expect(merge.merged(yours: yours, choices: [0: .disk]) == "a-3\nb\nc-2\n")
    #expect(merge.merged(yours: yours, choices: [0: .disk, 1: .disk]) == "a-3\nb\nc-9\n")
  }

  // MARK: Accessibility

  @Test func aWritersTextIsAnEditableFieldNotStaticText() {
    #expect(!EditorAccessibility.traits(editable: true, selectable: true).contains(.staticText))
  }

  @Test func aReadersTextIsStaticText() {
    #expect(EditorAccessibility.traits(editable: false, selectable: true).contains(.staticText))
    let dimmed = EditorAccessibility.traits(editable: false, selectable: false)
    #expect(dimmed.contains(.staticText))
    #expect(dimmed.contains(.notEnabled))
  }

  @Test func theLabelAndHintSayWhatTheTextIs() {
    #expect(EditorAccessibility.label(editable: true) == "Text editor")
    #expect(EditorAccessibility.label(editable: false) == "Text, read only")
    #expect(EditorAccessibility.hint(editable: true) == "Double tap to edit")
    #expect(EditorAccessibility.hint(editable: false) == nil)
  }

  @Test func theValueIsTheTextUpToALimit() {
    #expect(EditorAccessibility.value(nil) == nil)
    #expect(EditorAccessibility.value("hello") == "hello")
    let long = String(repeating: "a", count: EditorAccessibility.valueLimit + 5)
    #expect(EditorAccessibility.value(long)?.count == EditorAccessibility.valueLimit)
  }

  // MARK: The visual marks

  @Test func tabsAreMarkedInTheSpan() {
    let text = "a\tb\n\tc\n" as NSString
    let found = EditorVisualMarks.marks(text, in: NSRange(location: 0, length: text.length), endings: EditorEndings(lf: 2))
    #expect(found.tabs == [NSRange(location: 1, length: 1), NSRange(location: 4, length: 1)])
    #expect(found.endings.isEmpty)
  }

  @Test func onlyTheEndingsThatAreNotTheCommonestAreMarked() {
    let text = "a\r\nb\r\nc\n" as NSString
    let found = EditorVisualMarks.marks(
      text, in: NSRange(location: 0, length: text.length), endings: EditorEndings(lf: 1, crlf: 2))
    #expect(found.endings.count == 1)
    #expect(found.endings.first?.1 == .lf)
    #expect(found.endings.first?.0 == NSRange(location: 7, length: 1))
  }

  @Test func anEmptyTextHasNoMarks() {
    let found = EditorVisualMarks.marks("" as NSString, in: NSRange(location: 0, length: 0), endings: EditorEndings())
    #expect(found.tabs.isEmpty)
    #expect(found.endings.isEmpty)
  }

  @Test func theMarksOfABigTextAreCapped() {
    let text = String(repeating: "\t", count: EditorVisualMarks.limit + 50) as NSString
    let found = EditorVisualMarks.marks(text, in: NSRange(location: 0, length: text.length), endings: EditorEndings())
    #expect(found.tabs.count == EditorVisualMarks.limit)
  }

  @Test func theTagNamesTheEndingAndTheHelpComparesItToTheCommonest() {
    #expect(EditorVisualMarks.tag(.crlf) == "CRLF")
    let help = EditorVisualMarks.help(.cr, commonest: .lf)
    #expect(help.contains("CR"))
    #expect(help.contains("LF"))
  }

  // MARK: Replace's offer

  @Test func replaceIsOfferedToAWriterOnAWideScreenOrWithAKeyboard() {
    #expect(EditorReplaceOffer.isOffered(canWrite: true, wide: true, hardwareKeyboard: false))
    #expect(EditorReplaceOffer.isOffered(canWrite: true, wide: false, hardwareKeyboard: true))
    #expect(!EditorReplaceOffer.isOffered(canWrite: true, wide: false, hardwareKeyboard: false))
    #expect(!EditorReplaceOffer.isOffered(canWrite: false, wide: true, hardwareKeyboard: true))
  }

  // MARK: The demo's merge

  @Test func theDemoMergeHasTwoDifferencesAndTheMergedTextFollowsTheChoices() throws {
    let yours = "# Design\n\n- first\n- second\n\nlet answer = 42 disk-changes\n"
    let result = try #require(DemoSession.mergeFrames(yours: yours, rev: 5, savedRev: 4))
    #expect(result.frames.count == 2)
    let frame = try #require(
      try JSONSerialization.jsonObject(with: Data(result.frames[1].utf8)) as? [String: Any])
    #expect(frame["type"] as? String == "editor-merge")
    let differences = try #require(frame["differences"] as? [[String: Any]])
    #expect(differences.count == 2)
    #expect(result.disk.contains("- second\n- third\n"))
    #expect(result.disk.contains("43"))
    // The spans really are what differs: taking the disk everywhere gives the disk's text.
    let spans = differences.map { difference -> EditorDifference in
      let yoursSpan = difference["yours"] as? [String: Int] ?? [:]
      let diskSpan = difference["disk"] as? [String: Int] ?? [:]
      return EditorDifference(
        yours: EditorSpan(from: yoursSpan["from"] ?? 0, to: yoursSpan["to"] ?? 0),
        disk: EditorSpan(from: diskSpan["from"] ?? 0, to: diskSpan["to"] ?? 0))
    }
    let merge = EditorMerge(
      yoursRev: 5, sha256: "demo-disk", modified: "", disk: result.disk, differences: spans)
    #expect(merge.merged(yours: yours, choices: [0: .disk, 1: .disk]) == result.disk)
    #expect(merge.merged(yours: yours, choices: [:]) == yours)
  }

  // MARK: The hardware keyboard's Tab

  @Test func tabAndShiftTabAreThePriorityKeyCommandsOfTheTextView() {
    let commands = EditorSTTextView(frame: .zero).keyCommands ?? []
    let tab = commands.first { $0.input == "\t" && $0.modifierFlags == [] }
    let backtab = commands.first { $0.input == "\t" && $0.modifierFlags == .shift }
    #expect(tab?.action == #selector(EditorSTTextView.tabPressed))
    #expect(backtab?.action == #selector(EditorSTTextView.backtabPressed))
    #expect(tab?.wantsPriorityOverSystemBehavior == true)
    #expect(backtab?.wantsPriorityOverSystemBehavior == true)
  }

  @Test func theKeyCommandsCallTheViewsHandlersOnlyWhileItIsEditable() {
    let view = EditorSTTextView(frame: .zero)
    var tabs = 0
    var backtabs = 0
    view.onTab = { tabs += 1 }
    view.onBacktab = { backtabs += 1 }
    view.isEditable = false
    #expect(!view.canPerformAction(#selector(EditorSTTextView.tabPressed), withSender: nil))
    view.isEditable = true
    #expect(view.canPerformAction(#selector(EditorSTTextView.tabPressed), withSender: nil))
    #expect(view.canPerformAction(#selector(EditorSTTextView.backtabPressed), withSender: nil))
    view.tabPressed()
    view.backtabPressed()
    #expect(tabs == 1 && backtabs == 1)
  }

  @Test func aTextWithoutTheDemoFilesPlacesHasNoDemoMerge() {
    #expect(DemoSession.mergeFrames(yours: "nothing here", rev: 2, savedRev: 1) == nil)
  }
}
