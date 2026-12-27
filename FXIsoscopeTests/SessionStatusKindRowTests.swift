import Foundation
import MacsSharedCore
import SwiftUI
import Testing

@testable import FXIsoscope

/// A row's status is the Mac's own rule, MacsSharedCore's `SessionStatusKind`
/// (FXMacroscope v1.29.24), colours and symbol included; the spoken words are the phone's.
@MainActor
struct SessionStatusKindRowTests {
  @Test func theOrderIsWaitingOnTheUserThenFailureThenWorkThenQuiet() {
    #expect(
      SessionStatusKind.allCases == [
        .approval, .waiting, .limited, .failed, .working, .starting, .held, .idle, .stopped, .paused,
        .unknown, .exited, .elsewhere, .inactive,
      ])
    #expect(SessionStatusKind.approval < .waiting && .waiting < .limited && .limited < .failed)
    #expect(SessionStatusKind.failed < .working)
    #expect(SessionStatusKind.idle < .paused, "asleep sorts below idle (scopekit 10.0.0)")
  }

  /// Orange is for an open ask, and for a limited agent (isos-5), which waits on the user too.
  @Test func orangeIsOnlyForAnOpenAskOrALimit() {
    let orange = SessionStatusKind.allCases.filter { $0.color == .orange }
    #expect(orange == [.approval, .waiting, .limited])
    #expect(SessionStatusKind.working.color == .green)
    #expect(SessionStatusKind.paused.color == SessionStatusKind.idle.color, "the idle blue (scopekit 12.3.0)")
    #expect(SessionStatusKind.exited.color == SessionStatusKind.idle.color)
    #expect(SessionStatusKind.inactive.color == SessionStatusKind.idle.color)
  }

  @Test func theMostUrgentWins() {
    #expect(SessionStatusKind.mostUrgent([.inactive, .working, nil, .waiting, .exited]) == .waiting)
    #expect(SessionStatusKind.mostUrgent([nil, nil]) == nil)
  }

  @Test func everyStatusHasASymbolAndWords() {
    for kind in SessionStatusKind.allCases {
      #expect(!kind.glyph.isEmpty, "\(kind)")
      #expect(!kind.words.isEmpty, "\(kind)")
    }
  }

  @Test func aHarnessStateReadsAsTheMacReadsIt() {
    #expect(SessionStatusKind(harnessState: "approval", activity: nil) == .approval)
    #expect(SessionStatusKind(harnessState: "running", activity: nil) == .starting)
    #expect(SessionStatusKind(harnessState: "running", activity: "something new") == .unknown)
  }
}
