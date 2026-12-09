import XCTest
@testable import PhotoPulse

final class PhotoPulseTests: XCTestCase {

    func testPKCEChallengeIsURLSafeBase64() {
        let verifier = AuthService.generateCodeVerifier()
        let challenge = AuthService.codeChallenge(for: verifier)
        XCTAssertFalse(verifier.contains("="))
        XCTAssertFalse(challenge.contains("+"))
        XCTAssertFalse(challenge.contains("/"))
        XCTAssertGreaterThanOrEqual(challenge.count, 43)
    }

    func testExponentialBackoffHonorsRetryAfter() {
        let delay = ExponentialBackoff.delay(attempt: 0, retryAfterHeader: "12")
        XCTAssertEqual(delay, 12.0, accuracy: 0.001)

        let jittered = ExponentialBackoff.delay(attempt: 2, retryAfterHeader: nil, base: 1.0, cap: 64.0)
        XCTAssertGreaterThanOrEqual(jittered, 0.0)
        XCTAssertLessThanOrEqual(jittered, 4.0)
    }

    func testRuleEngineRoutesConfidentialOCRToOffice() async {
        let rules = MLClassifierService.defaultRules()
        let decision = await MLClassifierService.shared.evaluateRules(
            ocrText: "CONFIDENTIAL Q4 Architecture NDA",
            contentTags: ["document"],
            capturedAt: Date(),
            latitude: nil,
            longitude: nil,
            explicitNamespace: nil,
            rules: rules,
            policy: .defaultPolicy
        )
        XCTAssertEqual(decision.targetNamespace, .office)
        XCTAssertEqual(decision.state, .autoAssigned)
        XCTAssertGreaterThanOrEqual(decision.confidence, 0.75)
    }

    func testRuleEngineRoutesPersonalSunsetToPersonal() async {
        let rules = MLClassifierService.defaultRules()
        var components = DateComponents()
        components.year = 2026
        components.month = 8
        components.day = 15 // Saturday
        components.hour = 19
        let saturdayEvening = Calendar.current.date(from: components)!

        let decision = await MLClassifierService.shared.evaluateRules(
            ocrText: "Ocean Beach",
            contentTags: ["sunset", "beach"],
            capturedAt: saturdayEvening,
            latitude: 37.7594,
            longitude: -122.5107,
            explicitNamespace: nil,
            rules: rules,
            policy: .defaultPolicy
        )
        XCTAssertEqual(decision.targetNamespace, .personal)
    }

    func testEncryptedDatabaseFTS5AndHashChainedAuditLogs() async throws {
        let db = try EncryptedDatabase(inMemory: true)
        let item = MediaItemRecord(
            id: UUID(),
            namespace: .office,
            googleMediaId: nil,
            localAssetIdentifier: nil,
            kind: .heic,
            title: "Board_Photo.heic",
            caption: "Sprint Planning",
            sha256: "abc123",
            byteSize: 2048,
            capturedAt: Date(),
            updatedAt: Date(),
            syncState: .pendingUpload,
            classificationState: .autoAssigned,
            classificationConfidence: 0.9,
            tags: ["architecture", "sprint"],
            ocrText: "Microservices Gateway Invoice 4821",
            faceClusterIds: [],
            encryptedFileRelativePath: nil,
            encryptedThumbRelativePath: nil,
            metadata: MediaMetadataPayload(
                width: 1000,
                height: 1000,
                latitude: nil,
                longitude: nil,
                placeName: "San Francisco HQ",
                cameraMake: nil,
                cameraModel: nil,
                durationSeconds: nil,
                trimStartSeconds: nil,
                trimEndSeconds: nil,
                originalFilename: "Board_Photo.heic",
                exifJson: nil
            ),
            remoteVersion: 1,
            isFavorite: false
        )
        try await db.upsertMediaItem(item)

        let ftsHits = try await db.fetchMediaItems(namespace: .office, searchQuery: "Gateway")
        XCTAssertEqual(ftsHits.count, 1)
        XCTAssertEqual(ftsHits.first?.id, item.id)

        var localItem = item
        localItem.id = UUID()
        localItem.localAssetIdentifier = "PHASSET-LOCAL-001"
        try await db.upsertMediaItem(localItem)
        let localIds = try await db.fetchImportedLocalAssetIdentifiers()
        XCTAssertTrue(localIds.contains("PHASSET-LOCAL-001"))

        let firstLog = try await db.appendAuditLog(
            actorId: "tester",
            deviceId: "sim-1",
            namespace: .office,
            action: "TEST_1",
            targetId: item.id.uuidString,
            details: "Entry 1"
        )
        let secondLog = try await db.appendAuditLog(
            actorId: "tester",
            deviceId: "sim-1",
            namespace: .office,
            action: "TEST_2",
            targetId: item.id.uuidString,
            details: "Entry 2"
        )
        XCTAssertEqual(secondLog.prevHash, firstLog.entryHash)

        let dsarData = try await db.exportDSARPackage()
        XCTAssertGreaterThan(dsarData.count, 100)

        try await db.wipeNamespaceData(.office)
        let afterWipe = try await db.fetchMediaItems(namespace: .office)
        XCTAssertTrue(afterWipe.isEmpty)
    }

