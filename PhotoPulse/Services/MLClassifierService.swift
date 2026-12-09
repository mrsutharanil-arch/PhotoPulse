import Foundation
import Vision
import CoreLocation
import UIKit

struct MLAnalysisResult: Sendable {
    let ocrText: String
    let contentTags: [String]
    let faceCount: Int
    let faceFeaturePrints: [Data]
}

struct ClassificationDecision: Sendable {
    let targetNamespace: NamespaceType
    let state: ClassificationState
    let confidence: Double
    let suggestedTags: [String]
    let matchedRuleNames: [String]
}

actor MLClassifierService {
    static let shared = MLClassifierService()

    // MARK: - On-Device Vision Analysis (OCR + Faces + Content Tags)

    func analyzeImage(data: Data) async -> MLAnalysisResult {
        guard let cgImage = UIImage(data: data)?.cgImage else {
            return MLAnalysisResult(ocrText: "", contentTags: [], faceCount: 0, faceFeaturePrints: [])
        }

        let ocrText = recognizeText(in: cgImage)
        let tags = classifyImageContent(in: cgImage)
        let (faceCount, prints) = detectFacesAndFeaturePrints(in: cgImage)

        return MLAnalysisResult(
            ocrText: ocrText,
            contentTags: tags,
            faceCount: faceCount,
            faceFeaturePrints: prints
        )
    }

    private func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let observations = request.results ?? []
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    private func classifyImageContent(in cgImage: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let observations = request.results ?? []
        return observations
            .filter { $0.confidence >= 0.35 }
            .prefix(5)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    private func detectFacesAndFeaturePrints(in cgImage: CGImage) -> (Int, [Data]) {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([faceRequest])
        let faces = faceRequest.results ?? []
        guard !faces.isEmpty else { return (0, []) }

        var prints: [Data] = []
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)

        for face in faces.prefix(4) {
            let rect = CGRect(
                x: face.boundingBox.origin.x * width,
                y: (1.0 - face.boundingBox.origin.y - face.boundingBox.size.height) * height,
                width: face.boundingBox.size.width * width,
                height: face.boundingBox.size.height * height
            )
            if let cropped = cgImage.cropping(to: rect) {
                let fpReq = VNGenerateImageFeaturePrintRequest()
                let fpHandler = VNImageRequestHandler(cgImage: cropped, options: [:])
                try? fpHandler.perform([fpReq])
                if let obs = fpReq.results?.first,
                   let data = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true) {
                    prints.append(data)
                }
            }
        }
        return (faces.count, prints)
    }

    // MARK: - On-Device Face Clustering

    func assignFaceClusters(
        prints: [Data],
        namespace: NamespaceType,
        mediaId: UUID,
        database: EncryptedDatabase
    ) async -> [UUID] {
        guard !prints.isEmpty else { return [] }
        var existing = (try? await database.fetchFaceClusters(namespace: namespace)) ?? []
        var matchedClusterIds: [UUID] = []

        for printData in prints {
            guard let obs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: printData) else {
                continue
            }
            var bestClusterIndex: Int?
            var bestDistance: Float = Float.greatestFiniteMagnitude

            for (idx, cluster) in existing.enumerated() {
                if let clusterObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: cluster.featurePrintData) {
                    var distance: Float = 999
                    try? obs.computeDistance(&distance, to: clusterObs)
                    if distance < 0.72 && distance < bestDistance {
                        bestDistance = distance
                        bestClusterIndex = idx
                    }
                }
            }

            if let idx = bestClusterIndex {
                existing[idx].occurrenceCount += 1
                try? await database.upsertFaceCluster(existing[idx])
                matchedClusterIds.append(existing[idx].id)
            } else {
                let newCluster = FaceClusterRecord(
                    id: UUID(),
                    namespace: namespace,
                    displayName: "Person \(existing.count + 1)",
                    sampleMediaId: mediaId,
                    featurePrintData: printData,
                    occurrenceCount: 1,
                    isOfficeContact: namespace == .office
                )
                try? await database.upsertFaceCluster(newCluster)
                existing.append(newCluster)
                matchedClusterIds.append(newCluster.id)
            }
        }
        return Array(Set(matchedClusterIds))
    }

    // MARK: - Personal vs. Office Rule Engine

    func evaluateRules(
        ocrText: String,
        contentTags: [String],
        capturedAt: Date,
        latitude: Double?,
        longitude: Double?,
        explicitNamespace: NamespaceType?,
        rules: [ClassificationRule],
        policy: ManagedDLPPolicy
    ) -> ClassificationDecision {
        if let explicitNamespace, explicitNamespace != .review {
            return ClassificationDecision(
                targetNamespace: explicitNamespace,
                state: .userConfirmed,
                confidence: 1.0,
                suggestedTags: contentTags,
                matchedRuleNames: ["User Selected Namespace"]
            )
        }

        var officeScore = 0.0
        var personalScore = 0.0
        var autoTags: Set<String> = Set(contentTags)
        var matchedRules: [String] = []

        let lowerOCR = ocrText.lowercased()
        let lowerTags = contentTags.map { $0.lowercased() }

        for rule in rules.filter(\.isEnabled).sorted(by: { $0.priority < $1.priority }) {
            var matched = false
            switch rule.conditionKind {
            case .ocrKeyword:
                let keywords = rule.pattern.lowercased().split(separator: "|").map(String.init)
                matched = keywords.contains { lowerOCR.contains($0.trimmingCharacters(in: .whitespaces)) }
            case .contentTag:
                let patterns = rule.pattern.lowercased().split(separator: "|").map(String.init)
                matched = patterns.contains { pat in lowerTags.contains(where: { $0.contains(pat) }) }
            case .geofence:
                if let lat = latitude, let lon = longitude {
                    let captureLoc = CLLocation(latitude: lat, longitude: lon)
                    let officeLoc = CLLocation(latitude: policy.officeLatitude, longitude: policy.officeLongitude)
                    matched = captureLoc.distance(from: officeLoc) <= policy.officeRadiusMeters
                }
            case .workHours:
                let cal = Calendar.current
                let weekday = cal.component(.weekday, from: capturedAt)
                let hour = cal.component(.hour, from: capturedAt)
                matched = (2...6).contains(weekday) && (9...18).contains(hour)
            case .accountSource:
                matched = false
            }

            if matched {
                matchedRules.append(rule.name)
                autoTags.formUnion(rule.autoTags)
                if rule.targetNamespace == .office {
                    officeScore += rule.weight
                } else if rule.targetNamespace == .personal {
                    personalScore += rule.weight
                }
            }
        }

        let delta = officeScore - personalScore
        if officeScore >= 0.75 && delta >= 0.35 {
            return ClassificationDecision(
                targetNamespace: .office,
                state: .autoAssigned,
                confidence: min(0.99, officeScore),
                suggestedTags: Array(autoTags).sorted(),
                matchedRuleNames: matchedRules
            )
        } else if officeScore >= 0.40 {
            return ClassificationDecision(
                targetNamespace: .review,
                state: .needsReview,
                confidence: officeScore,
                suggestedTags: Array(autoTags).sorted(),
                matchedRuleNames: matchedRules
            )
        } else {
            return ClassificationDecision(
                targetNamespace: .personal,
                state: .autoAssigned,
                confidence: max(0.75, 1.0 - officeScore),
                suggestedTags: Array(autoTags).sorted(),
                matchedRuleNames: matchedRules
            )
        }
    }

    static func defaultRules() -> [ClassificationRule] {
        [
            ClassificationRule(
                id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                name: "Confidential / NDA / Invoice OCR",
                priority: 1,
                conditionKind: .ocrKeyword,
                pattern: "confidential|nda|invoice|sprint|architecture|jira|whiteboard",
                targetNamespace: .office,
                autoTags: ["office", "document"],
                weight: 0.85,
                isEnabled: true
            ),
            ClassificationRule(
                id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
                name: "Office HQ Geofence",
                priority: 2,
                conditionKind: .geofence,
                pattern: "HQ_150M",
                targetNamespace: .office,
                autoTags: ["office-site"],
                weight: 0.80,
                isEnabled: true
            ),
            ClassificationRule(
                id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
                name: "Document / Slide Content Tag",
                priority: 3,
                conditionKind: .contentTag,
                pattern: "document|receipt|screenshot|sign|text",
                targetNamespace: .office,
                autoTags: ["scan"],
                weight: 0.45,
                isEnabled: true
            ),
            ClassificationRule(
                id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
                name: "Working Hours Heuristic",
                priority: 4,
                conditionKind: .workHours,
                pattern: "MON-FRI_09-18",
                targetNamespace: .office,
                autoTags: ["work-hours"],
                weight: 0.30,
                isEnabled: true
            )
        ]
    }
}
