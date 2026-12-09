import SwiftUI

struct LibraryGridView: View {
    @Bindable var store: AppStore
    @State private var showPhotoKitPicker = false
    @State private var inspectedItem: MediaItemRecord?
    @State private var showBulkTagPrompt = false
    @State private var bulkTagInput = ""

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 155), spacing: 5)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                namespacePillHeader
                filterChipsBar
                syncStatusBar

                if store.mediaItems.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 5) {
                            ForEach(store.mediaItems) { item in
                                MediaGridCell(
                                    item: item,
                                    isSelecting: store.isSelecting,
                                    isSelected: store.selectedItemIds.contains(item.id)
                                )
                                .onTapGesture {
                                    if store.isSelecting {
                                        if store.selectedItemIds.contains(item.id) {
                                            store.selectedItemIds.remove(item.id)
                                        } else {
                                            store.selectedItemIds.insert(item.id)
                                        }
                                    } else {
                                        inspectedItem = item
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                }

                if store.isSelecting && !store.selectedItemIds.isEmpty {
                    bulkActionToolbar
                }
            }
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("Vault")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $store.searchQuery, prompt: "Search Vault (FTS5 OCR)")
            .onChange(of: store.searchQuery) { _, _ in
                Task { await store.reloadMedia() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(store.isSelecting ? "Done" : "Select") {
                        store.isSelecting.toggle()
                        if !store.isSelecting { store.selectedItemIds.removeAll() }
                    }
                    .fontWeight(.medium)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await store.startGooglePickerImport() }
                        } label: {
                            Label("Import from Google Photos Picker", systemImage: "cloud.fill")
                        }
                        Button {
                            showPhotoKitPicker = true
                        } label: {
                            Label("Pick from iPhone Camera Roll", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            Task { await store.syncNewInternalIPhonePhotos() }
                        } label: {
                            Label("Auto-Sync Internal iPhone Photos", systemImage: "iphone.and.arrow.forward")
                        }
                        Divider()
                        Button {
                            Task { await store.syncNow() }
                        } label: {
                            Label("Run Delta & Resumable Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                    }
                }
            }
            .sheet(isPresented: $showPhotoKitPicker) {
                SystemPhotoPickerSheet { assets in
                    Task { await store.importLocalAssets(assets) }
                }
            }
            .sheet(item: $inspectedItem) { item in
                MediaDetailSheet(item: item, store: store)
            }
            .alert("Bulk Add Tag", isPresented: $showBulkTagPrompt) {
                TextField("e.g. q4-review, receipt", text: $bulkTagInput)
                Button("Apply") {
                    let tag = bulkTagInput
                    bulkTagInput = ""
                    Task { await store.bulkAddTag(tag) }
                }
                Button("Cancel", role: .cancel) { bulkTagInput = "" }
            }
        }
    }

    private var namespacePillHeader: some View {
        HStack(spacing: 6) {
            ForEach(NamespaceType.allCases) { ns in
                let isSelected = store.activeNamespace == ns
                Button {
                    Task { await store.switchNamespace(to: ns) }
                } label: {
                    HStack(spacing: 5) {
                        if ns == .office {
                            Image(systemName: "lock.fill").font(.caption2)
                        }
                        Text(ns.displayName)
                            .font(PhotoPulseFont.caption(12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(isSelected ? PhotoPulseTheme.royalBlue : Color.clear)
                    .foregroundStyle(isSelected ? .white : PhotoPulseTheme.deepNavy)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(PhotoPulseTheme.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(PhotoPulseTheme.subtleBorder, lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "All", isActive: store.selectedKindFilter == nil && !store.favoritesOnly && store.selectedTagFilter == nil) {
                    store.selectedKindFilter = nil
                    store.selectedTagFilter = nil
                    store.favoritesOnly = false
                    Task { await store.reloadMedia() }
                }
                ForEach(MediaKind.allCases, id: \.self) { kind in
                    FilterChip(title: kind.displayName, isActive: store.selectedKindFilter == kind) {
                        store.selectedKindFilter = (store.selectedKindFilter == kind) ? nil : kind
                        Task { await store.reloadMedia() }
                    }
                }
                FilterChip(title: "Favorites", isActive: store.favoritesOnly) {
                    store.favoritesOnly.toggle()
                    Task { await store.reloadMedia() }
                }
                ForEach(store.allAvailableTags.prefix(8), id: \.self) { tag in
                    FilterChip(title: "#\(tag)", isActive: store.selectedTagFilter == tag) {
                        store.selectedTagFilter = (store.selectedTagFilter == tag) ? nil : tag
                        Task { await store.reloadMedia() }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private var syncStatusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: store.syncMetrics.isOffline ? "wifi.slash" : "lock.shield.fill")
                .foregroundStyle(store.syncMetrics.isOffline ? .orange : PhotoPulseTheme.royalBlue)
            Text("Private. Organized. Encrypted.")
                .font(PhotoPulseFont.caption(12, weight: .semibold))
                .foregroundStyle(PhotoPulseTheme.deepNavy)
            Spacer()
            Text("\(store.mediaItems.count) items")
                .font(PhotoPulseFont.mono(11))
                .foregroundStyle(.secondary)
            if store.syncMetrics.pendingUploads > 0 {
                Text("• \(store.syncMetrics.pendingUploads) queued")
                    .font(PhotoPulseFont.caption(11, weight: .medium))
                    .foregroundStyle(PhotoPulseTheme.royalBlue)
            }
            if store.isBusy {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PhotoPulseTheme.cardSurface)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var bulkActionToolbar: some View {
        HStack {
            Text("\(store.selectedItemIds.count) selected")
                .font(.caption.bold())
            Spacer()
            Button { showBulkTagPrompt = true } label: {
                Label("Tag", systemImage: "tag")
            }
            Menu("Move") {
                Button("Personal") { Task { await store.bulkMoveSelected(to: .personal) } }
                Button("Office") { Task { await store.bulkMoveSelected(to: .office) } }
            }
            Button(role: .destructive) {
                Task { await store.bulkDeleteSelected() }
            } label: {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Media in \(store.activeNamespace.displayName)", systemImage: store.activeNamespace.systemImage)
        } description: {
            Text("Private. Organized. Encrypted. Import from Google Photos Picker or your iPhone Camera Roll.")
        } actions: {
            Button("Import via Google Picker") {
                Task { await store.startGooglePickerImport() }
            }
            .buttonStyle(.borderedProminent)
            .tint(PhotoPulseTheme.royalBlue)
        }
    }
}

private struct FilterChip: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PhotoPulseFont.caption(12, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isActive ? PhotoPulseTheme.royalBlue : PhotoPulseTheme.cardSurface)
                .foregroundStyle(isActive ? .white : PhotoPulseTheme.deepNavy)
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(isActive ? Color.clear : PhotoPulseTheme.subtleBorder, lineWidth: 1)
                )
        }
    }
}

struct MediaGridCell: View {
    let item: MediaItemRecord
    let isSelecting: Bool
    let isSelected: Bool
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            Rectangle()
                .fill(Color(.secondarySystemFill))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: item.kind == .shortVideo ? "video.fill" : "photo")
                            .foregroundStyle(.secondary)
                    }
                }
                .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)

            HStack(spacing: 4) {
                if item.kind == .shortVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(String(format: "%.0fs", item.metadata.durationSeconds ?? 0)).font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55))
                    .clipShape(Capsule())
                } else if item.kind == .heic {
                    Text("HEIC")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55))
                        .clipShape(Capsule())
                }
                Spacer()
                Image(systemName: item.syncState == .synced ? "lock.fill" : item.syncState.badgeSymbol)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(5)
                    .background(.black.opacity(0.55))
                    .clipShape(Circle())
            }
            .foregroundStyle(.white)
            .padding(6)

            if isSelecting {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? PhotoPulseTheme.royalBlue : .white)
                            .padding(6)
                    }
                    Spacer()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: item.id) {
            thumbnail = await MediaPipeline.shared.loadDecryptedThumbnail(for: item)
        }
    }
}

