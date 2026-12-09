import SwiftUI

struct AlbumsAndRulesView: View {
    @Bindable var store: AppStore
    @State private var showNewAlbumSheet = false
    @State private var newAlbumTitle = ""
    @State private var newAlbumIsSmart = false
    @State private var newAlbumSmartTag = ""
    @State private var activeConflict: ConflictRecord?
    @State private var renamingCluster: FaceClusterRecord?
    @State private var clusterNameInput = ""

    private var filteredAutoGroups: [AutoGroupRecord] {
        guard let cat = store.selectedAutoGroupCategory else {
            return store.autoGroups
        }
        return store.autoGroups.filter { $0.category == cat }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Intelligently grouped across all types for faster access.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)

                    if !store.conflicts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("SYNC CONFLICTS REQUIRING RESOLUTION")
                            ForEach(store.conflicts) { conflict in
                                Button {
                                    activeConflict = conflict
                                } label: {
                                    ShowcaseCard {
                                        HStack(spacing: 12) {
                                            FeatureIconBadge(systemImage: "exclamationmark.triangle.fill", background: .orange)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(conflict.title).font(.subheadline.bold()).foregroundStyle(.primary)
                                                Text(conflict.localSummary).font(.caption).foregroundStyle(.secondary)
                                                Text(conflict.remoteSummary).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }

                    // Category Chips
                    categoryFilterChips

                    // Cross-Vault Scope Toggle
                    ShowcaseCard(padding: 12) {
                        Toggle("Group Across All Unlocked Vaults", isOn: $store.includeAllUnlockedNamespacesInAutoGroups)
                            .font(.subheadline.weight(.medium))
                            .tint(PhotoPulseTheme.royalBlue)
                            .onChange(of: store.includeAllUnlockedNamespacesInAutoGroups) { _, _ in
                                Task { await store.rebuildAutoGroups() }
                            }
                    }
                    .padding(.horizontal)

                    // Auto-Groups (All 8 Types) matching Canva Slide 3 Card Style
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("AUTO-GROUPS (ALL TYPES • \(filteredAutoGroups.count))")
                        if filteredAutoGroups.isEmpty {
                            ShowcaseCard {
                                Text("Import photos or Shorts to generate automatic groups across all types.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(filteredAutoGroups) { group in
                                NavigationLink {
                                    AutoGroupDetailView(group: group, store: store)
                                } label: {
                                    AutoGroupShowcaseCard(group: group)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal)

                    // Manual & Smart Albums
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("ALBUMS (\(store.activeNamespace.displayName.uppercased()))")
                        if store.albums.isEmpty {
                            ShowcaseCard {
                                Text("No albums in this namespace yet.").font(.subheadline).foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(store.albums) { album in
                                ShowcaseCard(padding: 12) {
                                    HStack(spacing: 12) {
                                        FeatureIconBadge(
                                            systemImage: album.isSmart ? "sparkles" : "rectangle.stack.fill",
                                            background: album.isSmart ? PhotoPulseTheme.indigoAccent : PhotoPulseTheme.royalBlue
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title).font(.subheadline.bold())
                                            Text(album.isSmart
                                                 ? "Smart Filter: #\(album.smartTagFilter ?? "all")"
                                                 : "\(album.mediaIds.count) items • Role: \(album.officeRole.rawValue.capitalized)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if album.googleAlbumId != nil {
                                            Image(systemName: "checkmark.icloud.fill")
                                                .foregroundStyle(PhotoPulseTheme.successGreen)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal)

                    // Face Clusters (Tap to Name)
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("ON-DEVICE FACE CLUSTERS (TAP TO NAME)")
                        if store.faceClusters.isEmpty {
                            ShowcaseCard {
                                Text("No faces clustered yet in \(store.activeNamespace.displayName).")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(store.faceClusters) { cluster in
                                Button {
                                    clusterNameInput = cluster.displayName
                                    renamingCluster = cluster
                                } label: {
                                    ShowcaseCard(padding: 12) {
                                        HStack(spacing: 12) {
                                            FeatureIconBadge(
                                                systemImage: "person.fill",
                                                background: cluster.isOfficeContact ? PhotoPulseTheme.indigoAccent : PhotoPulseTheme.royalBlue
                                            )
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(cluster.displayName).font(.subheadline.bold()).foregroundStyle(.primary)
                                                Text("\(cluster.occurrenceCount) appearance(s) • Biometrics stored on-device")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal)

                    // Classification Rules
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("PERSONAL VS. OFFICE CLASSIFICATION RULES")
                        ForEach(store.rules) { rule in
                            ShowcaseCard(padding: 12) {
                                Toggle(isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { enabled in
                                        var updated = rule
                                        updated.isEnabled = enabled
                                        Task { await store.saveRule(updated) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(rule.name).font(.subheadline.bold())
                                        Text("When \(rule.conditionKind.rawValue): \(rule.pattern)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("Route -> \(rule.targetNamespace.displayName) (weight \(String(format: "%.2f", rule.weight)))")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                                    }
                                }
                                .tint(PhotoPulseTheme.royalBlue)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 8)
            }
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("Auto-Groups")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewAlbumSheet = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                    }
                }
            }
            .sheet(isPresented: $showNewAlbumSheet) {
                NavigationStack {
                    Form {
                        TextField("Album Title", text: $newAlbumTitle)
                        Toggle("Smart Auto-Album (by Tag)", isOn: $newAlbumIsSmart)
                        if newAlbumIsSmart {
                            TextField("Match Tag (e.g. document, travel)", text: $newAlbumSmartTag)
                        }
                    }
                    .navigationTitle("New Album")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Cancel") { showNewAlbumSheet = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Create") {
                                let t = newAlbumTitle
                                let smart = newAlbumIsSmart
                                let tag = newAlbumSmartTag.isEmpty ? nil : newAlbumSmartTag
                                newAlbumTitle = ""
                                newAlbumSmartTag = ""
                                showNewAlbumSheet = false
                                Task { await store.createAlbum(title: t, isSmart: smart, smartTag: tag) }
                            }
                        }
                    }
                }
            }
            .sheet(item: $activeConflict) { conflict in
                ConflictResolutionSheet(conflict: conflict, store: store)
            }
            .alert("Rename Face Cluster", isPresented: Binding(
                get: { renamingCluster != nil },
                set: { if !$0 { renamingCluster = nil } }
            )) {
                TextField("Person Name", text: $clusterNameInput)
                Button("Save") {
                    if let cluster = renamingCluster {
                        let name = clusterNameInput
                        renamingCluster = nil
                        Task { await store.renameFaceCluster(cluster, newName: name) }
                    }
                }
                Button("Cancel", role: .cancel) { renamingCluster = nil }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .tracking(0.5)
    }

    private var categoryFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                AutoCategoryChip(
                    title: "All Types",
                    systemImage: "square.grid.2x2.fill",
                    isActive: store.selectedAutoGroupCategory == nil
                ) {
                    store.selectedAutoGroupCategory = nil
                }

                ForEach(AutoGroupCategory.allCases) { category in
                    AutoCategoryChip(
                        title: category.displayName,
                        systemImage: category.systemImage,
                        isActive: store.selectedAutoGroupCategory == category
                    ) {
                        store.selectedAutoGroupCategory = (store.selectedAutoGroupCategory == category) ? nil : category
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
    }
}

private struct AutoCategoryChip: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isActive ? PhotoPulseTheme.royalBlue : PhotoPulseTheme.cardSurface)
                .foregroundStyle(isActive ? .white : PhotoPulseTheme.deepNavy)
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(isActive ? Color.clear : PhotoPulseTheme.subtleBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct AutoGroupShowcaseCard: View {
    let group: AutoGroupRecord

    var body: some View {
        ShowcaseCard(padding: 12) {
            HStack(spacing: 12) {
                FeatureIconBadge(systemImage: group.systemImage, background: PhotoPulseTheme.royalBlue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(PhotoPulseFont.headline(14))
                        .foregroundStyle(PhotoPulseTheme.deepNavy)
                        .lineLimit(1)
                    Text(group.subtitle)
                        .font(PhotoPulseFont.caption(12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text("\(group.mediaItemIds.count)")
                    .font(PhotoPulseFont.mono(13))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct AutoGroupDetailView: View {
    let group: AutoGroupRecord
    @Bindable var store: AppStore
    @State private var inspectedItem: MediaItemRecord?

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 155), spacing: 5)
    ]

    var body: some View {
        let items = store.items(for: group)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(items) { item in
                    MediaGridCell(item: item, isSelecting: false, isSelected: false)
                        .onTapGesture {
                            inspectedItem = item
                        }
                }
            }
            .padding(12)
        }
        .background(PhotoPulseTheme.pageCanvas)
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await store.saveAutoGroupAsAlbum(group) }
                } label: {
                    Label("Save Album", systemImage: "folder.badge.plus")
                        .foregroundStyle(PhotoPulseTheme.royalBlue)
                }
            }
        }
        .sheet(item: $inspectedItem) { item in
            MediaDetailSheet(item: item, store: store)
        }
    }
}

struct ConflictResolutionSheet: View {
    let conflict: ConflictRecord
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Label("Divergent Sync Edit Detected", systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.bold())
                    .foregroundStyle(.orange)

                ShowcaseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Local Device Version").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(conflict.localSummary)
                    }
                }

                ShowcaseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Remote Cloud Version").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(conflict.remoteSummary)
                    }
                }

                Text("Additive media additions will be merged automatically via set union. Choose the authoritative title:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("Keep Local Title: \"\(conflict.localTitle)\"") {
                    Task {
                        await store.resolveConflict(conflict, chooseLocalTitle: true)
                        dismiss()
                    }
                }
                .buttonStyle(PrimaryPillButtonStyle())

                Button("Accept Remote Title: \"\(conflict.remoteTitle)\"") {
                    Task {
                        await store.resolveConflict(conflict, chooseLocalTitle: false)
                        dismiss()
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Spacer()
            }
            .padding()
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("Resolve Conflict")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
