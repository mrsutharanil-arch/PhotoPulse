import Foundation

enum NamespaceType: String, Codable, CaseIterable, Identifiable, Sendable {
    case personal
    case office
    case review

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .personal: return "Personal"
        case .office: return "Office"
        case .review: return "Needs Review"
        }
    }

    var systemImage: String {
        switch self {
        case .personal: return "person.crop.circle.fill"
        case .office: return "building.2.crop.circle.fill"
        case .review: return "tray.full.fill"
        }
    }
}

enum MediaKind: String, Codable, CaseIterable, Sendable {
    case photo
    case heic
    case shortVideo

    var displayName: String {
        switch self {
        case .photo: return "Photo"
        case .heic: return "HEIC"
        case .shortVideo: return "Short"
        }
    }

    var defaultMimeType: String {
        switch self {
        case .photo: return "image/jpeg"
        case .heic: return "image/heic"
        case .shortVideo: return "video/mp4"
        }
    }
}

enum SyncState: String, Codable, CaseIterable, Sendable {
    case localOnly
    case pendingUpload
    case uploading
    case synced
    case conflict
    case failed

    var badgeSymbol: String {
        switch self {
        case .localOnly: return "iphone"
        case .pendingUpload: return "icloud.and.arrow.up"
        case .uploading: return "arrow.triangle.2.circlepath.icloud"
        case .synced: return "checkmark.icloud.fill"
        case .conflict: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.icloud.fill"
        }
    }
}

enum ClassificationState: String, Codable, Sendable {
    case autoAssigned
    case userConfirmed
    case needsReview
}

enum OfficeRole: String, Codable, CaseIterable, Sendable {
    case owner
    case admin
    case contributor
    case viewer

    var canEdit: Bool {
        switch self {
        case .owner, .admin, .contributor: return true
        case .viewer: return false
        }
    }

    var canExportExternally: Bool {
        self == .owner || self == .admin
    }
}

struct MediaMetadataPayload: Codable, Hashable, Sendable {
    var width: Int
    var height: Int
    var latitude: Double?
    var longitude: Double?
    var placeName: String?
    var cameraMake: String?
    var cameraModel: String?
    var durationSeconds: Double?
    var trimStartSeconds: Double?
    var trimEndSeconds: Double?
    var originalFilename: String
    var exifJson: String?
}

struct MediaItemRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var namespace: NamespaceType
    var googleMediaId: String?
    var localAssetIdentifier: String?
    var kind: MediaKind
    var title: String
    var caption: String
    var sha256: String
    var byteSize: Int64
    var capturedAt: Date
    var updatedAt: Date
    var syncState: SyncState
    var classificationState: ClassificationState
    var classificationConfidence: Double
    var tags: [String]
    var ocrText: String
    var faceClusterIds: [UUID]
    var encryptedFileRelativePath: String?
    var encryptedThumbRelativePath: String?
    var metadata: MediaMetadataPayload
    var remoteVersion: Int
    var isFavorite: Bool
}

struct AlbumRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var namespace: NamespaceType
    var googleAlbumId: String?
    var title: String
    var isSmart: Bool
    var smartTagFilter: String?
    var coverMediaId: UUID?
    var mediaIds: [UUID]
    var officeRole: OfficeRole
    var updatedAt: Date
    var remoteVersion: Int
}

struct ClassificationRule: Identifiable, Codable, Hashable, Sendable {
    enum ConditionKind: String, Codable, CaseIterable, Sendable {
        case ocrKeyword
        case geofence
        case workHours
        case contentTag
        case accountSource
    }

    var id: UUID
    var name: String
    var priority: Int
    var conditionKind: ConditionKind
    var pattern: String
    var targetNamespace: NamespaceType
    var autoTags: [String]
    var weight: Double
    var isEnabled: Bool
}

struct FaceClusterRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var namespace: NamespaceType
    var displayName: String
    var sampleMediaId: UUID?
    var featurePrintData: Data
    var occurrenceCount: Int
    var isOfficeContact: Bool
}

