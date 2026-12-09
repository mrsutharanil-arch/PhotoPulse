import Foundation
import SwiftUI
import Photos

@MainActor
@Observable
final class AppStore {
    static let shared = AppStore()

    var activeNamespace: NamespaceType = .personal
    var isOfficeUnlocked: Bool = false
    var mediaItems: [MediaItemRecord] = []
    var albums: [AlbumRecord] = []
    var rules: [ClassificationRule] = []
    var faceClusters: [FaceClusterRecord] = []
    var autoGroups: [AutoGroupRecord] = []
    var allAccessibleMedia: [MediaItemRecord] = []
    var selectedAutoGroupCategory: AutoGroupCategory? = nil
    var includeAllUnlockedNamespacesInAutoGroups: Bool = true
    var conflicts: [ConflictRecord] = []
    var auditLogs: [AuditLogEntry] = []

    var personalSession: OAuthAccountSession?
    var officeSession: OAuthAccountSession?
    var dlpPolicy: ManagedDLPPolicy = ManagedAppConfigReader.currentPolicy()

    // Search, Filter & Bulk Selection
    var searchQuery: String = ""
    var selectedKindFilter: MediaKind? = nil
    var selectedTagFilter: String? = nil
    var favoritesOnly: Bool = false
    var isSelecting: Bool = false
    var selectedItemIds: Set<UUID> = []

    // Status & Presentation
    var syncMetrics = SyncMetricsSnapshot()
    var isBusy: Bool = false
    var statusBanner: String?
    var activePickerURL: URL?
    var activePickerSessionId: String?
    var isScreenCaptured: Bool = UIScreen.main.isCaptured

    // Internal iPhone Photo Library (PHPhotoLibrary)
    var devicePhotoAuthStatus: PHAuthorizationStatus = PhotoKitBridge.shared.currentAuthorizationStatus()
    var deviceAssets: [DevicePhotoAsset] = []
    var importedLocalAssetIds: Set<String> = []
    var autoSyncNewIPhoneCaptures: Bool = UserDefaults.standard.bool(forKey: "autoSyncNewIPhoneCaptures") {
        didSet {
            UserDefaults.standard.set(autoSyncNewIPhoneCaptures, forKey: "autoSyncNewIPhoneCaptures")
        }
    }

    private let db = EncryptedDatabase.shared
    private let auth = AuthService.shared
    private let sync = SyncEngine.shared
    private let vault = CryptoVault.shared

    private init() {}

