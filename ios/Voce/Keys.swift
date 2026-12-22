import Foundation
import Security

// The paired Mac, in this phone's keychain: not in backups restored elsewhere, not in iCloud. It can be read with the phone
// locked, because a call can lose its line in a pocket.
enum Keys {
    private static let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "voce", kSecAttrAccount: "mac"]
    static var mac: Mac? {
        get {
            var out: CFTypeRef?
            guard SecItemCopyMatching(place.merging([kSecReturnData: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let data = out as? Data
            else { return nil }
            return try? JSONDecoder().decode(Mac.self, from: data)
        }
        set {
            SecItemDelete(place as CFDictionary)
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else { return }
            SecItemAdd(place.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }
}
