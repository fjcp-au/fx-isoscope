import Foundation
import MacroHarness
import MacsSharedCore
import MamaProtocol

/// How the Macromail row and screen word the mover's state, and where a message's file is:
/// plain values, so they're testable without a view. The Mac's pane has its own
/// (`MacromailPresentation` in FXMacroscope, which uses AppKit).
struct MacromailPresentation: Equatable {
  enum Tone: Equatable { case running, held, stopped, failed }

  let label: String
  let tone: Tone

  /// The state line: running, held or stopped (or why it failed).
  init(phase: MacromailMonitor.Phase, heldCount: Int) {
    switch phase {
    case .starting, .watching: (label, tone) = ("Running", .running)
    case .holding:
      (label, tone) = (heldCount == 1 ? "1 message held" : "\(heldCount) messages held", .held)
    case .off, .ended: (label, tone) = ("Stopped", .stopped)
    case .exited(let code): (label, tone) = ("Exited (\(code.map(String.init) ?? "signal"))", .failed)
    case .failedToStart: (label, tone) = ("Couldn't start", .failed)
    case .incompatible(let version): (label, tone) = ("Protocol \(version) unsupported", .failed)
    }
  }

  /// "Last delivery 5 minutes ago", or that there has been none since the phone attached.
  static func lastDeliveryText(_ date: Date?, now: Date = .now) -> String {
    guard let date else { return "No delivery since this phone connected" }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.unitsStyle = .full
    return "Last delivery " + formatter.localizedString(for: date, relativeTo: now)
  }

  /// A delivery's two addresses, `CODE/NAME` each (scki's `MailAddressDisplay`, the Mac's
  /// words): the sender's conversation when the header names one, the recipient's, else
  /// `(recipient)`, the microspace's default receiver. `conversations` is the harness's
  /// full list (the `conversations` request with no `location`); with less, a name falls
  /// back to the stamp.
  static func addresses(
    of delivery: Delivery, conversations: [HarnessConversation]
  ) -> (from: MailAddressDisplay, to: MailAddressDisplay) {
    (
      MailAddressDisplay.sender(
        code: delivery.from, conversation: delivery.fromConversation,
        conversations: conversations),
      MailAddressDisplay.recipient(
        code: delivery.to, conversation: delivery.toConversation,
        conversations: conversations, microspace: delivery.toMicrobox)
    )
  }

  /// A delivery's log line: "miha → macs/maha: Backlog summary" (the subject is the
  /// message's first H1). An end the list can't name takes the message's `from-agent` or
  /// `to-agent` header (`CODE/NAME`) when it has one, so a stamp shows only on old mail.
  static func deliveryText(
    _ delivery: Delivery, conversations: [HarnessConversation] = []
  ) -> String {
    let address = addresses(of: delivery, conversations: conversations)
    let from = MailAddressDisplay.text(agentHeader: delivery.fromAgent, fallback: address.from)
    let to = MailAddressDisplay.text(agentHeader: delivery.toAgent, fallback: address.to)
    return "\(from) → \(to)"
      + (delivery.subject.map { ": \($0)" } ?? "")
  }

  /// An urgent message's mark on its log row (`fx-macromail send --urgent`, scki 6.24.1),
  /// drawn red in place of the delivered tick, with the word "Urgent".
  static let urgentSymbol = "exclamationmark.circle.fill"

  /// A delivery row's symbol: the urgent mark for an urgent message, else the green tick.
  static func deliverySymbol(_ delivery: Delivery) -> String {
    delivery.isUrgent ? urgentSymbol : "checkmark.circle"
  }

  /// What a screen reader says for a delivery row: "Urgent, " first for an urgent message,
  /// then the line itself, then its time (`time`, as the row draws it) when given.
  static func deliveryLabel(
    _ delivery: Delivery, conversations: [HarnessConversation] = [], time: String? = nil
  ) -> String {
    (delivery.isUrgent ? "Urgent, " : "") + deliveryText(delivery, conversations: conversations)
      + (time.map { ", " + $0 } ?? "")
  }

  /// One microspace's mailbox in the Mailboxes section: its name, its unread total and its
  /// agent rows (scki's `MailRecipients`), drawn indented under it.
  struct Mailbox: Equatable, Identifiable {
    let id: String  // the box's path
    let title: String
    let unread: Int
    let rows: [MailRecipientRow]
  }

