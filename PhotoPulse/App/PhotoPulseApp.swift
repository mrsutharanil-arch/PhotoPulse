import SwiftUI

@main
struct PhotoPulseApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = AppStore.shared

    init() {
        PhotoPulseTheme.applyGlobalTypography()
        SyncEngine.registerBackgroundTasks()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .task {
                    await store.bootstrap()
                    SyncEngine.scheduleDeltaSync()
                    SyncEngine.scheduleMLProcessing()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        Task { await store.lockOfficeIfNeeded() }
                        SyncEngine.scheduleDeltaSync()
                    }
                }
        }
    }
}
