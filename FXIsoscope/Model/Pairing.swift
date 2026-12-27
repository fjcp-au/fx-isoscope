import Foundation
import MacsSharedCore
import Security

/// One paired shared window: where its harness is. The token is a secret, so it lives in
/// the Keychain (`TokenKeychain`), never in the defaults that hold this list.
struct Pairing: Codable, Identifiable, Hashable, Sendable {
  let id: UUID
  var baseURL: URL
  var addedAt: Date
  /// What answered the link when it was paired: always a harness now. Saved, and required
  /// when read, so a pairing with the publish server's kind (or none, from before the
  /// harness path) doesn't decode and is dropped (`PairingStore.load`).
  var kind = Kind.harness
  /// The harness's Mac, from its last `hello`: what groups the shared windows by Mac. Nil
  /// until the harness has answered once.
  var host: HarnessHost? = nil
  /// A harness's macrospace root and whether it's anonymous, from its last `hello`: what a
  /// notification's tap is matched by before the harness has answered this launch.
  var root: String? = nil
  var anonymous: Bool? = nil
  /// Notifications turned off for this harness in Settings (nil is on).
  var notificationsOff: Bool? = nil
  /// The optional requests the harness's last `hello` offered (`features`, sorted): what a
  /// notification's action, run in the background on a client that hears no `hello`
  /// (`HTTPHarnessTransport.once`), checks before it sends one (`dismiss`). Nil until heard.
  var features: [String]? = nil
  /// The macrospace's window colour as its last `hello` gave it (`color`, the Mac's
  /// `[macroscope] color`), kept so the switcher draws it before the harness answers this
  /// launch. Nil with none, or until heard (backlog 20261124013616).
  var color: String? = nil

  /// Whether the harness's last `hello` offered `feature`.
  func offers(_ feature: String) -> Bool { features?.contains(feature) ?? false }

  /// What `color` says: nil when absent, `none` or not a colour (no colour shows).
  var windowColor: WindowColor? {
    guard let color, let parsed = WindowColor.parse(color) else { return nil }
    return parsed
  }

  enum Kind: String, Codable, Sendable {
    /// A shared window's fx-macroharness, spoken to directly.
    case harness
  }

  /// "home-mac.local", for display.
  var hostName: String { baseURL.host ?? baseURL.absoluteString }

  /// The Mac's short name: the host up to its first dot ("home-mac").
  var shortName: String {
    hostName.split(separator: ".").first.map(String.init) ?? hostName
  }
}

/// The paired windows, persisted: the list in user defaults, each token in the Keychain.
@MainActor
struct PairingStore {
  private let defaults: UserDefaults
  private let key = "pairings"

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func load() -> [Pairing] {
    guard let data = defaults.data(forKey: key),
      let entries = try? JSONDecoder().decode([Entry].self, from: data)
    else { return [] }
    return entries.compactMap(\.pairing)
  }

  /// One saved pairing, read on its own: one that doesn't decode (the publish server's)
  /// is left out, not the whole list.
  private struct Entry: Decodable {
    let pairing: Pairing?
    init(from decoder: Decoder) throws {
      pairing = try? Pairing(from: decoder)
    }
  }

  func save(_ pairings: [Pairing]) {
    defaults.set(try? JSONEncoder().encode(pairings), forKey: key)
  }
}

/// Where pairing tokens are kept: the Keychain in the app, memory in tests.
@MainActor
protocol TokenStoring {
  func save(_ token: String, for pairing: UUID)
  func load(for pairing: UUID) -> String?
  func delete(for pairing: UUID)
}

/// Pairing tokens in the iOS Keychain, one generic-password item per pairing. Readable
/// after first unlock, and never synced off this device.
struct TokenKeychain: TokenStoring {
  static let service = "au.fjcp.fx-isoscope.pairing"

  func save(_ token: String, for pairing: UUID) {
    let query = baseQuery(pairing)
    SecItemDelete(query as CFDictionary)
    var item = query
    item[kSecValueData as String] = Data(token.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(item as CFDictionary, nil)
  }

  func load(for pairing: UUID) -> String? {
    var query = baseQuery(pairing)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  func delete(for pairing: UUID) {
    SecItemDelete(baseQuery(pairing) as CFDictionary)
  }

  private func baseQuery(_ pairing: UUID) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: pairing.uuidString,
    ]
  }
}
