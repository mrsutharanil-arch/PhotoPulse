import Foundation
import CoreLocation

enum AutoGroupingEngine {
    static func buildAllGroups(
        items: [MediaItemRecord],
        faceClusters: [FaceClusterRecord]
    ) -> [AutoGroupRecord] {
        guard !items.isEmpty else { return [] }

        var groups: [AutoGroupRecord] = []
        groups.append(contentsOf: buildMediaTypeGroups(items))
        groups.append(contentsOf: buildContentGroups(items))
        groups.append(contentsOf: buildOCRTopicGroups(items))
        groups.append(contentsOf: buildPeopleGroups(items, faceClusters: faceClusters))
        groups.append(contentsOf: buildLocationGroups(items))
        groups.append(contentsOf: buildTimeEventGroups(items))
        groups.append(contentsOf: buildSourceAndSyncGroups(items))
        groups.append(contentsOf: buildNamespaceGroups(items))
        return groups
    }

    // 1. Media Types (Photos, HEIC, Shorts)
    private static func buildMediaTypeGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        var result: [AutoGroupRecord] = []
        let specs: [(MediaKind, String, String)] = [
            (.photo, "Standard Photos", "photo"),
            (.heic, "HEIC High-Efficiency", "camera.aperture"),
            (.shortVideo, "Shorts & Video Clips", "play.rectangle.fill")
        ]
        for (kind, title, icon) in specs {
            let matched = items.filter { $0.kind == kind }
            if !matched.isEmpty {
                result.append(AutoGroupRecord(
                    id: "type_\(kind.rawValue)",
                    category: .mediaType,
                    title: title,
                    subtitle: "\(matched.count) \(kind.displayName) item(s)",
                    systemImage: icon,
                    mediaItemIds: matched.map(\.id),
                    coverItem: matched.first
                ))
            }
        }
        return result
    }

    // 2. Smart Content & Tags
    private static func buildContentGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        var result: [AutoGroupRecord] = []
        let favorites = items.filter(\.isFavorite)
        if !favorites.isEmpty {
            result.append(AutoGroupRecord(
                id: "content_favorites",
                category: .content,
                title: "Favorites",
                subtitle: "\(favorites.count) starred item(s)",
                systemImage: "heart.fill",
                mediaItemIds: favorites.map(\.id),
                coverItem: favorites.first
            ))
        }

        let buckets: [(String, String, String, [String])] = [
            ("docs", "Documents & Receipts", "doc.richtext.fill", ["document", "receipt", "scan", "invoice", "pdf"]),
            ("boards", "Whiteboards & Diagrams", "rectangle.and.pencil.and.ellipsis", ["whiteboard", "architecture", "diagram", "slide"]),
            ("travel", "Nature & Travel", "leaf.fill", ["travel", "nature", "sunset", "beach", "drone", "mountain", "outdoor"]),
            ("demos", "Product & Demos", "sparkles.tv.fill", ["demo", "release", "short", "presentation"])
        ]

        for (key, title, icon, keywords) in buckets {
            let matched = items.filter { item in
                let tagBlob = (item.tags + [item.title, item.caption]).joined(separator: " ").lowercased()
                return keywords.contains { tagBlob.contains($0) }
            }
            if !matched.isEmpty {
                result.append(AutoGroupRecord(
                    id: "content_\(key)",
                    category: .content,
                    title: title,
                    subtitle: "ML Tags • \(matched.count) item(s)",
                    systemImage: icon,
                    mediaItemIds: matched.map(\.id),
                    coverItem: matched.first
                ))
            }
        }

        // Also create groups for top remaining custom user/ML tags
        var tagCounts: [String: [MediaItemRecord]] = [:]
        let coveredTags: Set<String> = ["short", "video", "google-picker", "iphone-library"]
        for item in items {
            for tag in item.tags where !coveredTags.contains(tag.lowercased()) {
                tagCounts[tag.lowercased(), default: []].append(item)
            }
        }
        for (tag, matched) in tagCounts.sorted(by: { $0.value.count > $1.value.count }).prefix(5) where matched.count >= 1 {
            let existingId = "content_tag_\(tag)"
            result.append(AutoGroupRecord(
                id: existingId,
                category: .content,
                title: "#\(tag.capitalized)",
                subtitle: "Auto-tag group • \(matched.count) item(s)",
                systemImage: "tag.fill",
                mediaItemIds: matched.map(\.id),
                coverItem: matched.first
            ))
        }

        return result
    }

    // 3. OCR Text Topics
    private static func buildOCRTopicGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        let topics: [(String, String, String, [String])] = [
            ("confidential", "Confidential & NDA Text", "lock.doc.fill", ["confidential", "nda", "internal only", "restricted"]),
            ("finance", "Invoices & Financials", "dollarsign.circle.fill", ["invoice", "total", "receipt", "tax", "payment"]),
            ("engineering", "Engineering & Sprints", "cpu.fill", ["sprint", "architecture", "microservices", "jira", "gateway", "q4"])
        ]
        var result: [AutoGroupRecord] = []
        for (key, title, icon, keywords) in topics {
            let matched = items.filter { item in
                let ocr = item.ocrText.lowercased()
                return !ocr.isEmpty && keywords.contains { ocr.contains($0) }
            }
            if !matched.isEmpty {
                result.append(AutoGroupRecord(
                    id: "ocr_\(key)",
                    category: .ocrTopic,
                    title: title,
                    subtitle: "OCR text match • \(matched.count) item(s)",
                    systemImage: icon,
                    mediaItemIds: matched.map(\.id),
                    coverItem: matched.first
                ))
            }
        }
        return result
    }

    // 4. People / Face Clusters
    private static func buildPeopleGroups(_ items: [MediaItemRecord], faceClusters: [FaceClusterRecord]) -> [AutoGroupRecord] {
        var result: [AutoGroupRecord] = []
        for cluster in faceClusters {
            let matched = items.filter { $0.faceClusterIds.contains(cluster.id) }
            if !matched.isEmpty {
                result.append(AutoGroupRecord(
                    id: "person_\(cluster.id.uuidString)",
                    category: .people,
                    title: cluster.displayName,
                    subtitle: cluster.isOfficeContact ? "Office Contact • \(matched.count) photo(s)" : "Personal • \(matched.count) photo(s)",
                    systemImage: "person.crop.circle.fill",
                    mediaItemIds: matched.map(\.id),
                    coverItem: matched.first
                ))
            }
        }
        return result
    }

    // 5. Location & Spatial Clustering (5km radius or named place)
    private static func buildLocationGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        var byPlace: [String: [MediaItemRecord]] = [:]
        var geoBuckets: [(center: CLLocation, items: [MediaItemRecord])] = []

        for item in items {
            if let place = item.metadata.placeName, !place.isEmpty {
                byPlace[place, default: []].append(item)
            } else if let lat = item.metadata.latitude, let lon = item.metadata.longitude {
                let loc = CLLocation(latitude: lat, longitude: lon)
                if let idx = geoBuckets.firstIndex(where: { $0.center.distance(from: loc) <= 5000 }) {
                    geoBuckets[idx].items.append(item)
                } else {
                    geoBuckets.append((center: loc, items: [item]))
                }
            }
        }

        var result: [AutoGroupRecord] = []
        for (place, matched) in byPlace.sorted(by: { $0.value.count > $1.value.count }) {
            result.append(AutoGroupRecord(
                id: "loc_\(place)",
                category: .location,
                title: place,
                subtitle: "Location cluster • \(matched.count) item(s)",
                systemImage: "mappin.and.ellipse",
                mediaItemIds: matched.map(\.id),
                coverItem: matched.first
            ))
        }
        for (idx, bucket) in geoBuckets.enumerated() {
            let title = String(format: "Area (%.2f, %.2f)", bucket.center.coordinate.latitude, bucket.center.coordinate.longitude)
            result.append(AutoGroupRecord(
                id: "geo_\(idx)",
                category: .location,
                title: title,
                subtitle: "5km GPS cluster • \(bucket.items.count) item(s)",
                systemImage: "location.circle.fill",
                mediaItemIds: bucket.items.map(\.id),
                coverItem: bucket.items.first
            ))
        }
        return result
    }

    // 6. Time & Event Clusters
    private static func buildTimeEventGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        let cal = Calendar.current
        let now = Date()

        var result: [AutoGroupRecord] = []
        let today = items.filter { cal.isDateInToday($0.capturedAt) }
        if !today.isEmpty {
            result.append(AutoGroupRecord(
                id: "time_today",
                category: .timeEvent,
                title: "Today's Captures",
                subtitle: "\(today.count) item(s) captured today",
                systemImage: "sun.max.fill",
                mediaItemIds: today.map(\.id),
                coverItem: today.first
            ))
        }

        let sevenDaysAgo = cal.date(byAdding: .day, value: -7, to: now) ?? now
        let recentWeek = items.filter { $0.capturedAt >= sevenDaysAgo }
        if !recentWeek.isEmpty {
            result.append(AutoGroupRecord(
                id: "time_week",
                category: .timeEvent,
                title: "Last 7 Days",
                subtitle: "Recent event window • \(recentWeek.count) item(s)",
                systemImage: "calendar.badge.clock",
                mediaItemIds: recentWeek.map(\.id),
                coverItem: recentWeek.first
            ))
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        var byMonth: [String: [MediaItemRecord]] = [:]
        for item in items {
            let key = formatter.string(from: item.capturedAt)
            byMonth[key, default: []].append(item)
        }
        for (month, matched) in byMonth {
            result.append(AutoGroupRecord(
                id: "time_month_\(month)",
                category: .timeEvent,
                title: month,
                subtitle: "Monthly timeline • \(matched.count) item(s)",
                systemImage: "calendar",
                mediaItemIds: matched.map(\.id),
                coverItem: matched.first
            ))
        }
        return result
    }

    // 7. Source & Sync State
    private static func buildSourceAndSyncGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        var result: [AutoGroupRecord] = []
        let iphoneItems = items.filter { $0.localAssetIdentifier != nil || $0.tags.contains("iphone-library") }
        if !iphoneItems.isEmpty {
            result.append(AutoGroupRecord(
                id: "src_iphone",
                category: .syncSource,
                title: "iPhone Internal Library",
                subtitle: "\(iphoneItems.count) item(s) from Camera Roll",
                systemImage: "iphone",
                mediaItemIds: iphoneItems.map(\.id),
                coverItem: iphoneItems.first
            ))
        }

        let googleItems = items.filter { $0.googleMediaId != nil || $0.tags.contains("google-picker") }
        if !googleItems.isEmpty {
            result.append(AutoGroupRecord(
                id: "src_google",
                category: .syncSource,
                title: "Google Photos Cloud",
                subtitle: "\(googleItems.count) synced cloud item(s)",
                systemImage: "cloud.fill",
                mediaItemIds: googleItems.map(\.id),
                coverItem: googleItems.first
            ))
        }

        let pending = items.filter { $0.syncState == .pendingUpload || $0.syncState == .failed }
        if !pending.isEmpty {
            result.append(AutoGroupRecord(
                id: "src_pending",
                category: .syncSource,
                title: "Pending Cloud Backup",
                subtitle: "\(pending.count) queued item(s)",
                systemImage: "icloud.and.arrow.up",
                mediaItemIds: pending.map(\.id),
                coverItem: pending.first
            ))
        }
        return result
    }

    // 8. Namespaces (Personal, Office, Needs Review)
    private static func buildNamespaceGroups(_ items: [MediaItemRecord]) -> [AutoGroupRecord] {
        var result: [AutoGroupRecord] = []
        for ns in NamespaceType.allCases {
            let matched = items.filter { $0.namespace == ns }
            if !matched.isEmpty {
                result.append(AutoGroupRecord(
                    id: "ns_\(ns.rawValue)",
                    category: .namespace,
                    title: "\(ns.displayName) Vault",
                    subtitle: "\(matched.count) item(s)",
                    systemImage: ns.systemImage,
                    mediaItemIds: matched.map(\.id),
                    coverItem: matched.first
                ))
            }
        }
        return result
    }
}
