import SwiftUI
import AVKit

struct ShortsFeedView: View {
    @Bindable var store: AppStore
    @State private var trimmingItem: MediaItemRecord?

    var body: some View {
        NavigationStack {
            Group {
                if store.shortsInActiveNamespace.isEmpty {
                    ContentUnavailableView {
                        Label("No Shorts in \(store.activeNamespace.displayName)", systemImage: "play.rectangle.on.rectangle")
                    } description: {
                        Text("Import vertical clips or generate a sample Short to experience looping playback and frame-accurate trimming.")
                    } actions: {
                        Button("Generate Sample Short") {
                            Task { await createDemoShort() }
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PhotoPulseTheme.cinemaBg)
                    .preferredColorScheme(.dark)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(store.shortsInActiveNamespace) { shortItem in
                                ShortPlayerCard(
                                    item: shortItem,
                                    onTrimTapped: { trimmingItem = shortItem },
                                    onFavoriteTapped: { Task { await store.toggleFavorite(shortItem) } }
                                )
                                .containerRelativeFrame([.horizontal, .vertical])
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .background(PhotoPulseTheme.cinemaBg)
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle("Shorts Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(PhotoPulseTheme.cinemaBg, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await createDemoShort() }
                    } label: {
                        Image(systemName: "video.badge.plus")
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                    }
                }
            }
            .sheet(item: $trimmingItem) { item in
                ShortTrimmerStudioView(item: item, store: store)
            }
        }
    }

    private func createDemoShort() async {
        do {
            let url = try await MediaPipeline.shared.generateSampleShortVideo(
                title: "\(store.activeNamespace.displayName) Short",
                durationSeconds: 6.0,
                accent: store.activeNamespace == .office ? .systemIndigo : .systemBlue
            )
            _ = try await SyncEngine.shared.ingestVideoFile(
                url: url,
                filename: "Short_\(Int(Date().timeIntervalSince1970)).mp4",
                explicitNamespace: store.activeNamespace == .review ? .personal : store.activeNamespace,
                extraTags: ["short"]
            )
            try? FileManager.default.removeItem(at: url)
            await store.reloadAll()
        } catch {
            store.statusBanner = error.localizedDescription
        }
    }
}

private struct ShortPlayerCard: View {
    let item: MediaItemRecord
    let onTrimTapped: () -> Void
    let onFavoriteTapped: () -> Void

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var tempURL: URL?
    @State private var isMuted: Bool = false
    @State private var isPlaying: Bool = true
    @State private var filmstrip: [UIImage] = []

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 8)

            // Framed 9:16 Cinema Video Viewport matching Canva Slide 1 & 2
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(PhotoPulseTheme.cinemaCard)
                    .overlay {
                        if let player {
                            VideoPlayer(player: player)
                                .disabled(true)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        } else {
                            ProgressView().tint(.white)
                        }
                    }

                HStack {
                    Text(item.namespace.displayName.uppercased())
                        .font(.caption2.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(item.namespace == .office ? PhotoPulseTheme.indigoAccent : PhotoPulseTheme.royalBlue)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    Spacer()
                    Text("HD • HEVC")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.45))
                        .clipShape(Capsule())
                }
                .padding(12)
            }
            .aspectRatio(9.0 / 13.5, contentMode: .fit)
            .padding(.horizontal, 26)

            // Playback + Timecode + Quick Actions Row
            HStack(spacing: 16) {
                Button {
                    isPlaying.toggle()
                    if isPlaying { player?.play() } else { player?.pause() }
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                }

                Text(String(format: "00:00.00 / 00:%05.2f", item.metadata.durationSeconds ?? 6.0))
                    .font(PhotoPulseFont.mono(12))
                    .foregroundStyle(.white.opacity(0.85))

                Spacer()

                Button(action: onFavoriteTapped) {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(item.isFavorite ? .red : .white)
                }
                Button {
                    isMuted.toggle()
                    player?.isMuted = isMuted
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(.white)
                }
                Button(action: onTrimTapped) {
                    Label("Trim", systemImage: "scissors")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(PhotoPulseTheme.royalBlue)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 22)

            // Inline Blue-Framed Trimmer Strip Preview matching Slide 1 & 2
            Button(action: onTrimTapped) {
                VStack(spacing: 8) {
                    HStack(spacing: 2) {
                        if filmstrip.isEmpty {
                            ForEach(0..<8, id: \.self) { idx in
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(PhotoPulseTheme.royalBlue.opacity(0.25 + Double(idx) * 0.06))
                                    .frame(height: 44)
                            }
                        } else {
                            ForEach(Array(filmstrip.enumerated()), id: \.offset) { _, frame in
                                Image(uiImage: frame)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(height: 44)
                                    .clipped()
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(PhotoPulseTheme.royalBlue, lineWidth: 2.5)
                    )

                    Text("Frame-accurate trimming")
                        .font(PhotoPulseFont.caption(12, weight: .semibold))
                        .foregroundStyle(PhotoPulseTheme.royalBlue)

                    Text("\(item.metadata.width) × \(item.metadata.height) • 60 fps • Encrypted")
                        .font(PhotoPulseFont.mono(10))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 22)
        }
        .background(PhotoPulseTheme.cinemaBg)
        .task(id: item.id) {
            await loadEncryptedVideo()
        }
        .onDisappear {
            player?.pause()
            player = nil
            looper = nil
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    private func loadEncryptedVideo() async {
        guard let rel = item.encryptedFileRelativePath else { return }
        do {
            let decryptedURL = try await CryptoVault.shared.decryptToTemporaryURL(
                relativePath: rel,
                namespace: item.namespace,
                fileExtension: "mp4"
            )
            self.tempURL = decryptedURL
            let assetItem = AVPlayerItem(url: decryptedURL)
            let queue = AVQueuePlayer(playerItem: assetItem)
            let loop = AVPlayerLooper(player: queue, templateItem: assetItem)
            self.player = queue
            self.looper = loop
            queue.play()
            self.filmstrip = await MediaPipeline.shared.generateFilmstrip(from: decryptedURL, count: 8)
        } catch {
            // Preview fallback
        }
    }
}

struct ShortTrimmerStudioView: View {
    let item: MediaItemRecord
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var filmstrip: [UIImage] = []
    @State private var startSeconds: Double = 0
    @State private var endSeconds: Double = 5
    @State private var totalDuration: Double = 5
    @State private var sourceURL: URL?
    @State private var isExporting = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Frame-Accurate Shorts Trimmer")
                    .font(.headline)

                if filmstrip.isEmpty {
                    ProgressView("Generating keyframe filmstrip...")
                        .frame(height: 84)
                } else {
                    HStack(spacing: 2) {
                        ForEach(Array(filmstrip.enumerated()), id: \.offset) { _, frame in
                            Image(uiImage: frame)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 80)
                                .clipped()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(PhotoPulseTheme.royalBlue, lineWidth: 2)
                    )
                }

                ShowcaseCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(String(format: "Start: %.1fs", startSeconds))
                            .font(.caption.monospacedDigit())
                        Slider(value: $startSeconds, in: 0...max(0.5, endSeconds - 0.5))
                            .tint(PhotoPulseTheme.royalBlue)

                        Text(String(format: "End: %.1fs (Clip Length: %.1fs)", endSeconds, endSeconds - startSeconds))
                            .font(.caption.monospacedDigit())
                        Slider(value: $endSeconds, in: min(totalDuration, startSeconds + 0.5)...max(1.0, totalDuration))
                            .tint(PhotoPulseTheme.royalBlue)
                    }
                }

                if let errorMsg {
                    Text(errorMsg).font(.caption).foregroundStyle(.red)
                }

                Button {
                    Task { await saveTrimmedShort() }
                } label: {
                    if isExporting {
                        ProgressView().tint(.white)
                    } else {
                        Label("Save Trimmed Short & Queue Sync", systemImage: "checkmark.circle.fill")
                    }
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(isExporting || sourceURL == nil)

                Spacer()
            }
            .padding()
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("Trim Short")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                let dur = max(1.0, item.metadata.durationSeconds ?? 5.0)
                totalDuration = dur
                endSeconds = dur
                if let rel = item.encryptedFileRelativePath,
                   let tmp = try? await CryptoVault.shared.decryptToTemporaryURL(relativePath: rel, namespace: item.namespace, fileExtension: "mp4") {
                    sourceURL = tmp
                    filmstrip = await MediaPipeline.shared.generateFilmstrip(from: tmp, count: 8)
                }
            }
            .onDisappear {
                if let sourceURL { try? FileManager.default.removeItem(at: sourceURL) }
            }
        }
    }

    private func saveTrimmedShort() async {
        guard let sourceURL else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let trimmedURL = try await MediaPipeline.shared.trimShortVideo(
                sourceURL: sourceURL,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                metadata: item.metadata
            )
            defer { try? FileManager.default.removeItem(at: trimmedURL) }
            _ = try await SyncEngine.shared.ingestVideoFile(
                url: trimmedURL,
                filename: "Trimmed_\(item.title)",
                explicitNamespace: item.namespace,
                extraTags: item.tags + ["trimmed"]
            )
            await store.reloadAll()
            dismiss()
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}
