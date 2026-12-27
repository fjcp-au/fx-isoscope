import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// 082752: the filters nest on the phone as on the Mac: every row Attention lists, Active
/// lists; every row Active lists, All Agents lists; the inactive facts are scopekit's one rule.
@MainActor
struct FilterNestingTests {
  private func conversation(
    _ id: String, status: AgentStatus? = nil, mail: Int? = nil, elsewhere: Bool = false
  ) -> HarnessConversation {
    HarnessConversation(
      location: "ms", id: id, stamp: id, short: id, activeElsewhere: elsewhere, status: status,
      mail: mail)
  }

  private func listedIDs(_ view: AgentFilter, _ inactive: [HarnessConversation]) -> Set<String> {
    let listing = HarnessScreen.listing(
      sessions: [], mail: [:], inactive: inactive,
      folders: [HarnessMicrospace(location: "ms", name: "ms")], anonymous: false, view: view)
    return Set(listing.groups.flatMap(\.inactive).map(\.id))
  }

  /// The user, 22 Dec: "when I say attention, all of the failed ones appear. But when I say
  /// active they don't".
  @Test func aFailedAgentListsUnderActiveAsItDoesUnderAttention() {
    let failed = conversation("failed", status: .failed)
    #expect(listedIDs(.attention, [failed]) == ["failed"])
    #expect(listedIDs(.active, [failed]) == ["failed"])
  }

  @Test func aHeldAgentWithMailListsUnderActiveButNotAttention() {
    let held = conversation("held", status: .stoppedHasMail, mail: 2)
    #expect(listedIDs(.attention, [held]).isEmpty, "scopekit 30: held with mail is idle, not red")
    #expect(listedIDs(.active, [held]) == ["held"])
  }

  /// Mail keeps an agent under Active, as on the Mac, but it isn't red, so not under Attention.
  @Test func anInactiveAgentWithMailAndNoStopListsUnderActiveButNotAttention() {
    let mailed = conversation("mailed", mail: 3)
    #expect(listedIDs(.active, [mailed]) == ["mailed"])
    #expect(listedIDs(.attention, [mailed]).isEmpty)
  }

  @Test func aPlainInactiveAgentListsOnlyUnderAllAgentsAndAllFiles() {
    let plain = conversation("plain")
    #expect(listedIDs(.active, [plain]).isEmpty)
    #expect(listedIDs(.attention, [plain]).isEmpty)
    #expect(listedIDs(.all, [plain]) == ["plain"])
    #expect(listedIDs(.allFiles, [plain]) == ["plain"])
  }

  /// Each filter lists everything the next, narrower one does.
  @Test func eachFilterListsEverythingTheNextOneDoes() {
    let rows = [
      conversation("plain"), conversation("failed", status: .failed),
      conversation("exited", status: .exited),
      conversation("held", status: .stopped), conversation("heldMail", status: .stoppedHasMail, mail: 1),
      conversation("elsewhere", elsewhere: true),
    ]
    let order: [AgentFilter] = [.allFiles, .all, .active, .attention]
    for (wider, narrower) in zip(order, order.dropFirst()) {
      let outer = listedIDs(wider, rows)
      let inner = listedIDs(narrower, rows)
      #expect(inner.isSubset(of: outer), "\(narrower) lists a row \(wider) doesn't")
    }
  }

  /// The shared fact table, run through the phone's path (the harness's tree, `navFacts`,
  /// scopekit's `listedKeys`, then `listing`), lists the rows the table says.
  @Test func theSharedFactTableListsTheSameRowsThroughThePhonesPath() throws {
    var tree = NavTreeStore()
    tree.apply(.root(nodes: [NavNode(key: "ms", kind: .microspace, label: "ms", location: "ms")]))
    tree.apply(
      .microspace(
        location: "ms",
        nodes: [
          NavNode(key: "agent:ms|run", kind: .agent, label: "run", id: "run", session: "s-run"),
          NavNode(key: "agent:ms|plain", kind: .agent, label: "plain", id: "plain"),
          NavNode(key: "agent:ms|failed", kind: .agent, label: "failed", id: "failed"),
          NavNode(key: "agent:ms|starred", kind: .agent, label: "starred", id: "starred"),
        ]))
    let outline = NavSections(tree)
    let session = HarnessSessionInfo(
      session: "s-run", kind: HarnessKinds.agent, location: "ms", watchers: 0,
      summary: HarnessSessionSummary(state: "idle"))
    var starred = conversation("starred")
    starred.isStarred = true
    let inactive = [conversation("plain"), conversation("failed", status: .failed), starred]
    let rowNames = [
      "s-run": "running", "plain": "no session, nothing to say", "failed": "failed, no session",
      "starred": "starred, nothing else",
    ]
    for filter in AgentFilter.allCases {
      let facts = HarnessScreen.navFacts(
        sessions: [session], summaries: [:], inactive: inactive, outline: outline, selected: nil,
        reminders: [], idle: [])
      let keys = tree.listedKeys(filter, facts: facts)
      let listing = HarnessScreen.listing(
        sessions: [session], mail: [:], inactive: inactive,
        folders: [HarnessMicrospace(location: "ms", name: "ms")], anonymous: false, view: filter,
        outline: outline, listedKeys: keys)
      let groups = listing.groups
      let listed = Set(groups.flatMap(\.sessions).map(\.session) + groups.flatMap(\.inactive).map(\.id))
      for (id, name) in rowNames {
        let row = try #require(AgentFilter.factTable.first { $0.name == name })
        #expect(listed.contains(id) == row.listedAt.contains(filter), "\(name) at \(filter)")
      }
    }
  }
}