  /// The mailboxes to list: each microspace with a live agent or mail waiting, by name.
  /// Its rows are every live agent (folder and file) with its unread count, the receiver
  /// first, and an inactive one only while mail waits for it (greyed). `conversations` is
  /// the harness's full list; `root`, the macrospace's, matches a location exactly.
  static func mailboxes(
    _ boxes: [Microbox], conversations: [HarnessConversation], root: String?
  ) -> [Mailbox] {
    boxes.compactMap { box -> Mailbox? in
      let rows = MacroHarness.MailRecipients.rows(for: box, conversations: conversations, macrospaceRoot: root)
      guard !rows.isEmpty || box.inbox > 0 else { return nil }
      let title = box.address ?? URL(fileURLWithPath: box.path).lastPathComponent
      return Mailbox(id: box.path, title: title, unread: box.inbox, rows: rows)
    }
    .sorted { $0.title.lowercased() < $1.title.lowercased() }
  }

  /// An agent row's name: `arch/comms`; the receiver is marked by `receiverSymbol`, not
  /// in its words (item 023946).
  static func recipientText(_ row: MailRecipientRow) -> String { row.display.text }

  /// The receiver's mark after its name, the navigation's mail-recipient envelope
  /// (MacsSharedCore's `MailRecipientMark`); the microbox doesn't say whether it was
  /// nominated, so it is the outline.
  static let receiverSymbol = MailRecipientMark.followed.symbol

  /// What a screen reader says for an agent row: `arch/comms, receiver, 2 unread`.
  static func recipientLabel(_ row: MailRecipientRow) -> String {
    recipientText(row) + (row.isReceiver ? ", receiver" : "") + (row.live ? "" : ", not running")
      + (row.unread > 0 ? ", \(row.unread) unread" : "")
  }

  /// A held message's title: its subject, else its file name.
  static func holdTitle(_ hold: Hold) -> String { hold.subject ?? hold.id }

  /// The two addresses a message's file name carries, by the mover's convention
  /// `<timestamp>-<from>-<to>.md`: "20261119055702-arch-isos.md" is arch → isos. A hold
  /// carries no addresses of its own. Nil when the name doesn't follow the convention
  /// (an address with a dash in it makes more than two parts, and can't be told apart).
  static func addresses(inID id: String) -> (from: String, to: String)? {
    let name = id.hasSuffix(".md") ? String(id.dropLast(3)) : id
    let parts = name.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, !parts[0].isEmpty, parts[0].allSatisfy(\.isNumber),
      !parts[1].isEmpty, !parts[2].isEmpty
    else { return nil }
    return (String(parts[1]), String(parts[2]))
  }

  /// A held message's "from → to" line, from its file name; nil when that has none.
  static func holdAddressesText(_ hold: Hold) -> String? {
    addresses(inID: hold.id).map { "\($0.from) → \($0.to)" }
  }

  /// The file a viewer opens for a message, as the harness takes it: the microspace's
  /// location (relative to the macrospace's root; the root itself is `.`) and the path
  /// within it, which starts `.microspace/mail/`.
  struct Target: Equatable {
    let location: String
    let path: String

    /// The same mailbox's `archive/` copy: a recipient files what it has read, and a held
    /// message that went may have been sent after all. Nil for a path that isn't in an
    /// inbox or an outbox.
    var archived: Target? {
      for folder in ["inbox/", "outbox/"] {
        if let range = path.range(of: Self.mailbox + folder) {
          var moved = path
          moved.replaceSubrange(range, with: Self.mailbox + "archive/")
          return Target(location: location, path: moved)
        }
      }
      return nil
    }

    fileprivate static let mailbox = ".microspace/mail/"
  }

  /// Where the mover's absolute `path` is: under the macrospace's `root`, in some
  /// microspace's `.microspace/mail/`. Nil for a path outside the root or outside a mailbox.
  static func target(for path: String, root: String) -> Target? {
    let base = root.hasSuffix("/") ? String(root.dropLast()) : root
    guard path.hasPrefix(base + "/") else { return nil }
    let rest = String(path.dropFirst(base.count + 1))
    if rest.hasPrefix(Target.mailbox) { return Target(location: ".", path: rest) }
    guard let range = rest.range(of: "/" + Target.mailbox) else { return nil }
    let location = String(rest[..<range.lowerBound])
    guard !location.isEmpty else { return nil }
    return Target(location: location, path: String(rest[range.lowerBound...].dropFirst()))
  }
}
