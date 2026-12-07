import Foundation
import Security
import LocalAuthentication
import EarthwatchCore

/// Stores the 256-bit database/media key in the iOS Keychain (this device only, never synced or backed up).
struct KeychainKeyProvider: KeyProvider {
    let account: String
    init(account: String = "com.zmf.earthwatch.master-key") { self.account = account }

    func keyData() throws -> Data {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 { return data }

        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw VaultError.badKey }
        let key = Data(bytes)
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrAccount as String: account,
                                  kSecValueData as String: key,
                                  // Available after first unlock so the observatory can refresh in the background.
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account] as CFDictionary)
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw VaultError.badKey }
        return key
    }

    func destroy() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account] as CFDictionary)
    }
}

/// Face ID (owner only) with device-passcode fallback.
enum OwnerAuthentication {
    static var biometryName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    /// Returns nil on success, otherwise a message.
    static func authenticate(reason: String = "Unlock EARTHWATCH") async -> String? {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Passcode"
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set on the device (e.g. simulator). The vault is still encrypted at rest.
            return error?.code == LAError.passcodeNotSet.rawValue ? nil : (error?.localizedDescription ?? "Authentication unavailable")
        }
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ok ? nil : "Authentication failed"
        } catch {
            return error.localizedDescription
        }
    }
}