struct ConflictRecord: Identifiable, Codable, Hashable, Sendable {
    enum EntityKind: String, Codable, Sendable {
        case mediaItem
        case album
    }

    var id: UUID
    var entityKind: EntityKind
    var entityId: UUID
    var title: String
    var localSummary: String
    var remoteSummary: String
    var localTitle: String
    var remoteTitle: String
    var detectedAt: Date
    var isResolved: Bool
}

struct AuditLogEntry: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var timestamp: Date
    var actorId: String
    var deviceId: String
    var namespace: NamespaceType
    var action: String
    var targetId: String
    var details: String
    var prevHash: String
    var entryHash: String
}

struct OAuthAccountSession: Codable, Hashable, Sendable {
    var accountId: String
    var email: String
    var displayName: String
    var namespace: NamespaceType
    var providerName: String
    var grantedScopes: [String]
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var isDemoSession: Bool

    var isExpired: Bool {
        Date().addingTimeInterval(60) >= expiresAt
    }
}

struct ManagedDLPPolicy: Codable, Hashable, Sendable {
    var enforceOfficeBiometricGate: Bool
    var blockOfficeExternalExport: Bool
    var blurOnScreenCapture: Bool
    var allowedWorkspaceDomain: String?
    var officeLatitude: Double
    var officeLongitude: Double
    var officeRadiusMeters: Double

    static let defaultPolicy = ManagedDLPPolicy(
        enforceOfficeBiometricGate: true,
        blockOfficeExternalExport: true,
        blurOnScreenCapture: true,
        allowedWorkspaceDomain: nil,
        officeLatitude: 37.7749,
        officeLongitude: -122.4194,
        officeRadiusMeters: 200
    )
}

struct SyncMetricsSnapshot: Sendable {
    var pendingUploads: Int = 0
    var activeTransfers: Int = 0
    var conflictsCount: Int = 0
    var lastDeltaSyncAt: Date?
    var lastErrorMessage: String?
    var isOffline: Bool = false
}

enum AutoGroupCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case mediaType
    case content
    case ocrTopic
    case people
    case location
    case timeEvent
    case syncSource
    case namespace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mediaType: return "Media Types"
        case .content: return "Smart Content"
        case .ocrTopic: return "OCR Topics"
        case .people: return "People"
        case .location: return "Places"
        case .timeEvent: return "Events & Time"
        case .syncSource: return "Sources & Sync"
        case .namespace: return "Namespaces"
        }
    }

    var systemImage: String {
        switch self {
        case .mediaType: return "photo.on.rectangle.angled"
        case .content: return "sparkles"
        case .ocrTopic: return "doc.text.viewfinder"
        case .people: return "person.2.fill"
        case .location: return "mappin.and.ellipse"
        case .timeEvent: return "calendar"
        case .syncSource: return "icloud.and.arrow.up"
        case .namespace: return "folder.badge.person.crop"
        }
    }
}

struct AutoGroupRecord: Identifiable, Hashable, Sendable {
    let id: String
    let category: AutoGroupCategory
    let title: String
    let subtitle: String
    let systemImage: String
    let mediaItemIds: [UUID]
    let coverItem: MediaItemRecord?
}

enum PhotoPulseError: LocalizedError, Sendable {
    case unauthorized(String)
    case dlpBlocked(String)
    case cryptoFailure(String)
    case storageFailure(String)
    case networkFailure(Int, String)
    case pickerCancelled
    case mediaProcessingFailed(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized(let msg): return "Authorization required: \(msg)"
        case .dlpBlocked(let msg): return "Blocked by Office DLP policy: \(msg)"
        case .cryptoFailure(let msg): return "Encryption error: \(msg)"
        case .storageFailure(let msg): return "Storage error: \(msg)"
        case .networkFailure(let code, let msg): return "Network error (\(code)): \(msg)"
        case .pickerCancelled: return "Google Photos selection was cancelled."
        case .mediaProcessingFailed(let msg): return "Media processing failed: \(msg)"
        }
    }
}
