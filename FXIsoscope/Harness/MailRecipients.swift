import Foundation
import MacroHarness
import MacsSharedCore

/// The mail-recipient mark on a row: each microspace's recipient as fx-macroharness 1.4.0
/// reports it on its `microspaces` and `microspaces-changed` items (MacroHarness's
/// `HarnessMicrospace.recipient` and `nominated`, FXMacroscope 1.41.0), matched to the
/// row's conversation by MacsSharedCore's `MailRecipientMark`, the Mac's.
enum MailRecipients {
  /// The mark for a row showing `conversation` (a stamp, or a directory name with its
  /// slug) in the microspace at `location`, given the window's microspaces; nil when it
  /// isn't the recipient, or the microspace reports none (no microbox, no recipient, no
  /// report yet, an older harness or an anonymous one).
  static func mark(
    conversation: String?, location: String, in microspaces: [HarnessMicrospace]?
  ) -> MailRecipientMark? {
    let microspace = microspaces?.first { $0.location == location }
    return MailRecipientMark(
      conversation: conversation, recipient: microspace?.recipient,
      nominated: microspace?.nominated == true)
  }

  /// Whether the microspace at `location` has mail: its listing reports a recipient, which
  /// only a microbox with a conversation has. The listing is always there, unlike the
  /// mover's report, which the phone holds only while the Mailer screen is open (the Mac's
  /// `hasMicrobox`, always known).
  static func hasMail(location: String, in microspaces: [HarnessMicrospace]?) -> Bool {
    guard let recipient = microspaces?.first(where: { $0.location == location })?.recipient
    else { return false }
    return !recipient.isEmpty
  }
}

extension HarnessConnection {
  /// The mail-recipient mark for a row showing `conversation` in the microspace at
  /// `location`, from the window's latest list (`folders`).
  func recipientMark(conversation: String?, location: String) -> MailRecipientMark? {
    MailRecipients.mark(conversation: conversation, location: location, in: folders.items)
  }

  /// Whether the microspace at `location` has mail (Receive Mail's precondition): the
  /// listing's recipient, or the mover's report while the phone watches it.
  func hasMail(at location: String) -> Bool {
    MailRecipients.hasMail(location: location, in: folders.items) || mailCode(at: location) != nil
  }
}
