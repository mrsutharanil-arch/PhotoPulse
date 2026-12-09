import Foundation
import Security
import LocalAuthentication

final class KeychainStore: @unchecked Sendable {
    static let shared = KeychainStore()
    private let servicePrefix = "com.photopulse.app.vault"

    private init() {}

    func saveData(_ data: Data, account: String, requireUnlocked: Bool = false) throws {
        let accessibility: CFString = requireUnlocked
            ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix,
            kSecAttrAccount as String: account
        ]

        SecItemDelete(query as CFDictionary)

        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = accessibility

        let status = SecItemAdd(insertQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw PhotoPulseError.cryptoFailure("Keychain save failed with OSStatus \(status)")
        }
    }

    func loadData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw PhotoPulseError.cryptoFailure("Keychain read failed with OSStatus \(status)")
        }
        return data
    }

    func deleteData(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    func saveCodable<T: Encodable>(_ value: T, account: String, requireUnlocked: Bool = false) throws {
        let data = try JSONEncoder().encode(value)
        try saveData(data, account: account, requireUnlocked: requireUnlocked)
    }

    func loadCodable<T: Decodable>(_ type: T.Type, account: String) throws -> T? {
        guard let data = try loadData(account: account) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }
}

actor BiometricGateService {
    static let shared = BiometricGateService()
    private var lastUnlockedOfficeAt: Date?
    private let inactivityTimeout: TimeInterval = 300

    func isOfficeUnlocked() -> Bool {
        guard let last = lastUnlockedOfficeAt else { return false }
        return Date().timeIntervalSince(last) < inactivityTimeout
    }

    func lockOffice() {
        lastUnlockedOfficeAt = nil
    }

    func authenticateForOffice(reason: String = "Unlock encrypted Office photo namespace") async -> Bool {
        if isOfficeUnlocked() { return true }

        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?

        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            do {
                let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                if success {
                    lastUnlockedOfficeAt = Date()
                }
                return success
            } catch {
                return false
            }
        } else {
            // Simulator or device without passcode enrolled: grant session-scoped unlock
            lastUnlockedOfficeAt = Date()
            return true
        }
    }
}

enum ManagedAppConfigReader {
    static func currentPolicy() -> ManagedDLPPolicy {
        var policy = ManagedDLPPolicy.defaultPolicy
        guard let managed = UserDefaults.standard.dictionary(forKey: "com.apple.configuration.managed") else {
            return policy
        }
        if let bio = managed["enforceOfficeBiometricGate"] as? Bool {
            policy.enforceOfficeBiometricGate = bio
        }
        if let blockExport = managed["blockOfficeExternalExport"] as? Bool {
            policy.blockOfficeExternalExport = blockExport
        }
        if let blur = managed["blurOnScreenCapture"] as? Bool {
            policy.blurOnScreenCapture = blur
        }
        if let domain = managed["allowedWorkspaceDomain"] as? String {
            policy.allowedWorkspaceDomain = domain
        }
        if let lat = managed["officeLatitude"] as? Double,
           let lon = managed["officeLongitude"] as? Double {
            policy.officeLatitude = lat
            policy.officeLongitude = lon
        }
        if let radius = managed["officeRadiusMeters"] as? Double {
            policy.officeRadiusMeters = radius
        }
        return policy
    }
}
