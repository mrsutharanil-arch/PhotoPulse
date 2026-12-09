import SwiftUI
import SafariServices

struct ContentView: View {
    @Bindable var store: AppStore

    var body: some View {
        ZStack {
            TabView {
                LibraryGridView(store: store)
                    .tabItem {
                        Label("Vault", systemImage: "photo.on.rectangle.angled")
                    }

                DevicePhotosView(store: store)
                    .tabItem {
                        Label("iPhone", systemImage: "iphone")
                    }

                ShortsFeedView(store: store)
                    .tabItem {
                        Label("Shorts", systemImage: "play.rectangle.fill")
                    }

                AlbumsAndRulesView(store: store)
                    .tabItem {
                        Label("Grouping", systemImage: "square.grid.2x2.fill")
                    }
                    .badge(store.conflicts.count)

                ComplianceSettingsView(store: store)
                    .tabItem {
                        Label("Security", systemImage: "lock.shield.fill")
                    }
            }
            .tint(PhotoPulseTheme.royalBlue)
            .font(PhotoPulseFont.body())

            if store.activeNamespace == .office && store.dlpPolicy.blurOnScreenCapture && store.isScreenCaptured {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 12) {
                            Image(systemName: "eye.slash.fill").font(.largeTitle)
                            Text("Office Vault Hidden During Screen Capture")
                                .font(.headline)
                        }
                    }
            }
        }
        .overlay(alignment: .top) {
            if let banner = store.statusBanner {
                Text(banner)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThickMaterial)
                    .clipShape(Capsule())
                    .shadow(radius: 4)
                    .padding(.top, 8)
                    .onTapGesture { store.statusBanner = nil }
                    .task(id: banner) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if store.statusBanner == banner { store.statusBanner = nil }
                    }
            }
        }
        .sheet(isPresented: Binding(
            get: { store.activePickerURL != nil },
            set: { if !$0 { Task { await store.finishWebPickerSession() } } }
        )) {
            if let url = store.activePickerURL {
                SafariPickerSheet(url: url)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            store.isScreenCaptured = UIScreen.main.isCaptured
        }
    }
}

private struct SafariPickerSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