    func bootstrap() async {
        do {
            try await db.initialize()
            try await sync.seedInitialDataIfNeeded()
            await refreshSessions()
            await reloadAll()
            await refreshInternalIPhonePhotos()
            startObservingInternalIPhonePhotos()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func startObservingInternalIPhonePhotos() {
        Task {
            for await _ in PhotoKitBridge.shared.libraryChangesStream() {
                await refreshInternalIPhonePhotos()
                if autoSyncNewIPhoneCaptures {
                    await syncNewInternalIPhonePhotos(limit: 10)
                }
            }
        }
    }

    func requestInternalIPhonePhotoAccess() async {
        devicePhotoAuthStatus = await PhotoKitBridge.shared.requestReadWriteAuthorization()
        await refreshInternalIPhonePhotos()
    }

    func refreshInternalIPhonePhotos() async {
        devicePhotoAuthStatus = PhotoKitBridge.shared.currentAuthorizationStatus()
        importedLocalAssetIds = (try? await db.fetchImportedLocalAssetIdentifiers()) ?? []
        if devicePhotoAuthStatus == .authorized || devicePhotoAuthStatus == .limited {
            deviceAssets = PhotoKitBridge.shared.fetchInternalIPhoneAssets(limit: 200)
        } else {
            deviceAssets = []
        }
    }

    func importInternalIPhoneAssets(_ identifiers: [String], explicitNamespace: NamespaceType? = nil) async {
        guard !identifiers.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let count = try await sync.syncInternalIPhoneAssets(
                localIdentifiers: identifiers,
                explicitNamespace: explicitNamespace
            )
            statusBanner = count > 0
                ? "Imported \(count) internal iPhone item(s) with Vision ML grouping."
                : "Selected iPhone photos are already synced in PhotoPulse."
            await reloadAll()
            await refreshInternalIPhonePhotos()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func syncNewInternalIPhonePhotos(limit: Int = 25) async {
        await refreshInternalIPhonePhotos()
        let unsyncedIds = deviceAssets
            .map(\.localIdentifier)
            .filter { !importedLocalAssetIds.contains($0) }
            .prefix(limit)
        guard !unsyncedIds.isEmpty else {
            statusBanner = "All recent iPhone photos are already in PhotoPulse."
            return
        }
        await importInternalIPhoneAssets(Array(unsyncedIds), explicitNamespace: nil)
    }

    func refreshSessions() async {
        personalSession = await auth.savedSession(for: .personal)
        officeSession = await auth.savedSession(for: .office)
        dlpPolicy = ManagedAppConfigReader.currentPolicy()
    }

    func switchNamespace(to target: NamespaceType) async {
        if target == .office && dlpPolicy.enforceOfficeBiometricGate {
            let unlocked = await BiometricGateService.shared.authenticateForOffice()
            guard unlocked else {
                statusBanner = "Face ID / Passcode authentication is required to open the Office vault."
                return
            }
            isOfficeUnlocked = true
        }
        activeNamespace = target
        selectedItemIds.removeAll()
        isSelecting = false
        await reloadMedia()
    }

    func lockOfficeIfNeeded() async {
        await BiometricGateService.shared.lockOffice()
        isOfficeUnlocked = false
        if activeNamespace == .office {
            activeNamespace = .personal
            await reloadMedia()
        }
    }

    func reloadAll() async {
        await reloadMedia()
        albums = (try? await db.fetchAlbums(namespace: activeNamespace)) ?? []
        rules = (try? await db.fetchRules()) ?? []
        faceClusters = (try? await db.fetchFaceClusters(namespace: activeNamespace)) ?? []
        conflicts = (try? await db.fetchUnresolvedConflicts()) ?? []
        auditLogs = (try? await db.fetchAuditLogs(limit: 100)) ?? []
        syncMetrics.conflictsCount = conflicts.count
        syncMetrics.isOffline = await sync.isOffline
    }

    func reloadMedia() async {
        do {
            let fetched = try await db.fetchMediaItems(namespace: activeNamespace, searchQuery: searchQuery, limit: 500)
            mediaItems = fetched.filter { item in
                if let kind = selectedKindFilter, item.kind != kind { return false }
                if let tag = selectedTagFilter, !item.tags.contains(tag) { return false }
                if favoritesOnly && !item.isFavorite { return false }
                return true
            }
            albums = (try? await db.fetchAlbums(namespace: activeNamespace)) ?? []
            faceClusters = (try? await db.fetchFaceClusters(namespace: activeNamespace)) ?? []
            await rebuildAutoGroups()
            syncMetrics.pendingUploads = mediaItems.filter { $0.syncState == .pendingUpload || $0.syncState == .failed }.count
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func rebuildAutoGroups() async {
        let canIncludeOffice = !dlpPolicy.enforceOfficeBiometricGate || isOfficeUnlocked || activeNamespace == .office
        let allItems = (try? await db.fetchMediaItems(namespace: nil, limit: 1000)) ?? mediaItems
        let scopedItems: [MediaItemRecord]
        if includeAllUnlockedNamespacesInAutoGroups {
            scopedItems = allItems.filter { $0.namespace != .office || canIncludeOffice }
        } else {
            scopedItems = mediaItems
        }
        allAccessibleMedia = scopedItems

        let allClusters = (try? await db.fetchFaceClusters(namespace: nil)) ?? faceClusters
        let scopedClusters = allClusters.filter { $0.namespace != .office || canIncludeOffice }
        autoGroups = AutoGroupingEngine.buildAllGroups(items: scopedItems, faceClusters: scopedClusters)
    }

    func items(for group: AutoGroupRecord) -> [MediaItemRecord] {
        let idSet = Set(group.mediaItemIds)
        return allAccessibleMedia.filter { idSet.contains($0.id) }
    }

    func renameFaceCluster(_ cluster: FaceClusterRecord, newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = cluster
        updated.displayName = trimmed
        try? await db.upsertFaceCluster(updated)
        await reloadAll()
    }

    func saveAutoGroupAsAlbum(_ group: AutoGroupRecord) async {
        let targetNS: NamespaceType = activeNamespace == .office ? .office : .personal
        let album = AlbumRecord(
            id: UUID(),
            namespace: targetNS,
            googleAlbumId: nil,
            title: group.title,
            isSmart: false,
            smartTagFilter: nil,
            coverMediaId: group.coverItem?.id,
            mediaIds: group.mediaItemIds,
            officeRole: .owner,
            updatedAt: Date(),
            remoteVersion: 1
        )
        try? await db.upsertAlbum(album)
        statusBanner = "Saved '\(group.title)' as an album."
        await reloadAll()
    }

    var allAvailableTags: [String] {
        Array(Set(mediaItems.flatMap(\.tags))).sorted()
    }

    var shortsInActiveNamespace: [MediaItemRecord] {
        mediaItems.filter { $0.kind == .shortVideo }
    }

    // MARK: - Actions

    func importLocalAssets(_ assets: [SystemPhotoPickerSheet.PickedLocalAsset]) async {
        isBusy = true
        defer { isBusy = false }
        var count = 0
        for asset in assets {
            defer { try? FileManager.default.removeItem(at: asset.tempFileURL) }
            do {
                if asset.kind == .shortVideo {
                    _ = try await sync.ingestVideoFile(
                        url: asset.tempFileURL,
                        filename: asset.filename,
                        explicitNamespace: activeNamespace == .review ? nil : activeNamespace
                    )
                } else {
                    let data = try Data(contentsOf: asset.tempFileURL)
                    _ = try await sync.ingestMediaData(
                        data,
                        filename: asset.filename,
                        kind: asset.kind,
                        explicitNamespace: activeNamespace == .review ? nil : activeNamespace,
                        localAssetIdentifier: asset.localIdentifier
                    )
                }
                count += 1
            } catch {
                statusBanner = error.localizedDescription
            }
        }
        statusBanner = "Encrypted & indexed \(count) item(s) with Vision ML."
        await reloadAll()
    }

    func startGooglePickerImport() async {
        let targetNS: NamespaceType = activeNamespace == .office ? .office : .personal
        isBusy = true
        defer { isBusy = false }
        do {
            let (session, isDemo) = try await sync.startGooglePickerSession(for: targetNS)
            if isDemo {
                let imported = try await sync.completeGooglePickerImport(sessionId: session.id, namespace: targetNS)
                statusBanner = "Imported \(imported) items from Google Photos Picker (Sandbox) & ran OCR classification."
                await reloadAll()
            } else {
                activePickerSessionId = session.id
                activePickerURL = URL(string: session.pickerUri)
            }
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func finishWebPickerSession() async {
        guard let sessionId = activePickerSessionId else { return }
        activePickerURL = nil
        activePickerSessionId = nil
        let targetNS: NamespaceType = activeNamespace == .office ? .office : .personal
        isBusy = true
        defer { isBusy = false }
        do {
            let count = try await sync.completeGooglePickerImport(sessionId: sessionId, namespace: targetNS)
            statusBanner = "Imported \(count) Google Photos item(s)."
            await reloadAll()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func syncNow() async {
        isBusy = true
        defer { isBusy = false }
        let targetNS: NamespaceType = activeNamespace == .office ? .office : .personal
        let uploaded = await sync.flushPendingUploads(namespace: targetNS)
        try? await sync.runDeltaSync(namespace: targetNS)
        syncMetrics.lastDeltaSyncAt = Date()
        statusBanner = uploaded > 0
            ? "Resumable upload synced \(uploaded) item(s) to Google Photos."
            : "Delta sync completed."
        await reloadAll()
    }

    func toggleFavorite(_ item: MediaItemRecord) async {
        var updated = item
        updated.isFavorite.toggle()
        updated.updatedAt = Date()
        try? await db.upsertMediaItem(updated)
        await reloadMedia()
    }

    func addTag(_ tag: String, to item: MediaItemRecord) async {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        var updated = item
        if !updated.tags.contains(cleaned) {
            updated.tags.append(cleaned)
            updated.tags.sort()
            updated.updatedAt = Date()
            try? await db.upsertMediaItem(updated)
            await reloadMedia()
        }
    }

    func moveItem(_ item: MediaItemRecord, to target: NamespaceType) async {
        do {
            _ = try await sync.moveMediaItem(item, to: target)
            statusBanner = "Moved '\(item.title)' to \(target.displayName)."
            await reloadAll()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func bulkMoveSelected(to target: NamespaceType) async {
        let targets = mediaItems.filter { selectedItemIds.contains($0.id) }
        var moved = 0
        for item in targets {
            do {
                _ = try await sync.moveMediaItem(item, to: target)
                moved += 1
            } catch {
                statusBanner = error.localizedDescription
                break
            }
        }
        selectedItemIds.removeAll()
        isSelecting = false
        if moved > 0 {
            statusBanner = "Moved \(moved) item(s) to \(target.displayName)."
        }
        await reloadAll()
    }

    func bulkAddTag(_ tag: String) async {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        for item in mediaItems where selectedItemIds.contains(item.id) {
            await addTag(cleaned, to: item)
        }
        selectedItemIds.removeAll()
        isSelecting = false
    }

    func bulkDeleteSelected() async {
        for item in mediaItems where selectedItemIds.contains(item.id) {
            await vault.deleteEncryptedFile(relativePath: item.encryptedFileRelativePath)
            await vault.deleteEncryptedFile(relativePath: item.encryptedThumbRelativePath)
            try? await db.deleteMediaItem(id: item.id)
        }
        selectedItemIds.removeAll()
        isSelecting = false
        await reloadAll()
    }

    func createAlbum(title: String, isSmart: Bool, smartTag: String?) async {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let targetNS: NamespaceType = activeNamespace == .office ? .office : .personal
        let album = AlbumRecord(
            id: UUID(),
            namespace: targetNS,
            googleAlbumId: nil,
            title: cleaned,
            isSmart: isSmart,
            smartTagFilter: smartTag,
            coverMediaId: mediaItems.first?.id,
            mediaIds: isSmart ? [] : Array(selectedItemIds),
            officeRole: .owner,
            updatedAt: Date(),
            remoteVersion: 1
        )
        try? await db.upsertAlbum(album)
        await reloadAll()
    }

    func saveRule(_ rule: ClassificationRule) async {
        try? await db.upsertRule(rule)
        await reloadAll()
    }

    func resolveConflict(_ conflict: ConflictRecord, chooseLocalTitle: Bool) async {
        var resolved = conflict
        resolved.isResolved = true
        try? await db.upsertConflict(resolved)
        _ = try? await db.appendAuditLog(
            actorId: "user",
            deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios",
            namespace: activeNamespace,
            action: "RESOLVE_CONFLICT",
            targetId: conflict.id.uuidString,
            details: chooseLocalTitle ? "Kept local title '\(conflict.localTitle)'" : "Accepted remote title '\(conflict.remoteTitle)'"
        )
        statusBanner = "Conflict resolved."
        await reloadAll()
    }

    func exportDSARJSON() async -> URL? {
        guard let data = try? await db.exportDSARPackage() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoPulse_DSAR_Export.json")
        try? data.write(to: url)
        return url
    }

    func cryptographicErase(namespace: NamespaceType) async {
        await vault.destroyNamespaceKeyAndFiles(namespace)
        try? await db.wipeNamespaceData(namespace)
        await auth.revokeAndSignOut(namespace: namespace)
        _ = try? await db.appendAuditLog(
            actorId: "user",
            deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios",
            namespace: namespace,
            action: "CRYPTOGRAPHIC_ERASURE",
            targetId: namespace.rawValue,
            details: "Destroyed DEK, wiped SQLite rows, and revoked OAuth token"
        )
        statusBanner = "Cryptographically erased \(namespace.displayName) vault."
        await refreshSessions()
        await reloadAll()
    }
}
