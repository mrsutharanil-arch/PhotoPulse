# PhotoPulse — iOS Photo, Shorts & Dual-Namespace Vault

PhotoPulse is a SwiftUI iOS 17+ application engineered for Google Photos integration (2025+ Picker API & App-Created Library API), direct internal iPhone Camera Roll sync, vertical short-form video ("Shorts") trimming and looping playback, on-device Vision ML grouping across all 8 categories, and strict Personal vs. Office namespace isolation.

![Vault, iPhone Photos, and Shorts Studio](docs/screenshots/screens-vault-iphone-shorts.jpg)
![Auto-Groups and Security & Compliance](docs/screenshots/screens-autogroups-security.jpg)

## Design Links
* **Canva UI Showcase Presentation:** https://www.canva.com/d/AVCyEO5AdkO59Td
* **Figma Design System File:** https://www.figma.com/design/ZBtoWWA8RmF5LvVIkz9eRY

## Core Capabilities
- **Google OAuth2 + PKCE & Enterprise OIDC SSO** via `ASWebAuthenticationSession` with incremental scopes (`photospicker.mediaitems.readonly`, `photoslibrary.appendonly`, `photoslibrary.readonly.appcreateddata`, `photoslibrary.edit.appcreateddata`) and Sandbox Demo mode.
- **Google Photos Picker + Resumable Library Sync** (`POST /v1/sessions`, `GET /v1/mediaItems`, chunked `POST /v1/uploads`, `mediaItems:batchCreate`, album sync, jittered exponential backoff).
- **Direct Internal iPhone Camera Roll Sync (`PhotoKit`)**: `PHAsset` scanning, `PHPhotoLibraryChangeObserver` auto-sync for new captures, HEIC/EXIF/GPS preservation, and `localAssetIdentifier` deduplication.
- **Shorts Studio**: `AVQueuePlayer` + `AVPlayerLooper` looping playback, `AVAssetImageGenerator` keyframe filmstrip, and `AVMutableComposition` frame-accurate trimming.
- **Auto-Grouping Across All 8 Types**: Media Types, Smart Content, OCR Topics, People (on-device Face Clusters), Places (5km GPS clustering), Events & Time, Sources & Sync State, and Namespaces.
- **Security & Compliance**: Keychain-wrapped per-namespace `AES.GCM` DEKs, SQLite WAL + `FTS5` search index, Face ID (`LAContext`) Office vault lock, MDM AppConfig DLP policies, SHA-256 hash-chained audit logs, and GDPR DSAR export / cryptographic erasure.
- **Bundled Typography**: `Plus Jakarta Sans` + `JetBrains Mono` registered via `UIAppFonts` in `Info.plist`.

## Repository Layout
```text
PhotoPulse/
├── .github/workflows/ios-build.yml   # macOS XcodeGen + xcodebuild test + IPA archive
├── project.yml                       # XcodeGen target & build configuration
├── build.sh                          # Local macOS build & test helper
├── docs/screenshots/                 # App UI showcase screenshots
├── PhotoPulse/
│   ├── App/                          # PhotoPulseApp.swift, Info.plist
│   ├── Models/                       # DomainModels.swift
│   ├── Security/                     # CryptoVault.swift, KeychainStore.swift
│   ├── Storage/                      # EncryptedDatabase.swift (SQLite + FTS5)
│   ├── Services/                     # AuthService, GooglePhotosClient, PhotoKitBridge,
│   │                                 # MediaPipeline, MLClassifierService, AutoGroupingEngine, SyncEngine
│   ├── ViewModels/                   # AppStore.swift
│   ├── Views/                        # PhotoPulseTheme, ContentView, LibraryGridView,
│   │                                 # DevicePhotosView, ShortsFeedView, AlbumsAndRulesView, ComplianceSettingsView
│   └── Resources/                    # Assets.xcassets & Fonts/*.ttf
└── PhotoPulseTests/                  # PhotoPulseTests.swift
```

## Build & Run on macOS
1. Install XcodeGen: `brew install xcodegen`
2. Generate `PhotoPulse.xcodeproj`: `xcodegen generate`
3. Open `PhotoPulse.xcodeproj` in Xcode 15.4+ (iOS 17.0+) and run `PhotoPulse` or `PhotoPulseTests` (`Cmd+U`).
4. Push to GitHub to trigger automated unit tests and `.ipa` packaging via `.github/workflows/ios-build.yml`.
