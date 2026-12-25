import Foundation
import Security

protocol WalletKeyStorage: Actor {
    func load() throws -> String?
    func save(_ key: String) throws
    func remove() throws
}

/// SecItem calls can block for Keychain authorization. Keep them off the UI actor.
/// The locally signed Mac app uses the user's local keychain and its default app ACL.
actor WalletKeychain: WalletKeyStorage {
    private let service: String
    init(service: String = "dev.darkbloom.control.wallet") { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "inference-key",
         kSecAttrSynchronizable as String: false]
    }

    private enum Failure: Error { case inaccessible }

    func load() throws -> String? {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let key = String(data: bytes, encoding: .utf8) else { throw Failure.inaccessible }
        return key
    }

    func save(_ key: String) throws {
        // Never silently replace an existing item. Switching accounts requires Disconnect.
        var item = query
        item[kSecAttrLabel as String] = "BloomBar Wallet"
        item[kSecValueData as String] = Data(key.utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.inaccessible }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.inaccessible }
    }
}
