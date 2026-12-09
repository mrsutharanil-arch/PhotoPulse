import Foundation
import UIKit

// MARK: - Transport Abstraction & Retry Policy

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PhotoPulseError.networkFailure(-1, "Non-HTTP response")
        }
        return (data, http)
    }
}

enum ExponentialBackoff {
    static func delay(attempt: Int, retryAfterHeader: String? = nil, base: Double = 1.0, cap: Double = 64.0) -> TimeInterval {
        if let retryAfterHeader, let explicit = Double(retryAfterHeader.trimmingCharacters(in: .whitespaces)) {
            return min(cap, max(0.5, explicit))
        }
        let exponential = min(cap, base * pow(2.0, Double(max(0, attempt))))
        return Double.random(in: 0...exponential)
    }
}

// MARK: - Google Photos DTOs (Picker API + App-Created Library API)

struct PickerSessionResponse: Codable, Sendable {
    struct PollingConfig: Codable, Sendable {
        let pollInterval: String?
        let timeoutIn: String?
    }
    let id: String
    let pickerUri: String
    let mediaItemsSet: Bool?
    let pollingConfig: PollingConfig?
}

struct PickedMediaItemDTO: Codable, Sendable {
    struct MediaFile: Codable, Sendable {
        let baseUrl: String
        let mimeType: String
        let filename: String?
    }
    let id: String
    let createTime: String?
    let type: String? // "PHOTO" | "VIDEO"
    let mediaFile: MediaFile?
}

struct PickerMediaListResponse: Codable, Sendable {
    let mediaItems: [PickedMediaItemDTO]?
    let nextPageToken: String?
}

struct LibraryAlbumDTO: Codable, Sendable {
    let id: String
    let title: String?
    let mediaItemsCount: String?
    let isWriteable: Bool?
}

struct LibraryAlbumsListResponse: Codable, Sendable {
    let albums: [LibraryAlbumDTO]?
    let nextPageToken: String?
}

struct LibraryMediaItemDTO: Codable, Sendable {
    let id: String
    let description: String?
    let mimeType: String?
    let filename: String?
}

struct LibraryMediaListResponse: Codable, Sendable {
    let mediaItems: [LibraryMediaItemDTO]?
    let nextPageToken: String?
}

struct BatchCreateMediaRequest: Encodable, Sendable {
    struct SimpleMediaItem: Encodable, Sendable {
        let uploadToken: String
        let fileName: String?
    }
    struct NewMediaItem: Encodable, Sendable {
        let description: String?
        let simpleMediaItem: SimpleMediaItem
    }
    let albumId: String?
    let newMediaItems: [NewMediaItem]
}

struct BatchCreateMediaResponse: Decodable, Sendable {
    struct Status: Decodable, Sendable {
        let code: Int?
        let message: String?
    }
    struct ResultItem: Decodable, Sendable {
        let uploadToken: String?
        let status: Status?
        let mediaItem: LibraryMediaItemDTO?
    }
    let newMediaItemResults: [ResultItem]?
}

// MARK: - Google Photos API Client

