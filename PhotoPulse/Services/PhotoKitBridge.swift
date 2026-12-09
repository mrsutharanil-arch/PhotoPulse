import Foundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DevicePhotoAsset: Identifiable, Hashable, Sendable {
    var id: String { localIdentifier }
    let localIdentifier: String
    let filename: String
    let kind: MediaKind
    let creationDate: Date
    let durationSeconds: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let latitude: Double?
    let longitude: Double?
    let isFavorite: Bool
}

@MainActor
final class PhotoKitBridge: NSObject, PHPhotoLibraryChangeObserver {
    static let shared = PhotoKitBridge()

    private let imageManager = PHCachingImageManager()
    private var changeContinuation: AsyncStream<Void>.Continuation?
    private var isObserving = false

    private override init() {
        super.init()
    }

    func currentAuthorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestReadWriteAuthorization() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized || status == .limited {
            startObservingIfNeeded()
        }
        return status
    }

    func startObservingIfNeeded() {
        guard !isObserving else { return }
        let status = currentAuthorizationStatus()
        guard status == .authorized || status == .limited else { return }
        PHPhotoLibrary.shared().register(self)
        isObserving = true
    }

    func libraryChangesStream() -> AsyncStream<Void> {
        AsyncStream { continuation in
            self.changeContinuation = continuation
            self.startObservingIfNeeded()
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            self.changeContinuation?.yield(())
        }
    }

    // MARK: - Internal iPhone Photo Library Scanning

    func fetchInternalIPhoneAssets(limit: Int = 200) -> [DevicePhotoAsset] {
        let status = currentAuthorizationStatus()
        guard status == .authorized || status == .limited else { return [] }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )

        let result = PHAsset.fetchAssets(with: options)
        var assets: [DevicePhotoAsset] = []
        assets.reserveCapacity(result.count)

        result.enumerateObjects { phAsset, _, _ in
            let resources = PHAssetResource.assetResources(for: phAsset)
            let primaryResource = resources.first(where: { $0.type == .photo || $0.type == .video }) ?? resources.first
            let filename = primaryResource?.originalFilename ?? "IMG_\(phAsset.localIdentifier.prefix(6)).jpg"
            let uti = primaryResource?.uniformTypeIdentifier ?? ""

            let kind: MediaKind
            if phAsset.mediaType == .video {
                kind = .shortVideo
            } else if uti.lowercased().contains("heic") || filename.lowercased().hasSuffix(".heic") {
                kind = .heic
            } else {
                kind = .photo
            }

            assets.append(DevicePhotoAsset(
                localIdentifier: phAsset.localIdentifier,
                filename: filename,
                kind: kind,
                creationDate: phAsset.creationDate ?? Date(),
                durationSeconds: phAsset.duration,
                pixelWidth: phAsset.pixelWidth,
                pixelHeight: phAsset.pixelHeight,
                latitude: phAsset.location?.coordinate.latitude,
                longitude: phAsset.location?.coordinate.longitude,
                isFavorite: phAsset.isFavorite
            ))
        }
        return assets
    }

    func loadThumbnail(localIdentifier: String, targetSize: CGSize = CGSize(width: 300, height: 300)) async -> UIImage? {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            opts.isSynchronous = false

            var resumed = false
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: opts
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !isDegraded && !resumed {
                    resumed = true
                    continuation.resume(returning: image)
                }
            }
        }
    }

    func exportOriginalAssetToTempFile(localIdentifier: String) async throws -> (url: URL, asset: DevicePhotoAsset) {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = fetch.firstObject else {
            throw PhotoPulseError.storageFailure("iPhone photo asset no longer exists.")
        }

        let resources = PHAssetResource.assetResources(for: phAsset)
        guard let resource = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }) ?? resources.first else {
            throw PhotoPulseError.mediaProcessingFailed("No readable resource for iPhone asset.")
        }

        let filename = resource.originalFilename
        let ext = (filename as NSString).pathExtension.isEmpty
            ? (phAsset.mediaType == .video ? "mp4" : "heic")
            : (filename as NSString).pathExtension
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("iphone_\(UUID().uuidString)")
            .appendingPathExtension(ext)

        let reqOptions = PHAssetResourceRequestOptions()
        reqOptions.isNetworkAccessAllowed = true

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: destURL, options: reqOptions) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }

        let kind: MediaKind
        if phAsset.mediaType == .video {
            kind = .shortVideo
        } else if resource.uniformTypeIdentifier.lowercased().contains("heic") || filename.lowercased().hasSuffix(".heic") {
            kind = .heic
        } else {
            kind = .photo
        }

        let info = DevicePhotoAsset(
            localIdentifier: phAsset.localIdentifier,
            filename: filename,
            kind: kind,
            creationDate: phAsset.creationDate ?? Date(),
            durationSeconds: phAsset.duration,
            pixelWidth: phAsset.pixelWidth,
            pixelHeight: phAsset.pixelHeight,
            latitude: phAsset.location?.coordinate.latitude,
            longitude: phAsset.location?.coordinate.longitude,
            isFavorite: phAsset.isFavorite
        )
        return (destURL, info)
    }

    func presentLimitedLibraryPicker() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
            return
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: root)
    }

    // MARK: - Export Back to iPhone Camera Roll (DLP-Gated)

    func exportToCameraRoll(
        fileURL: URL,
        isVideo: Bool,
        namespace: NamespaceType,
        policy: ManagedDLPPolicy
    ) async throws {
        if namespace == .office && policy.blockOfficeExternalExport {
            throw PhotoPulseError.dlpBlocked("Exporting Office media to personal Camera Roll is disabled by enterprise policy.")
        }

        let status = await requestReadWriteAuthorization()
        guard status == .authorized || status == .limited else {
            throw PhotoPulseError.unauthorized("Photo Library add permission denied.")
        }

        try await PHPhotoLibrary.shared().performChanges {
            if isVideo {
                let _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            } else {
                let _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }
        }
    }
}