struct MediaDetailSheet: View {
    let item: MediaItemRecord
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var fullImage: UIImage?
    @State private var newTag = ""
    @State private var exportStatus: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let fullImage {
                        Image(uiImage: fullImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 360)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                            .frame(height: 220)
                            .overlay { ProgressView() }
                    }

                    ShowcaseCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Classification & Security")
                                .font(.subheadline.bold())
                            LabeledContent("Namespace", value: item.namespace.displayName)
                            LabeledContent("Classification", value: "\(item.classificationState.rawValue) (\(Int(item.classificationConfidence * 100))%)")
                            LabeledContent("Sync State", value: item.syncState.rawValue)
                            LabeledContent("SHA-256", value: String(item.sha256.prefix(16)) + "...")
                        }
                        .font(.subheadline)
                    }

                    if !item.ocrText.isEmpty {
                        ShowcaseCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("On-Device Vision OCR (FTS5)")
                                    .font(.subheadline.bold())
                                Text(item.ocrText)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    ShowcaseCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Tags").font(.subheadline.bold())
                            Text(item.tags.isEmpty ? "No tags yet" : item.tags.map { "#\($0)" }.joined(separator: "  "))
                                .font(.subheadline)
                            HStack {
                                TextField("Add tag...", text: $newTag)
                                    .textFieldStyle(.roundedBorder)
                                Button("Add") {
                                    let t = newTag
                                    newTag = ""
                                    Task { await store.addTag(t, to: item) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(PhotoPulseTheme.royalBlue)
                            }
                        }
                    }

                    ShowcaseCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Metadata & Preservation").font(.subheadline.bold())
                            LabeledContent("Filename", value: item.metadata.originalFilename)
                            LabeledContent("Dimensions", value: "\(item.metadata.width) x \(item.metadata.height)")
                            if let place = item.metadata.placeName {
                                LabeledContent("Location", value: place)
                            }
                            if let make = item.metadata.cameraMake {
                                LabeledContent("Camera", value: "\(make) \(item.metadata.cameraModel ?? "")")
                            }
                        }
                        .font(.caption)
                    }

                    HStack(spacing: 12) {
                        Button {
                            Task {
                                await store.moveItem(item, to: item.namespace == .office ? .personal : .office)
                                dismiss()
                            }
                        } label: {
                            Label(
                                item.namespace == .office ? "Move to Personal" : "Move to Office",
                                systemImage: "folder.badge.gearshape"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Task { await exportToCameraRoll() }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                    }

                    if let exportStatus {
                        Text(exportStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await store.toggleFavorite(item) }
                    } label: {
                        Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                            .foregroundStyle(item.isFavorite ? .red : .primary)
                    }
                }
            }
            .task {
                if item.kind == .shortVideo {
                    fullImage = await MediaPipeline.shared.loadDecryptedThumbnail(for: item)
                } else if let path = item.encryptedFileRelativePath,
                          let data = try? await CryptoVault.shared.decryptData(relativePath: path, namespace: item.namespace) {
                    fullImage = UIImage(data: data)
                }
            }
        }
    }

    private func exportToCameraRoll() async {
        guard let relPath = item.encryptedFileRelativePath else { return }
        do {
            let ext = item.kind == .shortVideo ? "mp4" : (item.kind == .heic ? "heic" : "jpg")
            let tmp = try await CryptoVault.shared.decryptToTemporaryURL(relativePath: relPath, namespace: item.namespace, fileExtension: ext)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await PhotoKitBridge.shared.exportToCameraRoll(
                fileURL: tmp,
                isVideo: item.kind == .shortVideo,
                namespace: item.namespace,
                policy: store.dlpPolicy
            )
            exportStatus = "Exported to iOS Camera Roll."
        } catch {
            exportStatus = error.localizedDescription
        }
    }
}
