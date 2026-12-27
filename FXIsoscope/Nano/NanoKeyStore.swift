import Foundation
import Security

/// Where the nanoagents' API keys are kept: the Keychain in the app, memory in tests and
/// the demo. A key is a secret: it is never written to a file, a log or the defaults, and
/// nothing reads one back to the screen (Settings only says whether there is one).
@MainActor
protocol NanoKeyStoring {
  func key(for providerID: String) -> String?
  func hasKey(for providerID: String) -> Bool
  /// Keeps the key, replacing any there was; a blank key deletes it. False when the
  /// store refused it (the Keychain's status), so nothing was kept.
  @discardableResult
  func setKey(_ key: String, for providerID: String) -> Bool
  func deleteKey(for providerID: String)
}

extension NanoKeyStoring {
  func hasKey(for providerID: String) -> Bool { key(for: providerID) != nil }
}

/// The keys in the iOS Keychain, one generic-password item per provider. Readable after
/// first unlock, and never synced off this device.
struct NanoKeychain: NanoKeyStoring {
  static let service = "au.fjcp.fx-isoscope.nano"

  func key(for providerID: String) -> String? {
    var query = baseQuery(providerID)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  @discardableResult
  func setKey(_ key: String, for providerID: String) -> Bool {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    deleteKey(for: providerID)
    guard !trimmed.isEmpty else { return true }
    var item = baseQuery(providerID)
    item[kSecValueData as String] = Data(trimmed.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }

  func deleteKey(for providerID: String) {
    SecItemDelete(baseQuery(providerID) as CFDictionary)
  }

  private func baseQuery(_ providerID: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: providerID,
    ]
  }
}

/// Keys kept in memory: the tests', and the demo's (no real key is ever used there).
@MainActor
final class MemoryNanoKeys: NanoKeyStoring {
  private var keys: [String: String]

  init(_ keys: [String: String] = [:]) {
    self.keys = keys
  }

  func key(for providerID: String) -> String? { keys[providerID] }

  @discardableResult
  func setKey(_ key: String, for providerID: String) -> Bool {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    keys[providerID] = trimmed.isEmpty ? nil : trimmed
    return true
  }

  func deleteKey(for providerID: String) { keys[providerID] = nil }
}
