import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// The mail-recipient mark on the phone's rows (fx-macroharness 1.4.0's `recipient` and
/// `nominated` on each `microspaces` item, decoded by MacroHarness's `HarnessMicrospace`;
/// MacsSharedCore's `MailRecipientMark`, the Mac's): kept from the listing and from
/// `microspaces-changed`, and matched to a row's conversation by stamp.
@MainActor
struct MailRecipientTests {
  private func connection(
    _ fake: FakeHarness, reply: @escaping @Sendable (String, String) -> String
  ) -> HarnessConnection {
    fake.reply = { body in
      let (req, type, _) = FakeHarness.request(body)
      return .init(status: 200, lines: [reply(type, req)])
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    return HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
  }

  /// A stream that opens, says hello and then `lines`, and stays open.
  private func stream(_ lines: [String] = []) -> [FakeHarness.Response] {
    [
      .init(
        status: 200,
        lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello] + lines,
        stayOpen: true)
    ]
  }

  nonisolated private static func sessions(_ req: String, _ list: String) -> String {
    #"{"type":"sessions","req":"\#(req)","sessions":\#(list)}"#
  }

  /// The user's macrospace on 11 Nov: recipients named by bare stamp, most of them nominated.
  nonisolated private static let ownerItems =
    #"[{"location":".","name":"fx-agents"},"#
    + #"{"location":"tools/fx-microharness","name":"fx-microharness","recipient":"2026-11-07-152536+1100","nominated":true},"#
    + #"{"location":"scopes/fx-isoscope","name":"fx-isoscope","recipient":"2026-11-08-091500+1100","nominated":true},"#
    + #"{"location":"arch/fx-agents-arch","name":"fx-agents-arch","recipient":"2026-11-03-100834+1100","nominated":true},"#
    + #"{"location":"scopes/fx-macroscope","name":"fx-macroscope","recipient":"2026-11-10-200000+1100","nominated":false}]"#

  /// The microspaces a `microspaces` reply with these items lists, as MacroHarness
  /// decodes them.
  private func microspaces(_ items: String) throws -> [HarnessMicrospace] {
    let message = try #require(HarnessMessage(line: #"{"type":"microspaces","req":"m","items":\#(items)}"#))
    guard case .microspaces(_, let microspaces) = message else {
      Issue.record("not a microspaces reply: \(message)")
      return []
    }
    return microspaces
  }

  // MARK: The decoded fields

  @Test func eachMicrospacesRecipientIsDecoded() throws {
    let listed = try microspaces(Self.ownerItems)
    let byLocation = Dictionary(uniqueKeysWithValues: listed.map { ($0.location, $0) })
    #expect(byLocation["."]?.recipient == nil, "no recipient, no mark")
    #expect(byLocation["tools/fx-microharness"]?.recipient == "2026-11-07-152536+1100")
    #expect(byLocation["tools/fx-microharness"]?.nominated == true)
    #expect(byLocation["scopes/fx-macroscope"]?.nominated == false)
  }

  @Test func noRecipientOrNoListMeansNoMark() throws {
    let older = try microspaces(#"[{"location":"a","name":"a"}]"#)
    #expect(MailRecipients.mark(conversation: "2026-11-01-010101+1100", location: "a", in: older) == nil)
    #expect(MailRecipients.mark(conversation: "2026-11-01-010101+1100", location: "a", in: nil) == nil)
    // A recipient with no `nominated` follows the user.
    let bare = try microspaces(#"[{"location":"a","name":"a","recipient":"2026-11-01-010101+1100"}]"#)
    #expect(MailRecipients.mark(conversation: "2026-11-01-010101+1100", location: "a", in: bare) == .followed)
  }

  // MARK: The user's case

  /// Renamed conversations (stamp and slug), bare-stamp recipients, only one session
  /// running: every nominated row gets the filled envelope, the followed one the
  /// outline, the rest nothing.
  @Test func everyNominatedRowIsFilledTheFollowedOneOutlinedTheRestBare() throws {
    let recipients = try microspaces(Self.ownerItems)
    // The one running session: its summary names its conversation by stamp.
    let running = MailRecipients.mark(
      conversation: "2026-11-08-091500+1100", location: "scopes/fx-isoscope", in: recipients)
    // Inactive conversations, by directory name, renamed or not.
    let rows: [(location: String, conversation: String, symbol: String?)] = [
      ("tools/fx-microharness", "2026-11-07-152536+1100-pause-and-usage", "envelope.fill"),
      ("tools/fx-microharness", "2026-11-09-080000+1100-older-work", nil),
      ("scopes/fx-isoscope", "2026-11-01-120000+1100", nil),
      ("arch/fx-agents-arch", "2026-11-03-100834+1100-arch", "envelope.fill"),
      ("scopes/fx-macroscope", "2026-11-10-200000+1100-envelopes", "envelope"),
      ("scopes/fx-macroscope", "2026-11-09-200000+1100", nil),
      (".", "2026-11-02-090000+1100-root", nil),
    ]
    #expect(running == .nominated)
    #expect(running?.symbol == "envelope.fill")
    for row in rows {
      #expect(
        MailRecipients.mark(conversation: row.conversation, location: row.location, in: recipients)?
          .symbol == row.symbol, "\(row.location) \(row.conversation)")
    }
    // The same stamp in another microspace isn't its recipient.
    #expect(
      MailRecipients.mark(conversation: "2026-11-07-152536+1100", location: ".", in: recipients)
        == nil)
    // A session whose summary hasn't named its conversation yet has no mark.
    #expect(
      MailRecipients.mark(conversation: nil, location: "scopes/fx-isoscope", in: recipients)
        == nil)
  }

  @Test func aRowsSpokenLabelEndsWithTheMarksWords() {
    #expect(
      HarnessSidebarRow.label("Rust port, idle", recipientMark: .nominated)
        == "Rust port, idle, nominated mail recipient")
    #expect(
      HarnessSidebarRow.label("old-idea", recipientMark: .followed) == "old-idea, mail recipient")
    #expect(HarnessSidebarRow.label("old-idea", recipientMark: nil) == "old-idea")
  }

  // MARK: The connection

  @Test func theListingsRecipientsAreKept() async {
    let fake = FakeHarness()
    fake.streams = stream()
    let harness = connection(fake) { type, req in
      type == "microspaces"
        ? #"{"type":"microspaces","req":"\#(req)","items":\#(Self.ownerItems)}"#
        : Self.sessions(req, "[]")
    }
    harness.connect()
    #expect(await eventually { harness.status == .online })
    await harness.folders.refresh()
    #expect(harness.folders.items?.compactMap(\.recipient).count == 4)
    #expect(
      harness.recipientMark(conversation: "2026-11-10-200000+1100-envelopes", location: "scopes/fx-macroscope")
        == .followed)
    harness.suspend()
  }

  @Test func aChangedListOnTheStreamReplacesThem() async {
    let fake = FakeHarness()
    fake.streams = stream([
      #"{"type":"microspaces-changed","items":[{"location":"a","name":"a","recipient":"2026-11-01-010101+1100","nominated":true}]}"#
    ])
    let harness = connection(fake) { _, req in Self.sessions(req, "[]") }
    harness.connect()
    #expect(await eventually { harness.folders.items?.first?.recipient != nil })
    #expect(harness.recipientMark(conversation: "2026-11-01-010101+1100-renamed", location: "a") == .nominated)
    #expect(harness.folders.items?.map(\.location) == ["a"])
    harness.suspend()
  }
}