actor GooglePhotosClient {
    static let shared = GooglePhotosClient()

    private let pickerBase = URL(string: "https://photospicker.googleapis.com")!
    private let libraryBase = URL(string: "https://photoslibrary.googleapis.com")!
    private let liveTransport: HTTPTransport
    private let demoTransport = MockGooglePhotosTransport()

    init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.liveTransport = transport
    }

    private func transport(isDemo: Bool) -> HTTPTransport {
        isDemo ? demoTransport : liveTransport
    }

    // MARK: - Picker API (User-Selected Pre-Existing Cloud Media)

    func createPickerSession(token: String, isDemo: Bool) async throws -> PickerSessionResponse {
        var req = URLRequest(url: pickerBase.appendingPathComponent("v1/sessions"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        return try await executeJSON(req, isDemo: isDemo)
    }

    func getPickerSession(sessionId: String, token: String, isDemo: Bool) async throws -> PickerSessionResponse {
        var req = URLRequest(url: pickerBase.appendingPathComponent("v1/sessions/\(sessionId)"))
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await executeJSON(req, isDemo: isDemo)
    }

    func listAllPickedMediaItems(sessionId: String, token: String, isDemo: Bool) async throws -> [PickedMediaItemDTO] {
        var collected: [PickedMediaItemDTO] = []
        var pageToken: String? = nil

        repeat {
            var comp = URLComponents(url: pickerBase.appendingPathComponent("v1/mediaItems"), resolvingAgainstBaseURL: false)!
            var items = [
                URLQueryItem(name: "sessionId", value: sessionId),
                URLQueryItem(name: "pageSize", value: "100")
            ]
            if let pageToken {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comp.queryItems = items

            var req = URLRequest(url: comp.url!)
            req.httpMethod = "GET"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let page: PickerMediaListResponse = try await executeJSON(req, isDemo: isDemo)
            collected.append(contentsOf: page.mediaItems ?? [])
            pageToken = page.nextPageToken
        } while pageToken != nil

        return collected
    }

    func downloadMediaBytes(baseUrl: String, isVideo: Bool, token: String, isDemo: Bool) async throws -> Data {
        let suffix = isVideo ? "=dv" : "=d"
        guard let url = URL(string: baseUrl.contains("=") ? baseUrl : "\(baseUrl)\(suffix)") else {
            throw PhotoPulseError.networkFailure(400, "Invalid baseUrl")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await sendWithBackoff(req, isDemo: isDemo)
        guard (200...299).contains(http.statusCode) else {
            throw PhotoPulseError.networkFailure(http.statusCode, "Download failed")
        }
        return data
    }

    func deletePickerSession(sessionId: String, token: String, isDemo: Bool) async {
        var req = URLRequest(url: pickerBase.appendingPathComponent("v1/sessions/\(sessionId)"))
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try? await transport(isDemo: isDemo).send(req)
    }

    // MARK: - Library API (App-Created Data Only: Resumable Upload & Albums)

    func uploadResumable(
        data: Data,
        mimeType: String,
        chunkSize: Int = 4 * 1024 * 1024,
        token: String,
        isDemo: Bool
    ) async throws -> String {
        // Phase A: Initiate resumable upload session
        var startReq = URLRequest(url: libraryBase.appendingPathComponent("v1/uploads"))
        startReq.httpMethod = "POST"
        startReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        startReq.setValue("0", forHTTPHeaderField: "Content-Length")
        startReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startReq.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Content-Type")
        startReq.setValue("\(data.count)", forHTTPHeaderField: "X-Goog-Upload-Raw-Size")

        let (_, startHTTP) = try await sendWithBackoff(startReq, isDemo: isDemo)
        guard (200...299).contains(startHTTP.statusCode),
              let sessionURLString = startHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let sessionURL = URL(string: sessionURLString) else {
            throw PhotoPulseError.networkFailure(startHTTP.statusCode, "Missing X-Goog-Upload-URL")
        }

        // Phase B: Chunked transfer with offset resume
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + chunkSize)
            let chunk = data.subdata(in: offset..<end)
            let isFinal = end == data.count

            var chunkReq = URLRequest(url: sessionURL)
            chunkReq.httpMethod = "PUT"
            chunkReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            chunkReq.setValue("\(chunk.count)", forHTTPHeaderField: "Content-Length")
            chunkReq.setValue(isFinal ? "upload, finalize" : "upload", forHTTPHeaderField: "X-Goog-Upload-Command")
            chunkReq.setValue("\(offset)", forHTTPHeaderField: "X-Goog-Upload-Offset")
            chunkReq.httpBody = chunk

            let (chunkData, chunkHTTP) = try await sendWithBackoff(chunkReq, isDemo: isDemo)
            if isFinal, (200...299).contains(chunkHTTP.statusCode),
               let uploadToken = String(data: chunkData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !uploadToken.isEmpty {
                return uploadToken
            } else if !isFinal && (chunkHTTP.statusCode == 308 || (200...299).contains(chunkHTTP.statusCode)) {
                offset = end
            } else {
                // Query offset on transient interruption
                offset = try await queryUploadOffset(sessionURL: sessionURL, token: token, isDemo: isDemo)
            }
        }
        throw PhotoPulseError.networkFailure(500, "Resumable upload ended without uploadToken")
    }

    private func queryUploadOffset(sessionURL: URL, token: String, isDemo: Bool) async throws -> Int {
        var req = URLRequest(url: sessionURL)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("query", forHTTPHeaderField: "X-Goog-Upload-Command")
        let (_, http) = try await sendWithBackoff(req, isDemo: isDemo)
        guard let received = http.value(forHTTPHeaderField: "X-Goog-Upload-Size-Received"),
              let offset = Int(received) else {
            throw PhotoPulseError.networkFailure(http.statusCode, "Unable to query resumable upload offset")
        }
        return offset
    }

    func batchCreateMediaItems(
        albumId: String? = nil,
        items: [(uploadToken: String, fileName: String, description: String)],
        token: String,
        isDemo: Bool
    ) async throws -> [LibraryMediaItemDTO] {
        var created: [LibraryMediaItemDTO] = []
        // Google Photos Library API enforces max 50 items per batchCreate call
        for start in stride(from: 0, to: items.count, by: 50) {
            let slice = items[start..<min(items.count, start + 50)]
            let payload = BatchCreateMediaRequest(
                albumId: albumId,
                newMediaItems: slice.map {
                    BatchCreateMediaRequest.NewMediaItem(
                        description: $0.description,
                        simpleMediaItem: .init(uploadToken: $0.uploadToken, fileName: $0.fileName)
                    )
                }
            )
            var req = URLRequest(url: libraryBase.appendingPathComponent("v1/mediaItems:batchCreate"))
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(payload)

            let resp: BatchCreateMediaResponse = try await executeJSON(req, isDemo: isDemo)
            for res in resp.newMediaItemResults ?? [] {
                if let media = res.mediaItem {
                    created.append(media)
                }
            }
        }
        return created
    }

    func createAlbum(title: String, token: String, isDemo: Bool) async throws -> LibraryAlbumDTO {
        var req = URLRequest(url: libraryBase.appendingPathComponent("v1/albums"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["album": ["title": title]])
        return try await executeJSON(req, isDemo: isDemo)
    }

    func listAppCreatedAlbums(token: String, isDemo: Bool) async throws -> [LibraryAlbumDTO] {
        var albums: [LibraryAlbumDTO] = []
        var pageToken: String? = nil
        repeat {
            var comp = URLComponents(url: libraryBase.appendingPathComponent("v1/albums"), resolvingAgainstBaseURL: false)!
            var q = [URLQueryItem(name: "pageSize", value: "50")]
            if let pageToken { q.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            comp.queryItems = q

            var req = URLRequest(url: comp.url!)
            req.httpMethod = "GET"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let page: LibraryAlbumsListResponse = try await executeJSON(req, isDemo: isDemo)
            albums.append(contentsOf: page.albums ?? [])
            pageToken = page.nextPageToken
        } while pageToken != nil
        return albums
    }

    func listAppCreatedMediaItems(token: String, isDemo: Bool) async throws -> [LibraryMediaItemDTO] {
        var comp = URLComponents(url: libraryBase.appendingPathComponent("v1/mediaItems"), resolvingAgainstBaseURL: false)!
        comp.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
        var req = URLRequest(url: comp.url!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let page: LibraryMediaListResponse = try await executeJSON(req, isDemo: isDemo)
        return page.mediaItems ?? []
    }

    // MARK: - HTTP Execution with Exponential Backoff

    private func executeJSON<T: Decodable>(_ request: URLRequest, isDemo: Bool) async throws -> T {
        let (data, http) = try await sendWithBackoff(request, isDemo: isDemo)
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw PhotoPulseError.networkFailure(http.statusCode, body)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func sendWithBackoff(_ request: URLRequest, isDemo: Bool, maxAttempts: Int = 5) async throws -> (Data, HTTPURLResponse) {
        let client = transport(isDemo: isDemo)
        var lastError: Error?

        for attempt in 0..<maxAttempts {
            do {
                let (data, http) = try await client.send(request)
                if http.statusCode == 429 || (500...599).contains(http.statusCode) {
                    let retryHeader = http.value(forHTTPHeaderField: "Retry-After")
                    let wait = ExponentialBackoff.delay(attempt: attempt, retryAfterHeader: retryHeader)
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                return (data, http)
            } catch {
                lastError = error
                let wait = ExponentialBackoff.delay(attempt: attempt)
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        throw lastError ?? PhotoPulseError.networkFailure(503, "Exceeded retry attempts")
    }
}

// MARK: - Sandbox Mock Transport (Immediate Local Demonstration + Tests)

final class MockGooglePhotosTransport: HTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path

        func jsonResponse(_ status: Int, object: Any, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (data, resp)
        }

        if url.host == "photospicker.googleapis.com" {
            if path == "/v1/sessions" && request.httpMethod == "POST" {
                return jsonResponse(200, object: [
                    "id": "demo-picker-session-001",
                    "pickerUri": "https://photos.google.com/picker/demo",
                    "mediaItemsSet": true
                ])
            }
            if path.hasPrefix("/v1/sessions/") && request.httpMethod == "GET" {
                return jsonResponse(200, object: [
                    "id": "demo-picker-session-001",
                    "pickerUri": "https://photos.google.com/picker/demo",
                    "mediaItemsSet": true
                ])
            }
            if path == "/v1/mediaItems" {
                return jsonResponse(200, object: [
                    "mediaItems": [
                        [
                            "id": "gp-pick-whiteboard-1",
                            "type": "PHOTO",
                            "mediaFile": [
                                "baseUrl": "https://mock.googleusercontent.com/whiteboard",
                                "mimeType": "image/heic",
                                "filename": "Q4_Architecture_Whiteboard.heic"
                            ]
                        ],
                        [
                            "id": "gp-pick-sunset-2",
                            "type": "PHOTO",
                            "mediaFile": [
                                "baseUrl": "https://mock.googleusercontent.com/sunset",
                                "mimeType": "image/jpeg",
                                "filename": "Golden_Gate_Weekend.jpg"
                            ]
                        ]
                    ]
                ])
            }
            if request.httpMethod == "DELETE" {
                return jsonResponse(200, object: [:])
            }
        }

        if url.host == "mock.googleusercontent.com" {
            let isOffice = url.path.contains("whiteboard")
            let imageData = Self.renderSyntheticJPEG(
                title: isOffice ? "CONFIDENTIAL Q4 SPRINT\nNDA Architecture Review\nInvoice #4821" : "Golden Gate Sunset\nWeekend Trip",
                accent: isOffice ? .systemIndigo : .systemOrange
            )
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (imageData, resp)
        }

        if path == "/v1/uploads" {
            let cmd = request.value(forHTTPHeaderField: "X-Goog-Upload-Command") ?? ""
            if cmd == "start" {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["X-Goog-Upload-URL": "https://photoslibrary.googleapis.com/v1/uploads/session-demo-1"]
                )!
                return (Data(), resp)
            }
        }

        if path.hasPrefix("/v1/uploads/session-") {
            let cmd = request.value(forHTTPHeaderField: "X-Goog-Upload-Command") ?? ""
            if cmd.contains("finalize") {
                let tokenData = Data("uploadToken_\(UUID().uuidString)".utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (tokenData, resp)
            }
            let resp = HTTPURLResponse(url: url, statusCode: 308, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(), resp)
        }

        if path == "/v1/mediaItems:batchCreate" {
            return jsonResponse(200, object: [
                "newMediaItemResults": [
                    [
                        "uploadToken": "demo",
                        "status": ["code": 0, "message": "Success"],
                        "mediaItem": [
                            "id": "gp_app_\(UUID().uuidString.prefix(8))",
                            "description": "Synced from PhotoPulse"
                        ]
                    ]
                ]
            ])
        }

        if path == "/v1/albums" && request.httpMethod == "POST" {
            return jsonResponse(200, object: [
                "id": "gp_album_\(UUID().uuidString.prefix(8))",
                "title": "PhotoPulse Synced Album",
                "isWriteable": true
            ])
        }

        if path == "/v1/albums" && request.httpMethod == "GET" {
            return jsonResponse(200, object: [
                "albums": [
                    ["id": "gp_album_demo_1", "title": "Q4 Product Launch", "mediaItemsCount": "4", "isWriteable": true]
                ]
            ])
        }

        if path == "/v1/mediaItems" && request.httpMethod == "GET" {
            return jsonResponse(200, object: ["mediaItems": []])
        }

        return jsonResponse(404, object: ["error": "Unhandled mock endpoint \(path)"])
    }

    static func renderSyntheticJPEG(title: String, accent: UIColor) -> Data {
        let size = CGSize(width: 900, height: 1200)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            UIColor.systemBackground.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            accent.withAlphaComponent(0.18).setFill()
            ctx.fill(CGRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80))

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 44),
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ]
            (title as NSString).draw(in: CGRect(x: 70, y: 420, width: size.width - 140, height: 360), withAttributes: attrs)
        }
        return img.jpegData(compressionQuality: 0.9) ?? Data()
    }
}
