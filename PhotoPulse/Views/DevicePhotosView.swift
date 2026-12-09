import SwiftUI
import Photos

struct DevicePhotosView: View {
    @Bindable var store: AppStore
    @State private var selectedIds: Set<String> = []
    @State private var targetRouting: NamespaceType? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 155), spacing: 5)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                autoSyncStatusCard
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                switch store.devicePhotoAuthStatus {
                case .authorized, .limited:
                    if store.deviceAssets.isEmpty {
                        ContentUnavailableView(
                            "No Internal iPhone Photos Found",
                            systemImage: "iphone.and.arrow.forward",
                            description: Text("Capture a photo or video on your iPhone, or adjust Limited Library selection.")
                        )
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("Recent Captures")
                                        .font(PhotoPulseFont.headline(16))
                                        .foregroundStyle(PhotoPulseTheme.deepNavy)
                                    Spacer()
                                    let syncedCount = store.deviceAssets.filter { store.importedLocalAssetIds.contains($0.localIdentifier) }.count
                                    Text("\(syncedCount)/\(store.deviceAssets.count) in Vault")
                                        .font(PhotoPulseFont.mono(11))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12)

                                LazyVGrid(columns: columns, spacing: 5) {
                                    ForEach(store.deviceAssets) { asset in
                                        let isSynced = store.importedLocalAssetIds.contains(asset.localIdentifier)
                                        let isSelected = selectedIds.contains(asset.localIdentifier)
                                        DeviceAssetCell(
                                            asset: asset,
                                            isSynced: isSynced,
                                            isSelected: isSelected
                                        )
                                        .onTapGesture {
                                            if isSelected {
                                                selectedIds.remove(asset.localIdentifier)
                                            } else {
                                                selectedIds.insert(asset.localIdentifier)
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                            }
                            .padding(.bottom, 16)
                        }
                    }

                    if !selectedIds.isEmpty {
                        importSelectionBar
                    }

                case .notDetermined:
                    ContentUnavailableView {
                        Label("Connect Internal iPhone Photos", systemImage: "photo.stack.fill")
                    } description: {
                        Text("Grant Photo Library access so PhotoPulse can scan your iPhone Camera Roll, preserve HEIC/EXIF metadata, and auto-route Personal vs. Office captures.")
                    } actions: {
                        Button("Allow iPhone Photo Access") {
                            Task { await store.requestInternalIPhonePhotoAccess() }
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .padding(.horizontal, 32)
                    }

                default:
                    ContentUnavailableView {
                        Label("iPhone Photo Access Restricted", systemImage: "hand.raised.fill")
                    } description: {
                        Text("Enable Photo Library access in iOS Settings to sync internal iPhone photos.")
                    } actions: {
                        Button("Open iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .padding(.horizontal, 32)
                    }
                }
            }
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("iPhone Photos")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.devicePhotoAuthStatus == .limited {
                        Button("Manage") {
                            PhotoKitBridge.shared.presentLimitedLibraryPicker()
                        }
                    }
                    Button {
                        Task { await store.syncNewInternalIPhonePhotos() }
                    } label: {
                        Label("Sync New", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                    }
                    .disabled(store.devicePhotoAuthStatus != .authorized && store.devicePhotoAuthStatus != .limited)
                }
            }
            .task {
                await store.refreshInternalIPhonePhotos()
            }
        }
    }

    private var autoSyncStatusCard: some View {
        ShowcaseCard(padding: 14) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    FeatureIconBadge(
                        systemImage: store.autoSyncNewIPhoneCaptures ? "arrow.triangle.2.circlepath" : "iphone",
                        background: store.autoSyncNewIPhoneCaptures ? PhotoPulseTheme.royalBlue : Color(.systemGray)
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.autoSyncNewIPhoneCaptures ? "Auto-Sync Active" : "Manual Sync Mode")
                            .font(PhotoPulseFont.headline(14))
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                        Text("New captures are encrypted & grouped automatically")
                            .font(PhotoPulseFont.caption(12, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $store.autoSyncNewIPhoneCaptures)
                        .labelsHidden()
                        .tint(PhotoPulseTheme.royalBlue)
                }

                Divider()

                HStack {
                    Text("Routing Destination")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Destination", selection: $targetRouting) {
                        Text("Auto ML (Personal / Office)").tag(NamespaceType?.none)
                        Text("Force Personal").tag(NamespaceType?.some(.personal))
                        Text("Force Office").tag(NamespaceType?.some(.office))
                    }
                    .pickerStyle(.menu)
                    .tint(PhotoPulseTheme.royalBlue)
                }
            }
        }
    }

    private var importSelectionBar: some View {
        HStack(spacing: 12) {
            Text("\(selectedIds.count) selected")
                .font(.caption.bold())
            Spacer()
            Button("Clear") {
                selectedIds.removeAll()
            }
            .buttonStyle(.bordered)
            Button("Import to Vault") {
                let ids = Array(selectedIds)
                selectedIds.removeAll()
                Task { await store.importInternalIPhoneAssets(ids, explicitNamespace: targetRouting) }
            }
            .buttonStyle(.borderedProminent)
            .tint(PhotoPulseTheme.royalBlue)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}

private struct DeviceAssetCell: View {
    let asset: DevicePhotoAsset
    let isSynced: Bool
    let isSelected: Bool
    @State private var thumb: UIImage?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(.secondarySystemFill))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipped()

            VStack {
                HStack {
                    if isSynced {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .bold))
                            .padding(5)
                            .background(PhotoPulseTheme.royalBlue)
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? PhotoPulseTheme.royalBlue : .white.opacity(0.9))
                }
                Spacer()
                HStack {
                    if asset.kind == .shortVideo {
                        Text(String(format: "%.0fs", asset.durationSeconds))
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    } else if asset.kind == .heic {
                        Text("HEIC")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    Spacer()
                }
            }
            .padding(6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: asset.localIdentifier) {
            thumb = await PhotoKitBridge.shared.loadThumbnail(localIdentifier: asset.localIdentifier)
        }
    }
}
