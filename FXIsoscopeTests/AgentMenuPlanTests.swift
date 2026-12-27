import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// What an agent's long-press menu lists (D1 of 231939): only what can act now, in the Mac's
/// groups; Receive Mail, as the Mac's row; the shells' limits.
struct AgentMenuPlanTests {
  private static func shell(_ name: String, sandboxed: Bool = true) -> HarnessShell {
    HarnessShell(name: name, sandboxed: sandboxed)
  }

  private static var mailOn: ReceiveMailItem {
    ReceiveMailItem(mark: nil, hasConversation: true, hasMail: true)
  }

  // MARK: canOpenShell

  @Test func aSandboxedShellOpensUnderFour() {
    let three = (1...3).map { Self.shell("\($0)") }
    #expect(AgentMenuPlan.canOpenShell(shells: three, sandboxed: true, ending: false))
    #expect(AgentMenuPlan.canOpenShell(shells: [], sandboxed: true, ending: false))
  }

  @Test func noSandboxedShellOpensAtFour() {
    let four = (1...4).map { Self.shell("\($0)") }
    #expect(!AgentMenuPlan.canOpenShell(shells: four, sandboxed: true, ending: false))
  }

  @Test func theUnsandboxedShellOpensOnlyWhileBangIsClosed() {
    #expect(AgentMenuPlan.canOpenShell(shells: [Self.shell("1")], sandboxed: false, ending: false))
    let open = [Self.shell("1"), Self.shell("!", sandboxed: false)]
    #expect(!AgentMenuPlan.canOpenShell(shells: open, sandboxed: false, ending: false))
    // The four sandboxed ones don't stop it, nor it them.
    #expect(AgentMenuPlan.canOpenShell(shells: open, sandboxed: true, ending: false))
  }

  @Test func noShellsListedMeansNoNewShell() {
    #expect(!AgentMenuPlan.canOpenShell(shells: nil, sandboxed: true, ending: false))
    #expect(!AgentMenuPlan.canOpenShell(shells: nil, sandboxed: false, ending: false))
  }

  @Test func anEndingAgentOpensNoShell() {
    #expect(!AgentMenuPlan.canOpenShell(shells: [], sandboxed: true, ending: true))
    #expect(!AgentMenuPlan.canOpenShell(shells: [], sandboxed: false, ending: true))
  }

  // MARK: Receive Mail

  @Test func receiveMailIsTickedDashedOrAnEnvelope() {
    #expect(ReceiveMailItem(mark: .nominated, hasConversation: true, hasMail: true).symbol == "checkmark")
    #expect(ReceiveMailItem(mark: .followed, hasConversation: true, hasMail: true).symbol == "minus")
    #expect(Self.mailOn.symbol == "envelope")
  }

