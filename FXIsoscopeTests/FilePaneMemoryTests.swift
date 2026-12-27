import Foundation
import Testing

@testable import FXIsoscope

/// A file agent's pane comes back when its window is switched back to (arch backlog
/// 20261121225620): `AppState.filePanes`.
struct FilePaneMemoryTests {
  private let one = UUID()
  private let two = UUID()

  @Test func nothingIsRememberedAtFirst() {
    #expect(FilePaneMemory().pane(pairingID: one, session: "s1") == nil)
  }

  @Test func thePaneShownIsGivenBack() {
    var memory = FilePaneMemory()
    memory.remember("transcript", pairingID: one, session: "s1")
    memory.remember("shells", pairingID: one, session: "s1")
    #expect(memory.pane(pairingID: one, session: "s1") == "shells")
  }

  @Test func eachSessionOfEachWindowKeepsItsOwn() {
    var memory = FilePaneMemory()
    memory.remember("transcript", pairingID: one, session: "s1")
    memory.remember("shells", pairingID: two, session: "s1")
    memory.remember("file", pairingID: one, session: "s2")
    #expect(memory.pane(pairingID: one, session: "s1") == "transcript")
    #expect(memory.pane(pairingID: two, session: "s1") == "shells")
    #expect(memory.pane(pairingID: one, session: "s2") == "file")
  }

  @Test func aGoneWindowIsForgotten() {
    var memory = FilePaneMemory()
    memory.remember("transcript", pairingID: one, session: "s1")
    memory.remember("transcript", pairingID: two, session: "s1")
    memory.keep(only: [two])
    #expect(memory.pane(pairingID: one, session: "s1") == nil)
    #expect(memory.pane(pairingID: two, session: "s1") == "transcript")
  }

  @Test func theScreensPanesRoundTripByName() {
    for pane in [HarnessEditorScreen.FilePane.transcript, .file] {
      #expect(HarnessEditorScreen.FilePane(rawValue: pane.rawValue) == pane)
    }
    // the Working pane is gone (isos-c): a remembered one reads as nothing, so File
    #expect(HarnessEditorScreen.FilePane(rawValue: "shells") == nil)
  }
}