    func testGooglePhotosPickerAndResumableUploadInSandbox() async throws {
        let client = GooglePhotosClient()
        let session = try await client.createPickerSession(token: "demo", isDemo: true)
        XCTAssertEqual(session.id, "demo-picker-session-001")

        let picked = try await client.listAllPickedMediaItems(sessionId: session.id, token: "demo", isDemo: true)
        XCTAssertEqual(picked.count, 2)

        let uploadToken = try await client.uploadResumable(
            data: Data(repeating: 0xAB, count: 1024),
            mimeType: "image/jpeg",
            chunkSize: 512,
            token: "demo",
            isDemo: true
        )
        XCTAssertTrue(uploadToken.hasPrefix("uploadToken_"))

        let created = try await client.batchCreateMediaItems(
            items: [(uploadToken, "sample.jpg", "Test upload")],
            token: "demo",
            isDemo: true
        )
        XCTAssertEqual(created.count, 1)
    }

    func testCryptoVaultEncryptDecryptRoundTrip() async throws {
        let vault = CryptoVault()
        let plaintext = Data("Sensitive Office Diagram Bytes".utf8)
        let result = try await vault.encryptAndStore(
            plaintext: plaintext,
            namespace: .office,
            subfolder: "originals",
            filename: "unit_test_\(UUID().uuidString)"
        )
        let decrypted = try await vault.decryptData(relativePath: result.relativePath, namespace: .office)
        XCTAssertEqual(decrypted, plaintext)
        await vault.deleteEncryptedFile(relativePath: result.relativePath)
    }

    func testAutoGroupingEngineCoversAllCategories() {
        let personId = UUID()
        let cluster = FaceClusterRecord(
            id: personId,
            namespace: .personal,
            displayName: "Alex",
            sampleMediaId: nil,
            featurePrintData: Data(),
            occurrenceCount: 1,
            isOfficeContact: false
        )

        let heicOffice = MediaItemRecord(
            id: UUID(),
            namespace: .office,
            googleMediaId: "gp-1",
            localAssetIdentifier: "ph-1",
            kind: .heic,
            title: "Whiteboard.heic",
            caption: "",
            sha256: "h1",
            byteSize: 100,
            capturedAt: Date(),
            updatedAt: Date(),
            syncState: .synced,
            classificationState: .autoAssigned,
            classificationConfidence: 0.9,
            tags: ["whiteboard", "document"],
            ocrText: "CONFIDENTIAL Invoice #100 Sprint Architecture",
            faceClusterIds: [personId],
            encryptedFileRelativePath: nil,
            encryptedThumbRelativePath: nil,
            metadata: MediaMetadataPayload(
                width: 1000, height: 1000, latitude: 37.7749, longitude: -122.4194,
                placeName: "SF Office HQ", cameraMake: nil, cameraModel: nil,
                durationSeconds: nil, trimStartSeconds: nil, trimEndSeconds: nil,
                originalFilename: "Whiteboard.heic", exifJson: nil
            ),
            remoteVersion: 1,
            isFavorite: true
        )

        let shortPersonal = MediaItemRecord(
            id: UUID(),
            namespace: .personal,
            googleMediaId: nil,
            localAssetIdentifier: nil,
            kind: .shortVideo,
            title: "Beach_Clip.mp4",
            caption: "",
            sha256: "h2",
            byteSize: 200,
            capturedAt: Date(),
            updatedAt: Date(),
            syncState: .pendingUpload,
            classificationState: .userConfirmed,
            classificationConfidence: 1.0,
            tags: ["travel", "short"],
            ocrText: "",
            faceClusterIds: [],
            encryptedFileRelativePath: nil,
            encryptedThumbRelativePath: nil,
            metadata: MediaMetadataPayload(
                width: 1080, height: 1920, latitude: 37.8, longitude: -122.5,
                placeName: nil, cameraMake: nil, cameraModel: nil,
                durationSeconds: 12.0, trimStartSeconds: 0, trimEndSeconds: 12.0,
                originalFilename: "Beach_Clip.mp4", exifJson: nil
            ),
            remoteVersion: 1,
            isFavorite: false
        )

        let groups = AutoGroupingEngine.buildAllGroups(items: [heicOffice, shortPersonal], faceClusters: [cluster])
        let categories = Set(groups.map(\.category))

        for category in AutoGroupCategory.allCases {
            XCTAssertTrue(categories.contains(category), "Missing auto-group category \(category.rawValue)")
        }
    }

    func testBundledCustomFontsAreRegistered() {
        for psName in PhotoPulseFont.bundledFontPostScriptNames {
            XCTAssertNotNil(UIFont(name: psName, size: 14), "Missing bundled font \(psName)")
        }
    }
}
