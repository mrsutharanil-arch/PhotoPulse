import Foundation
import CryptoKit

actor CryptoVault {
    static let shared = CryptoVault()

    private let keychain = KeychainStore.shared
    private let fileManager = FileManager.default
    private var cachedKeys: [NamespaceType: SymmetricKey] = [:]

    private var vaultRootURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PhotoPulseVault", isDirectory: true)
    }

    init() {
        Task {
            await ensureVaultDirectories()
        }
    }

    func ensureVaultDirectories() {
        for ns in NamespaceType.allCases {
            for sub in ["originals", "thumbs", "shorts"] {
                let dir = vaultRootURL
                    .appendingPathComponent(ns.rawValue, isDirectory: true)
                    .appendingPathComponent(sub, isDirectory: true)
                if !fileManager.fileExists(atPath: dir.path) {
                    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                var mutableDir = dir
                try? mutableDir.setResourceValues(resourceValues)
            }
        }
    }

    func key(for namespace: NamespaceType) throws -> SymmetricKey {
        if let existing = cachedKeys[namespace] {
            return existing
        }
        let account = "dek.\(namespace.rawValue)"
        if let rawKeyData = try keychain.loadData(account: account) {
            let key = SymmetricKey(data: rawKeyData)
            cachedKeys[namespace] = key
            return key
        }
        let newKey = SymmetricKey(size: .bits256)
        let rawData = newKey.withUnsafeBytes { Data($0) }
        try keychain.saveData(rawData, account: account, requireUnlocked: namespace == .office)
        cachedKeys[namespace] = newKey
        return newKey
    }

    func encryptAndStore(
        plaintext: Data,
        namespace: NamespaceType,
        subfolder: String,
        filename: String
    ) throws -> (relativePath: String, sha256: String) {
        ensureVaultDirectories()
        let symKey = try key(for: namespace)
        let sealed = try AES.GCM.seal(plaintext, using: symKey)
        guard let combined = sealed.combined else {
            throw PhotoPulseError.cryptoFailure("Failed to serialize AES-GCM sealed box")
        }

        let relativePath = "\(namespace.rawValue)/\(subfolder)/\(filename).enc"
        let targetURL = vaultRootURL.appendingPathComponent(relativePath)
        try combined.write(to: targetURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = targetURL
        try? mutableURL.setResourceValues(values)

        let digest = SHA256.hash(data: plaintext).map { String(format: "%02x", $0) }.joined()
        return (relativePath, digest)
    }

    func decryptData(relativePath: String, namespace: NamespaceType) throws -> Data {
        let url = vaultRootURL.appendingPathComponent(relativePath)
        let encrypted = try Data(contentsOf: url)
        let symKey = try key(for: namespace)
        let box = try AES.GCM.SealedBox(combined: encrypted)
        return try AES.GCM.open(box, using: symKey)
    }

    func encryptFileURL(
        sourceURL: URL,
        namespace: NamespaceType,
        subfolder: String,
        filename: String
    ) throws -> (relativePath: String, sha256: String, byteSize: Int64) {
        let data = try Data(contentsOf: sourceURL)
        let (relPath, digest) = try encryptAndStore(
            plaintext: data,
            namespace: namespace,
            subfolder: subfolder,
            filename: filename
        )
        return (relPath, digest, Int64(data.count))
    }

    func decryptToTemporaryURL(
        relativePath: String,
        namespace: NamespaceType,
        fileExtension: String
    ) throws -> URL {
        let plaintext = try decryptData(relativePath: relativePath, namespace: namespace)
        let tempURL = fileManager.temporaryDirectory
            .appendingPathComponent("pp_\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        try plaintext.write(to: tempURL, options: .atomic)
        return tempURL
    }

    func moveEncryptedItem(
        fromRelativePath: String,
        fromNamespace: NamespaceType,
        toNamespace: NamespaceType,
        subfolder: String,
        newFilename: String
    ) throws -> String {
        let plaintext = try decryptData(relativePath: fromRelativePath, namespace: fromNamespace)
        let (newRelPath, _) = try encryptAndStore(
            plaintext: plaintext,
            namespace: toNamespace,
            subfolder: subfolder,
            filename: newFilename
        )
        deleteEncryptedFile(relativePath: fromRelativePath)
        return newRelPath
    }

    func deleteEncryptedFile(relativePath: String?) {
        guard let relativePath else { return }
        let url = vaultRootURL.appendingPathComponent(relativePath)
        try? fileManager.removeItem(at: url)
    }

    /// Cryptographic erasure for GDPR/CCPA Right to Erasure
    func destroyNamespaceKeyAndFiles(_ namespace: NamespaceType) {
        cachedKeys.removeValue(forKey: namespace)
        keychain.deleteData(account: "dek.\(namespace.rawValue)")
        let dir = vaultRootURL.appendingPathComponent(namespace.rawValue, isDirectory: true)
        try? fileManager.removeItem(at: dir)
        ensureVaultDirectories()
    }

    static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
