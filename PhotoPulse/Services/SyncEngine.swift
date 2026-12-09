import Foundation
import Network
import BackgroundTasks
import UIKit

actor SyncEngine {
    static let shared = SyncEngine()

    static let deltaSyncTaskIdentifier = "com.photopulse.app.sync.delta"
    static let mlIndexingTaskIdentifier = "com.photopulse.app.ml.indexing"

    private let auth = AuthService.shared
    private let google = GooglePhotosClient.shared
    private let vault = CryptoVault.shared
    private let db = EncryptedDatabase.shared
    private let pipeline = MediaPipeline.shared
    private let ml = MLClassifierService.shared

    private let monitor = NWPathMonitor()
    private(set) var isOffline: Bool = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { await self?.setOffline(offline) }
        }
        monitor.start(queue: DispatchQueue(label: "com.photopulse.network.monitor"))
    }

    private func setOffline(_ offline: Bool) {
        self.isOffline = offline
    }

    nonisolated static func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: deltaSyncTaskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                try? await SyncEngine.shared.runDeltaSync(namespace: .personal)
                refreshTask.setTaskCompleted(success: true)
                Self.scheduleDeltaSync()
            }
            refreshTask.expirationHandler = { work.cancel() }
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: mlIndexingTaskIdentifier, using: nil) { task in
            guard let procTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                await SyncEngine.shared.flushPendingUploads(namespace: .personal)
                procTask.setTaskCompleted(success: true)
                Self.scheduleMLProcessing()
            }
            procTask.expirationHandler = { work.cancel() }
        }
    }

    nonisolated static func scheduleDeltaSync() {
        let req = BGAppRefreshTaskRequest(identifier: deltaSyncTaskIdentifier)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 3600 * 2)
        try? BGTaskScheduler.shared.submit(req)
    }

    nonisolated static func scheduleMLProcessing() {
        let req = BGProcessingTaskRequest(identifier: mlIndexingTaskIdentifier)
        req.requiresExternalPower = true
        req.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(req)
    }

    // MARK: - Seed Initial Workspace

    func seedInitialDataIfNeeded() async throws {
        let existingRules = try await db.fetchRules()
        if existingRules.isEmpty {
            for rule in MLClassifierService.defaultRules() {
                try await db.upsertRule(rule)
            }
        }

        let existingMedia = try await db.fetchMediaItems(namespace: nil, limit: 1)
        guard existingMedia.isEmpty else { return }

        if await auth.savedSession(for: .personal) == nil {
            _ = try await auth.signInDemo(namespace: .personal)
        }
        if await auth.savedSession(for: .office) == nil {
            _ = try await auth.signInDemo(namespace: .office)
        }

        // Seed 1 Personal Photo, 1 Office Whiteboard HEIC, 1 Personal Short, 1 Office Short
        let personalData = MockGooglePhotosTransport.renderSyntheticJPEG(
            title: "Yosemite Valley\nSummer Hike 2026",
            accent: .systemTeal
        )
        _ = try await ingestMediaData(
            personalData,
            filename: "Yosemite_Trail.jpg",
            kind: .photo,
            explicitNamespace: .personal,
            extraTags: ["travel", "nature"],
            placeName: "Yosemite Valley, CA"
        )

        let officeData = MockGooglePhotosTransport.renderSyntheticJPEG(
            title: "CONFIDENTIAL Q4 SPRINT\nMicroservices Diagram\nNDA Internal Only",
            accent: .systemIndigo
        )
        _ = try await ingestMediaData(
            officeData,
            filename: "Q4_Architecture_Board.heic",
            kind: .heic,
            explicitNamespace: nil, // Auto-routed by OCR rule -> .office
            extraTags: ["architecture"],
            placeName: "San Francisco HQ"
        )

        if let personalShortURL = try? await pipeline.generateSampleShortVideo(title: "Coastal Drone Short", durationSeconds: 5.0, accent: .systemOrange) {
            _ = try? await ingestVideoFile(
                url: personalShortURL,
                filename: "Coastal_Drone_Short.mp4",
                explicitNamespace: .personal,
                extraTags: ["drone", "short"]
            )
            try? FileManager.default.removeItem(at: personalShortURL)
        }

        if let officeShortURL = try? await pipeline.generateSampleShortVideo(title: "Product Demo Clip", durationSeconds: 5.0, accent: .systemPurple) {
            _ = try? await ingestVideoFile(
                url: officeShortURL,
                filename: "Product_Demo_Short.mp4",
                explicitNamespace: .office,
                extraTags: ["demo", "release"]
            )
            try? FileManager.default.removeItem(at: officeShortURL)
        }

        // Seed Albums & 1 Sample Conflict
        let personalItems = try await db.fetchMediaItems(namespace: .personal)
        let officeItems = try await db.fetchMediaItems(namespace: .office)

        try await db.upsertAlbum(AlbumRecord(
            id: UUID(),
            namespace: .personal,
            googleAlbumId: "gp_album_demo_1",
            title: "Summer Escapes",
            isSmart: false,
            smartTagFilter: nil,
            coverMediaId: personalItems.first?.id,
            mediaIds: personalItems.map(\.id),
            officeRole: .owner,
            updatedAt: Date(),
            remoteVersion: 1
        ))

        try await db.upsertAlbum(AlbumRecord(
            id: UUID(),
            namespace: .office,
            googleAlbumId: nil,
            title: "Q4 Engineering Offsite",
            isSmart: false,
            smartTagFilter: nil,
            coverMediaId: officeItems.first?.id,
            mediaIds: officeItems.map(\.id),
            officeRole: .admin,
            updatedAt: Date(),
            remoteVersion: 2
        ))

        try await db.upsertAlbum(AlbumRecord(
            id: UUID(),
            namespace: .office,
            googleAlbumId: nil,
            title: "Smart: Receipts & Docs",
            isSmart: true,
            smartTagFilter: "document",
            coverMediaId: officeItems.first?.id,
            mediaIds: [],
            officeRole: .viewer,
            updatedAt: Date(),
            remoteVersion: 1
        ))

        try await db.upsertConflict(ConflictRecord(
            id: UUID(),
            entityKind: .album,
            entityId: UUID(),
            title: "Q4 Engineering Offsite",
            localSummary: "Local: Renamed to 'Q4 Architecture Review' (+2 photos)",
            remoteSummary: "Remote: Renamed to 'Q4 Engineering Offsite' (+1 photo)",
            localTitle: "Q4 Architecture Review",
            remoteTitle: "Q4 Engineering Offsite",
            detectedAt: Date(),
            isResolved: false
        ))
    }

    // MARK: - Ingestion (Photo / HEIC / Short Video)

    func ingestMediaData(
        _ data: Data,
        filename: String,
        kind: MediaKind,
        explicitNamespace: NamespaceType?,
        extraTags: [String] = [],
        placeName: String? = nil,
        googleMediaId: String? = nil,
        localAssetIdentifier: String? = nil,
        capturedAt: Date = Date(),
        fallbackLatitude: Double? = nil,
        fallbackLongitude: Double? = nil
    ) async throws -> MediaItemRecord {
        let itemId = UUID()
        var metadata = await pipeline.extractImageMetadata(from: data, filename: filename)
        metadata.placeName = placeName
        if metadata.latitude == nil { metadata.latitude = fallbackLatitude }
        if metadata.longitude == nil { metadata.longitude = fallbackLongitude }

        let analysis = await ml.analyzeImage(data: data)
        let rules = try await db.fetchRules()
        let policy = ManagedAppConfigReader.currentPolicy()

        let decision = await ml.evaluateRules(
            ocrText: analysis.ocrText,
            contentTags: analysis.contentTags,
            capturedAt: capturedAt,
            latitude: metadata.latitude,
            longitude: metadata.longitude,
            explicitNamespace: explicitNamespace,
            rules: rules,
            policy: policy
        )

        let targetNS = decision.targetNamespace
        let storedOriginal = try await vault.encryptAndStore(
            plaintext: data,
            namespace: targetNS,
            subfolder: "originals",
            filename: itemId.uuidString
        )

        var thumbPath: String?
        if let thumbData = await pipeline.generateThumbnailData(from: data) {
            let storedThumb = try await vault.encryptAndStore(
                plaintext: thumbData,
                namespace: targetNS,
                subfolder: "thumbs",
                filename: "\(itemId.uuidString)_thumb"
            )
            thumbPath = storedThumb.relativePath
        }

        let faceClusterIds = await ml.assignFaceClusters(
            prints: analysis.faceFeaturePrints,
            namespace: targetNS,
            mediaId: itemId,
            database: db
        )

        let mergedTags = Array(Set(decision.suggestedTags + extraTags)).sorted()
        let record = MediaItemRecord(
            id: itemId,
            namespace: targetNS,
            googleMediaId: googleMediaId,
            localAssetIdentifier: localAssetIdentifier,
            kind: kind,
            title: filename,
            caption: decision.matchedRuleNames.isEmpty ? "" : "Matched: \(decision.matchedRuleNames.joined(separator: ", "))",
            sha256: storedOriginal.sha256,
            byteSize: Int64(data.count),
            capturedAt: capturedAt,
            updatedAt: Date(),
            syncState: googleMediaId == nil ? .pendingUpload : .synced,
            classificationState: decision.state,
            classificationConfidence: decision.confidence,
            tags: mergedTags,
            ocrText: analysis.ocrText,
            faceClusterIds: faceClusterIds,
            encryptedFileRelativePath: storedOriginal.relativePath,
            encryptedThumbRelativePath: thumbPath,
            metadata: metadata,
            remoteVersion: 1,
            isFavorite: false
        )

        try await db.upsertMediaItem(record)
        _ = try? await db.appendAuditLog(
            actorId: currentActor(for: targetNS),
            deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios-device",
            namespace: targetNS,
            action: "INGEST_MEDIA",
            targetId: record.id.uuidString,
            details: "\(kind.rawValue) (\(filename)) -> \(targetNS.rawValue) [\(decision.state.rawValue)]"
        )
        return record
    }

    func ingestVideoFile(
        url: URL,
        filename: String,
        explicitNamespace: NamespaceType?,
        extraTags: [String] = [],
        localAssetIdentifier: String? = nil,
        capturedAt: Date = Date(),
        latitude: Double? = nil,
        longitude: Double? = nil
    ) async throws -> MediaItemRecord {
        let itemId = UUID()
        let targetNS = explicitNamespace ?? .personal
        var (meta, thumbData) = await pipeline.extractVideoMetadata(from: url, filename: filename)
        if meta.latitude == nil { meta.latitude = latitude }
        if meta.longitude == nil { meta.longitude = longitude }

        let stored = try await vault.encryptFileURL(
            sourceURL: url,
            namespace: targetNS,
            subfolder: "shorts",
            filename: itemId.uuidString
        )

        var thumbPath: String?
        if let thumbData {
            let storedThumb = try await vault.encryptAndStore(
                plaintext: thumbData,
                namespace: targetNS,
                subfolder: "thumbs",
                filename: "\(itemId.uuidString)_thumb"
            )
            thumbPath = storedThumb.relativePath
        }

        let record = MediaItemRecord(
            id: itemId,
            namespace: targetNS,
            googleMediaId: nil,
            localAssetIdentifier: localAssetIdentifier,
            kind: .shortVideo,
            title: filename,
            caption: "Short Video Clip",
            sha256: stored.sha256,
            byteSize: stored.byteSize,
            capturedAt: capturedAt,
            updatedAt: Date(),
            syncState: .pendingUpload,
            classificationState: explicitNamespace != nil ? .userConfirmed : .autoAssigned,
            classificationConfidence: 0.95,
            tags: Array(Set(["short", "video"] + extraTags)).sorted(),
            ocrText: "",
            faceClusterIds: [],
            encryptedFileRelativePath: stored.relativePath,
            encryptedThumbRelativePath: thumbPath,
            metadata: meta,
            remoteVersion: 1,
            isFavorite: false
        )

        try await db.upsertMediaItem(record)
        _ = try? await db.appendAuditLog(
            actorId: currentActor(for: targetNS),
            deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios-device",
            namespace: targetNS,
            action: "INGEST_SHORT",
            targetId: record.id.uuidString,
            details: "Short (\(filename), \(String(format: "%.1fs", meta.durationSeconds ?? 0)))"
        )
        return record
    }

    // MARK: - Internal iPhone Photo Library Sync

    func syncInternalIPhoneAssets(
        localIdentifiers: [String],
        explicitNamespace: NamespaceType?
    ) async throws -> Int {
        let alreadyImported = (try? await db.fetchImportedLocalAssetIdentifiers()) ?? []
        var imported = 0

        for identifier in localIdentifiers where !alreadyImported.contains(identifier) {
            let (tempURL, info) = try await PhotoKitBridge.shared.exportOriginalAssetToTempFile(localIdentifier: identifier)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            if info.kind == .shortVideo {
                _ = try await ingestVideoFile(
                    url: tempURL,
                    filename: info.filename,
                    explicitNamespace: explicitNamespace,
                    extraTags: ["iphone-library"],
                    localAssetIdentifier: info.localIdentifier,
                    capturedAt: info.creationDate,
                    latitude: info.latitude,
                    longitude: info.longitude
                )
            } else {
                let data = try Data(contentsOf: tempURL)
                _ = try await ingestMediaData(
                    data,
                    filename: info.filename,
                    kind: info.kind,
                    explicitNamespace: explicitNamespace,
                    extraTags: ["iphone-library"],
                    googleMediaId: nil,
                    localAssetIdentifier: info.localIdentifier,
                    capturedAt: info.creationDate,
                    fallbackLatitude: info.latitude,
                    fallbackLongitude: info.longitude
                )
            }
            imported += 1
        }
        return imported
    }

    // MARK: - Google Photos Picker Import & Resumable Library Sync

    func startGooglePickerSession(for namespace: NamespaceType) async throws -> (session: PickerSessionResponse, isDemo: Bool) {
        let session: OAuthAccountSession
        if let savedSession = await auth.savedSession(for: namespace) {
            session = savedSession
        } else {
            session = try await auth.signInDemo(namespace: namespace)
        }
        let token = try await auth.validAccessToken(for: namespace)
        let pickerSession = try await google.createPickerSession(token: token, isDemo: session.isDemoSession)
        return (pickerSession, session.isDemoSession)
    }

    func completeGooglePickerImport(sessionId: String, namespace: NamespaceType) async throws -> Int {
        guard let session = await auth.savedSession(for: namespace) else {
            throw PhotoPulseError.unauthorized("Sign in required")
        }
        let token = try await auth.validAccessToken(for: namespace)

        // Poll session up to 5 times with jittered delay if user just returned
        for attempt in 0..<5 {
            let status = try await google.getPickerSession(sessionId: sessionId, token: token, isDemo: session.isDemoSession)
            if status.mediaItemsSet == true { break }
            let delay = ExponentialBackoff.delay(attempt: attempt, base: 1.0, cap: 5.0)
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }

        let picked = try await google.listAllPickedMediaItems(sessionId: sessionId, token: token, isDemo: session.isDemoSession)
        var importedCount = 0

        for dto in picked {
            guard let mediaFile = dto.mediaFile else { continue }
            let isVideo = (dto.type == "VIDEO") || mediaFile.mimeType.hasPrefix("video/")
            let bytes = try await google.downloadMediaBytes(
                baseUrl: mediaFile.baseUrl,
                isVideo: isVideo,
                token: token,
                isDemo: session.isDemoSession
            )

            let fname = mediaFile.filename ?? "GoogleImport_\(dto.id).jpg"
            if isVideo {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
                try bytes.write(to: tmp)
                _ = try await ingestVideoFile(url: tmp, filename: fname, explicitNamespace: nil, extraTags: ["google-picker"])
                try? FileManager.default.removeItem(at: tmp)
            } else {
                let kind: MediaKind = mediaFile.mimeType.contains("heic") ? .heic : .photo
                _ = try await ingestMediaData(
                    bytes,
                    filename: fname,
                    kind: kind,
                    explicitNamespace: nil,
                    extraTags: ["google-picker"],
                    googleMediaId: dto.id
                )
            }
            importedCount += 1
        }

        await google.deletePickerSession(sessionId: sessionId, token: token, isDemo: session.isDemoSession)
        return importedCount
    }

    @discardableResult
    func flushPendingUploads(namespace: NamespaceType) async -> Int {
        guard !isOffline,
              let session = await auth.savedSession(for: namespace),
              let token = try? await auth.validAccessToken(for: namespace) else {
            return 0
        }

        let all = (try? await db.fetchMediaItems(namespace: namespace, limit: 200)) ?? []
        let pending = all.filter { $0.syncState == .pendingUpload || $0.syncState == .failed }
        guard !pending.isEmpty else { return 0 }

        var tokensAndItems: [(MediaItemRecord, String)] = []
        for var item in pending {
            guard let relPath = item.encryptedFileRelativePath else { continue }
            item.syncState = .uploading
            try? await db.upsertMediaItem(item)

            do {
                let plainData = try await vault.decryptData(relativePath: relPath, namespace: item.namespace)
                let uploadToken = try await google.uploadResumable(
                    data: plainData,
                    mimeType: item.kind.defaultMimeType,
                    token: token,
                    isDemo: session.isDemoSession
                )
                tokensAndItems.append((item, uploadToken))
            } catch {
                item.syncState = .failed
                try? await db.upsertMediaItem(item)
            }
        }

        guard !tokensAndItems.isEmpty else { return 0 }

        do {
            let created = try await google.batchCreateMediaItems(
                items: tokensAndItems.map { ($0.1, $0.0.title, $0.0.caption) },
                token: token,
                isDemo: session.isDemoSession
            )
            for (index, pair) in tokensAndItems.enumerated() {
                var updated = pair.0
                updated.syncState = .synced
                updated.updatedAt = Date()
                if index < created.count {
                    updated.googleMediaId = created[index].id
                }
                try? await db.upsertMediaItem(updated)
            }
            return tokensAndItems.count
        } catch {
            for pair in tokensAndItems {
                var failed = pair.0
                failed.syncState = .failed
                try? await db.upsertMediaItem(failed)
            }
            return 0
        }
    }

    func runDeltaSync(namespace: NamespaceType) async throws {
        _ = await flushPendingUploads(namespace: namespace)
        guard let session = await auth.savedSession(for: namespace) else { return }
        let token = try await auth.validAccessToken(for: namespace)
        let remoteAlbums = try await google.listAppCreatedAlbums(token: token, isDemo: session.isDemoSession)
        let localAlbums = try await db.fetchAlbums(namespace: namespace)

        for remote in remoteAlbums {
            if let existing = localAlbums.first(where: { $0.googleAlbumId == remote.id }),
               let remoteTitle = remote.title,
               existing.title != remoteTitle {
                try await db.upsertConflict(ConflictRecord(
                    id: UUID(),
                    entityKind: .album,
                    entityId: existing.id,
                    title: existing.title,
                    localSummary: "Local title: \(existing.title)",
                    remoteSummary: "Remote title: \(remoteTitle)",
                    localTitle: existing.title,
                    remoteTitle: remoteTitle,
                    detectedAt: Date(),
                    isResolved: false
                ))
            }
        }
    }

    // MARK: - Namespace Move & Bulk Actions

    func moveMediaItem(_ item: MediaItemRecord, to targetNamespace: NamespaceType) async throws -> MediaItemRecord {
        let policy = ManagedAppConfigReader.currentPolicy()
        if item.namespace == .office && targetNamespace == .personal && policy.blockOfficeExternalExport {
            _ = try? await db.appendAuditLog(
                actorId: currentActor(for: item.namespace),
                deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios",
                namespace: item.namespace,
                action: "DLP_BLOCKED_MOVE",
                targetId: item.id.uuidString,
                details: "Attempted Office -> Personal transfer blocked"
            )
            throw PhotoPulseError.dlpBlocked("Moving media from Office to Personal is blocked by DLP policy.")
        }

        var updated = item
        if let rel = item.encryptedFileRelativePath {
            let sub = item.kind == .shortVideo ? "shorts" : "originals"
            updated.encryptedFileRelativePath = try await vault.moveEncryptedItem(
                fromRelativePath: rel,
                fromNamespace: item.namespace,
                toNamespace: targetNamespace,
                subfolder: sub,
                newFilename: item.id.uuidString
            )
        }
        if let thumb = item.encryptedThumbRelativePath {
            updated.encryptedThumbRelativePath = try await vault.moveEncryptedItem(
                fromRelativePath: thumb,
                fromNamespace: item.namespace,
                toNamespace: targetNamespace,
                subfolder: "thumbs",
                newFilename: "\(item.id.uuidString)_thumb"
            )
        }

        updated.namespace = targetNamespace
        updated.classificationState = .userConfirmed
        updated.updatedAt = Date()
        updated.syncState = .pendingUpload
        try await db.upsertMediaItem(updated)

        _ = try? await db.appendAuditLog(
            actorId: currentActor(for: targetNamespace),
            deviceId: UIDevice.current.identifierForVendor?.uuidString ?? "ios",
            namespace: targetNamespace,
            action: "NAMESPACE_MOVE",
            targetId: updated.id.uuidString,
            details: "Moved from \(item.namespace.rawValue) to \(targetNamespace.rawValue)"
        )
        return updated
    }

    private func currentActor(for namespace: NamespaceType) -> String {
        namespace == .office ? "office-user" : "personal-user"
    }
}