struct SystemPhotoPickerSheet: UIViewControllerRepresentable {
    var selectionLimit: Int = 20
    var onPickedURLs: @MainActor ([PickedLocalAsset]) -> Void
    @Environment(\.dismiss) private var dismiss

    struct PickedLocalAsset: Sendable {
        let tempFileURL: URL
        let filename: String
        let kind: MediaKind
        let localIdentifier: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = selectionLimit
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: SystemPhotoPickerSheet

        init(parent: SystemPhotoPickerSheet) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            Task { @MainActor in
                parent.dismiss()
            }
            guard !results.isEmpty else { return }

            Task {
                var loaded: [PickedLocalAsset] = []
                for result in results {
                    let provider = result.itemProvider
                    let assetId = result.assetIdentifier
                    if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                        if let asset = await Self.copyItem(provider: provider, type: .movie, kind: .shortVideo, assetId: assetId) {
                            loaded.append(asset)
                        }
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.heic.identifier) {
                        if let asset = await Self.copyItem(provider: provider, type: .heic, kind: .heic, assetId: assetId) {
                            loaded.append(asset)
                        }
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        if let asset = await Self.copyItem(provider: provider, type: .image, kind: .photo, assetId: assetId) {
                            loaded.append(asset)
                        }
                    }
                }
                await MainActor.run {
                    self.parent.onPickedURLs(loaded)
                }
            }
        }

        private static func copyItem(
            provider: NSItemProvider,
            type: UTType,
            kind: MediaKind,
            assetId: String?
        ) async -> PickedLocalAsset? {
            await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    guard let url else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let ext = url.pathExtension.isEmpty ? (kind == .shortVideo ? "mp4" : "jpg") : url.pathExtension
                    let dest = FileManager.default.temporaryDirectory
                        .appendingPathComponent("import_\(UUID().uuidString)")
                        .appendingPathExtension(ext)
                    do {
                        try FileManager.default.copyItem(at: url, to: dest)
                        continuation.resume(returning: PickedLocalAsset(
                            tempFileURL: dest,
                            filename: url.lastPathComponent,
                            kind: kind,
                            localIdentifier: assetId
                        ))
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
}
