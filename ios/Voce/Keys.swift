import Foundation
import LocalAuthentication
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

// The Mac's password, for opening its lock screen from here. iOS gives it only after Face ID (or Touch ID), keeps it in this
// phone alone, out of backups and of iCloud, and throws it away when a face or a finger is added or the passcode is removed.
enum Password {
    private static let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "voce", kSecAttrAccount: "password"]

    // Why Face ID cannot even be asked for, in words for the owner.
    static var obstacle: String? {
        var error: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return nil }
        switch LAError.Code(rawValue: error?.code ?? 0) {
        case .biometryLockout: return "Face ID è sospeso. Blocca il telefono, sbloccalo con il codice e riprova."
        case .biometryNotEnrolled, .passcodeNotSet: return "Servono Face ID e un codice di blocco attivi su questo telefono."
        default: return "Voce non può usare Face ID.\nSi accende in Impostazioni › App › Voce."
        }
    }
    static var kept: Bool {
        let quiet = LAContext()
        quiet.interactionNotAllowed = true          // only to know: Face ID does not start
        let status = SecItemCopyMatching(place.merging([kSecReturnData: true, kSecUseAuthenticationContext: quiet]) { $1 } as CFDictionary, nil)
        return status == errSecInteractionNotAllowed || status == errSecSuccess
    }
    static func keep(_ text: String) -> Bool {
        forget()
        guard let lock = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else { return false }
        return SecItemAdd(place.merging([kSecValueData: Data(text.utf8), kSecAttrAccessControl: lock]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
    static func forget() { SecItemDelete(place as CFDictionary) }
    // iOS waits for the face on the thread that asks.
    static func read() async -> Data? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let face = LAContext()
                face.localizedReason = "Per sbloccare il Mac."
                var out: CFTypeRef?
                let query = place.merging([kSecReturnData: true, kSecUseAuthenticationContext: face]) { $1 }
                done.resume(returning: SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil)
            }
        }
    }
}
