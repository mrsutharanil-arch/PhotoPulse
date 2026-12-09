import Foundation
import ImageIO
import AVFoundation
import CoreLocation
import UIKit

final class ThumbnailMemoryCache: @unchecked Sendable {
    static let shared = ThumbnailMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.totalCostLimit = 80 * 1024 * 1024
        cache.countLimit = 800
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        let bytes = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, bytes))
    }

    func clear() {
        cache.removeAllObjects()
    }
}

actor MediaPipeline {
    static let shared = MediaPipeline()

    private let thumbCache = ThumbnailMemoryCache.shared

    // MARK: - Memory-Efficient ImageIO Thumbnailing

    func generateThumbnailData(from imageData: Data, maxPixelSize: Int = 360) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(imageData as CFData, options as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.78)
    }

    func loadDecryptedThumbnail(for item: MediaItemRecord) async -> UIImage? {
        let cacheKey = "\(item.id.uuidString)_\(item.updatedAt.timeIntervalSince1970)"
        if let cached = thumbCache.image(for: cacheKey) {
            return cached
        }
        guard let thumbPath = item.encryptedThumbRelativePath else { return nil }
        do {
            let data = try await CryptoVault.shared.decryptData(relativePath: thumbPath, namespace: item.namespace)
            if let img = UIImage(data: data) {
                thumbCache.store(img, for: cacheKey)
                return img
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - EXIF / GPS / HEIC Metadata Preservation

    func extractImageMetadata(from imageData: Data, filename: String) -> MediaMetadataPayload {
        var width = 0
        var height = 0
        var lat: Double?
        var lon: Double?
        var make: String?
        var model: String?
        var exifSummary: String?

        if let source = CGImageSourceCreateWithData(imageData as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            height = props[kCGImagePropertyPixelHeight] as? Int ?? 0

            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                make = tiff[kCGImagePropertyTIFFMake] as? String
                model = tiff[kCGImagePropertyTIFFModel] as? String
            }
            if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
                if let rawLat = gps[kCGImagePropertyGPSLatitude] as? Double,
                   let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String {
                    lat = latRef == "S" ? -rawLat : rawLat
                }
                if let rawLon = gps[kCGImagePropertyGPSLongitude] as? Double,
                   let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String {
                    lon = lonRef == "W" ? -rawLon : rawLon
                }
            }
            if let exif = props[kCGImagePropertyExifDictionary] as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: exif.compactMapValues { "\($0)" }),
               let str = String(data: data, encoding: .utf8) {
                exifSummary = str
            }
        }

        return MediaMetadataPayload(
            width: width,
            height: height,
            latitude: lat,
            longitude: lon,
            placeName: nil,
            cameraMake: make,
            cameraModel: model,
            durationSeconds: nil,
            trimStartSeconds: nil,
            trimEndSeconds: nil,
            originalFilename: filename,
            exifJson: exifSummary
        )
    }

    // MARK: - Video / Shorts Metadata, Filmstrip & Trimming

    func extractVideoMetadata(from fileURL: URL, filename: String) async -> (metadata: MediaMetadataPayload, thumbnailData: Data?) {
        let asset = AVURLAsset(url: fileURL)
        let duration = (try? await asset.load(.duration)) ?? .zero
        let seconds = CMTimeGetSeconds(duration)

        var width = 1080
        var height = 1920
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? CGSize(width: 1080, height: 1920)
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let transformed = natural.applying(transform)
            width = Int(abs(transformed.width))
            height = Int(abs(transformed.height))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        var thumbData: Data?
        if let cgResult = try? await generator.image(at: CMTime(seconds: min(0.5, max(0, seconds * 0.2)), preferredTimescale: 600)) {
            thumbData = UIImage(cgImage: cgResult.image).jpegData(compressionQuality: 0.8)
        }

        let meta = MediaMetadataPayload(
            width: width,
            height: height,
            latitude: nil,
            longitude: nil,
            placeName: nil,
            cameraMake: nil,
            cameraModel: nil,
            durationSeconds: seconds.isFinite ? seconds : 0,
            trimStartSeconds: 0,
            trimEndSeconds: seconds.isFinite ? seconds : 0,
            originalFilename: filename,
            exifJson: nil
        )
        return (meta, thumbData)
    }

    func generateFilmstrip(from fileURL: URL, count: Int = 8) async -> [UIImage] {
        let asset = AVURLAsset(url: fileURL)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let totalSeconds = max(0.5, CMTimeGetSeconds(duration))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 140, height: 220)

        var frames: [UIImage] = []
        for idx in 0..<count {
            let t = totalSeconds * (Double(idx) / Double(max(1, count - 1)))
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await generator.image(at: cmTime) {
                frames.append(UIImage(cgImage: cg.image))
            }
        }
        return frames
    }

    func trimShortVideo(
        sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        metadata: MediaMetadataPayload
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let composition = AVMutableComposition()
        let start = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
        let end = CMTime(seconds: max(startSeconds + 0.5, endSeconds), preferredTimescale: 600)
        let range = CMTimeRange(start: start, end: end)

        if let videoTrack = try await asset.loadTracks(withMediaType: .video).first,
           let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compVideo.insertTimeRange(range, of: videoTrack, at: .zero)
            compVideo.preferredTransform = try await videoTrack.load(.preferredTransform)
        }
        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? compAudio.insertTimeRange(range, of: audioTrack, at: .zero)
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("trimmed_\(UUID().uuidString).mp4")

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw PhotoPulseError.mediaProcessingFailed("Cannot initialize AVAssetExportSession")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        var avMeta: [AVMetadataItem] = []
        if let lat = metadata.latitude, let lon = metadata.longitude {
            let locItem = AVMutableMetadataItem()
            locItem.identifier = .commonIdentifierLocation
            locItem.value = String(format: "%+08.4f%+09.4f/", lat, lon) as NSString
            avMeta.append(locItem)
        }
        exporter.metadata = avMeta

        await withCheckedContinuation { continuation in
            exporter.exportAsynchronously {
                continuation.resume()
            }
        }
        if exporter.status == .completed {
            return outputURL
        }
        throw PhotoPulseError.mediaProcessingFailed(exporter.error?.localizedDescription ?? "Export failed")
    }

    /// Creates a real playable vertical H.264 MP4 Short on-device for Sandbox Demo testing.
    func generateSampleShortVideo(title: String, durationSeconds: Double = 6.0, accent: UIColor = .systemBlue) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sample_short_\(UUID().uuidString).mp4")
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let width = 540
        let height = 960
        let fps: Int32 = 15
        let totalFrames = Int(durationSeconds * Double(fps))

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )

        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            if let buffer = Self.makePixelBuffer(width: width, height: height, frame: frameIdx, total: totalFrames, title: title, accent: accent) {
                let pts = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
                adaptor.append(buffer, withPresentationTime: pts)
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw PhotoPulseError.mediaProcessingFailed(writer.error?.localizedDescription ?? "Sample Short generation failed")
        }
        return outputURL
    }

    private static func makePixelBuffer(
        width: Int,
        height: Int,
        frame: Int,
        total: Int,
        title: String,
        accent: UIColor
    ) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, attrs, &pixelBuffer) == kCVReturnSuccess,
              let pb = pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pb),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            return nil
        }

        UIGraphicsPushContext(ctx)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        UIColor.black.setFill()
        ctx.fill(rect)

        let progress = CGFloat(frame) / CGFloat(max(1, total - 1))
        accent.withAlphaComponent(0.35 + 0.35 * sin(progress * .pi)).setFill()
        ctx.fill(CGRect(x: 32, y: 120 + progress * 160, width: CGFloat(width) - 64, height: 320))

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 32),
            .foregroundColor: UIColor.white,
            .paragraphStyle: para
        ]
        let timeString = String(format: "%@\n\n00:%02d", title, frame / 15)
        (timeString as NSString).draw(in: CGRect(x: 40, y: 380, width: CGFloat(width - 80), height: 220), withAttributes: textAttrs)
        UIGraphicsPopContext()

        return pb
    }
}