  @Test func receiveMailSaysItsMarkToVoiceOver() {
    #expect(ReceiveMailItem(mark: .nominated, hasConversation: true, hasMail: true).accessibilityValue == "On")
    #expect(
      ReceiveMailItem(mark: .followed, hasConversation: true, hasMail: true).accessibilityValue
        == "On by default")
    #expect(Self.mailOn.accessibilityValue == "Off")
  }

  @Test func receiveMailShowsWhenItCanActOrIsTicked() {
    #expect(Self.mailOn.shows && Self.mailOn.enabled)
    #expect(ReceiveMailItem(mark: .followed, hasConversation: true, hasMail: true).enabled)
    // Ticked: it stays, greyed.
    let ticked = ReceiveMailItem(mark: .nominated, hasConversation: true, hasMail: true)
    #expect(ticked.shows && !ticked.enabled)
    // No conversation, or no mail in the microspace: left out.
    #expect(!ReceiveMailItem(mark: nil, hasConversation: false, hasMail: true).shows)
    #expect(!ReceiveMailItem(mark: nil, hasConversation: true, hasMail: false).shows)
    #expect(!ReceiveMailItem(mark: .followed, hasConversation: true, hasMail: false).shows)
  }

  // MARK: A running agent's menu

  private static func running(_ edit: (inout AgentMenuPlan.Running) -> Void = { _ in })
    -> [AgentMenuItem]
  {
    var facts = AgentMenuPlan.Running()
    edit(&facts)
    return AgentMenuPlan.running(facts)
  }

  @Test func aRunningAgentNeverHasStartOrArchive() {
    let all = Self.running {
      $0.canPause = true
      $0.stopsThatApply = [.stopAfterTurn, .carryOn, .stopNow]
      $0.canOpenShell = true
      $0.canOpenUnsandboxedShell = true
      $0.canStayAwake = true
      $0.receiveMail = Self.mailOn
      $0.canRename = true
      $0.canMoveToBin = true
    }
    #expect(!all.contains(.start) && !all.contains(.archive))
    #expect(
      all == [
        .newShell, .newUnsandboxedShell, .restart, .sleep, .stopAfterTurn, .carryOn, .stopNow,
        .keepAwake, .receiveMail, .rename, .moveToBin,
      ])
  }

  @Test func theShellsComeBeforeTheRunGroup() {
    let items = Self.running {
      $0.canOpenShell = true
      $0.stopsThatApply = [.stopNow]
    }
    #expect(items == [.newShell, .restart, .stopNow])
  }

  @Test func oneOfSleepOrWake() {
    #expect(Self.running { $0.canPause = true }.contains(.sleep))
    #expect(!Self.running { $0.canPause = true }.contains(.wake))
    let asleep = Self.running {
      $0.paused = true
      $0.canPause = true
      $0.canUnpause = true
    }
    #expect(asleep.contains(.wake) && !asleep.contains(.sleep))
    let resumes = Self.running { $0.resumes = true }
    #expect(resumes.contains(.wake) && !resumes.contains(.sleep))
    // Asleep and not wakeable: neither.
    let stuck = Self.running { $0.paused = true }
    #expect(!stuck.contains(.wake) && !stuck.contains(.sleep))
    #expect(!Self.running().contains(.sleep) && !Self.running().contains(.wake))
  }

  @Test func anEndingAgentHasNoRestartAndNoStopItems() {
    let items = Self.running {
      $0.ending = true
      $0.stopsThatApply = [.stopNow]
    }
    #expect(items.isEmpty)
  }

  @Test func aRestartUnderWayOrImpossibleLeavesRestartOut() {
    #expect(!Self.running { $0.restartInFlight = true }.contains(.restart))
    #expect(!Self.running { $0.canRestart = false }.contains(.restart))
    // A terminal restarts whatever `canRestart` says (that is an agent's).
    #expect(Self.running { $0.isAgent = false; $0.canRestart = false }.contains(.restart))
  }

  @Test func aTerminalHasNoAgentItems() {
    let items = Self.running {
      $0.isAgent = false
      $0.canOpenShell = true
      $0.receiveMail = Self.mailOn
      $0.canRename = true
      $0.canMoveToBin = true
      $0.canStayAwake = true
    }
    #expect(items == [.restart, .keepAwake])
  }

  @Test func aStopItemShowsOnlyWhenItApplies() {
    #expect(Self.running { $0.stopsThatApply = [.carryOn] } == [.restart, .carryOn])
    #expect(Self.running().allSatisfy { $0 != .stopNow })
  }

  // MARK: An inactive agent's menu

  @Test func anInactiveAgentListsOnlyWhatCanAct() {
    var facts = AgentMenuPlan.Inactive()
    #expect(AgentMenuPlan.inactive(facts).isEmpty, "offline, say: nothing")
    facts.canStart = true
    facts.receiveMail = Self.mailOn
    facts.canRename = true
    facts.canMoveToBin = true
    facts.canArchive = true
    #expect(
      AgentMenuPlan.inactive(facts) == [.start, .receiveMail, .rename, .moveToBin, .archive])
    facts.canArchive = false
    facts.stopsThatApply = [.carryOn]
    #expect(
      AgentMenuPlan.inactive(facts) == [.start, .carryOn, .receiveMail, .rename, .moveToBin])
  }

  // MARK: Whether a microspace has mail

  @Test func aMicrospaceHasMailWhenItsListingNamesARecipient() {
    let listing = [
      HarnessMicrospace(location: "a", name: "a", recipient: "2026-12-01-100000-x", nominated: false),
      HarnessMicrospace(location: "b", name: "b"),
      HarnessMicrospace(location: "c", name: "c", recipient: ""),
    ]
    #expect(MailRecipients.hasMail(location: "a", in: listing))
    #expect(!MailRecipients.hasMail(location: "b", in: listing), "no microbox, no recipient")
    #expect(!MailRecipients.hasMail(location: "c", in: listing))
    #expect(!MailRecipients.hasMail(location: "zz", in: listing), "not listed")
    #expect(!MailRecipients.hasMail(location: "a", in: nil), "no listing yet")
  }

  @Test func receiveMailShowsOnARowThatIsNotTheRecipient() {
    let item = ReceiveMailItem(
      mark: nil, hasConversation: true,
      hasMail: MailRecipients.hasMail(
        location: "a",
        in: [HarnessMicrospace(location: "a", name: "a", recipient: "2026-12-01-100000-x")]))
    #expect(item.shows)
    #expect(item.enabled)
  }
}
