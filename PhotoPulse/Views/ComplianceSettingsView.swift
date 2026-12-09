import SwiftUI

struct ComplianceSettingsView: View {
    @Bindable var store: AppStore
    @State private var clientIdInput = ""
    @State private var enterpriseDomainInput = ""
    @State private var dsarExportURL: URL?
    @State private var confirmEraseNamespace: NamespaceType?
    @State private var showAuditLogSheet = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Enterprise controls that protect data and ensure compliance.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)

                    // Signature Canva Slide 3 Security & Compliance Cards
                    VStack(spacing: 10) {
                        SecurityFeatureCard(
                            icon: "shield.lefthalf.filled",
                            title: "On-Device ML Rules",
                            subtitle: "Detect confidential and NDA content on-device and route to Office Vault."
                        )

                        Button {
                            Task { await store.lockOfficeIfNeeded() }
                        } label: {
                            SecurityFeatureCard(
                                icon: "lock.fill",
                                title: "Enterprise DLP",
                                subtitle: store.dlpPolicy.blockOfficeExternalExport
                                    ? "Unauthorized Camera Roll export blocked • Tap to lock Office Vault"
                                    : "Tap to lock Office Vault immediately"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            showAuditLogSheet = true
                        } label: {
                            SecurityFeatureCard(
                                icon: "list.bullet.rectangle.portrait.fill",
                                title: "SHA-256 Hash-Chained Audit Logs",
                                subtitle: "Tamper-evident, verifiable audit trail (\(store.auditLogs.count) entries)"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task { dsarExportURL = await store.exportDSARJSON() }
                        } label: {
                            SecurityFeatureCard(
                                icon: "person.fill.checkmark",
                                title: "GDPR DSAR",
                                subtitle: "Data subject access requests supported • Tap to generate JSON"
                            )
                        }
                        .buttonStyle(.plain)

                        if let dsarExportURL {
                            ShareLink(item: dsarExportURL) {
                                ShowcaseCard(padding: 12) {
                                    Label("Share PhotoPulse_DSAR_Export.json", systemImage: "square.and.arrow.up")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(PhotoPulseTheme.royalBlue)
                                }
                            }
                        }

                        Button {
                            confirmEraseNamespace = .office
                        } label: {
                            SecurityFeatureCard(
                                icon: "trash.fill",
                                iconBackground: Color(.systemRed),
                                title: "Cryptographic Erasure",
                                subtitle: "Irreversible vault deletion with Keychain DEK destruction"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal)

                    // Canva Slide 4 Architecture & Sync Pipeline Card + Primary CTA
                    VStack(alignment: .leading, spacing: 10) {
                        Text("SYNC & ARCHITECTURE PIPELINE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .tracking(0.5)

                        ShowcaseCard {
                            VStack(spacing: 12) {
                                PipelineRow(title: "Sync Pipeline", detail: "Resumable uploads with jittered exponential backoff", badge: "Active")
                                Divider()
                                PipelineRow(title: "Google Photos APIs", detail: "Picker API + App-Created Library API scopes", badge: "OAuth2")
                                Divider()
                                PipelineRow(title: "On-Device Security", detail: "CryptoKit AES-GCM + Keychain DEKs + Face ID", badge: "256-bit")
                                Divider()
                                PipelineRow(title: "Local Indexing", detail: "SQLite WAL + FTS5 OCR & Tag Search", badge: "Fast")

                                Button {
                                    Task { await store.syncNow() }
                                } label: {
                                    Text("Private. Fast. Always in Sync.")
                                }
                                .buttonStyle(PrimaryPillButtonStyle())
                            }
                        }
                    }
                    .padding(.horizontal)

                    // Connected Accounts & OAuth2 Config
                    VStack(alignment: .leading, spacing: 10) {
                        Text("CONNECTED ACCOUNTS & SSO")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .tracking(0.5)

                        ShowcaseCard {
                            VStack(spacing: 12) {
                                AccountRow(
                                    title: "Personal Google Photos",
                                    session: store.personalSession,
                                    onConnect: {
                                        Task {
                                            _ = try? await AuthService.shared.signInWithGoogleOAuth(namespace: .personal)
                                            await store.refreshSessions()
                                        }
                                    },
                                    onSignOut: {
                                        Task {
                                            await AuthService.shared.revokeAndSignOut(namespace: .personal)
                                            await store.refreshSessions()
                                        }
                                    }
                                )
                                Divider()
                                AccountRow(
                                    title: "Enterprise Office SSO",
                                    session: store.officeSession,
                                    onConnect: {
                                        Task {
                                            _ = try? await AuthService.shared.signInWithGoogleOAuth(
                                                namespace: .office,
                                                enterpriseDomainHint: enterpriseDomainInput.isEmpty ? "acme-corp.com" : enterpriseDomainInput
                                            )
                                            await store.refreshSessions()
                                        }
                                    },
                                    onSignOut: {
                                        Task {
                                            await AuthService.shared.revokeAndSignOut(namespace: .office)
                                            await store.refreshSessions()
                                        }
                                    }
                                )
                            }
                        }

                        ShowcaseCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Google OAuth2 Configuration").font(.subheadline.bold())
                                TextField("iOS Google OAuth Client ID (optional for Sandbox)", text: $clientIdInput)
                                    .textFieldStyle(.roundedBorder)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                TextField("Enterprise Workspace Domain (e.g. acme-corp.com)", text: $enterpriseDomainInput)
                                    .textFieldStyle(.roundedBorder)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button("Save OAuth Client ID") {
                                    Task {
                                        try? await AuthService.shared.setGoogleClientID(clientIdInput)
                                        store.statusBanner = "Saved OAuth Client ID to Keychain."
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(PhotoPulseTheme.royalBlue)
                            }
                        }

                        Button("Cryptographically Erase Personal Vault", role: .destructive) {
                            confirmEraseNamespace = .personal
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.top, 4)
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 8)
            }
            .background(PhotoPulseTheme.pageCanvas)
            .navigationTitle("Security & Compliance")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showAuditLogSheet) {
                AuditTrailSheet(logs: store.auditLogs)
            }
            .alert(item: $confirmEraseNamespace) { ns in
                Alert(
                    title: Text("Erase \(ns.displayName) Vault?"),
                    message: Text("This destroys the AES-256 Data Encryption Key in Keychain, wipes SQLite metadata, and revokes OAuth tokens."),
                    primaryButton: .destructive(Text("Destroy Vault")) {
                        Task { await store.cryptographicErase(namespace: ns) }
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }
}

private struct SecurityFeatureCard: View {
    let icon: String
    var iconBackground: Color = PhotoPulseTheme.royalBlue
    let title: String
    let subtitle: String

    var body: some View {
        ShowcaseCard(padding: 13) {
            HStack(spacing: 12) {
                FeatureIconBadge(systemImage: icon, background: iconBackground)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(PhotoPulseFont.headline(14))
                        .foregroundStyle(PhotoPulseTheme.deepNavy)
                    Text(subtitle)
                        .font(PhotoPulseFont.caption(12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
    }
}

private struct PipelineRow: View {
    let title: String
    let detail: String
    let badge: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(badge)
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(PhotoPulseTheme.royalBlue.opacity(0.12))
                .foregroundStyle(PhotoPulseTheme.royalBlue)
                .clipShape(Capsule())
        }
    }
}

private struct AuditTrailSheet: View {
    let logs: [AuditLogEntry]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(logs) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.action).font(.caption.bold())
                        Spacer()
                        Text(entry.namespace.rawValue.uppercased())
                            .font(.caption2.bold())
                            .foregroundStyle(PhotoPulseTheme.royalBlue)
                    }
                    Text(entry.details).font(.caption)
                    Text("SHA-256: \(entry.entryHash.prefix(18))... <- \(entry.prevHash.prefix(10))")
                        .font(PhotoPulseFont.mono(10))
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Audit Trail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct AccountRow: View {
    let title: String
    let session: OAuthAccountSession?
    let onConnect: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                if let session {
                    Text(session.isDemoSession ? "Sandbox" : "Live")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(PhotoPulseTheme.successGreen.opacity(0.16))
                        .foregroundStyle(PhotoPulseTheme.successGreen)
                        .clipShape(Capsule())
                }
            }
            if let session {
                Text(session.email).font(.caption).foregroundStyle(.secondary)
                Text("Scopes: Picker + AppCreatedData").font(.caption2).foregroundStyle(.secondary)
                Button("Revoke & Sign Out", role: .destructive, action: onSignOut)
                    .font(.caption)
            } else {
                Button("Sign In", action: onConnect)
                    .font(.caption.bold())
                    .foregroundStyle(PhotoPulseTheme.royalBlue)
            }
        }
    }
}
