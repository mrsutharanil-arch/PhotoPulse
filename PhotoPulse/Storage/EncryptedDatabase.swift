import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

actor EncryptedDatabase {
    static let shared = EncryptedDatabase()

    private var db: OpaquePointer?
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private init() {}

    init(inMemory: Bool) throws {
        try openConnection(inMemory: inMemory)
        try createTablesIfNeeded()
    }

    func initialize() throws {
        if db != nil { return }
        try openConnection(inMemory: false)
        try createTablesIfNeeded()
    }

    private func databaseFileURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("PhotoPulseDB", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var mutableDir = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(values)
        return dir.appendingPathComponent("photopulse.sqlite")
    }

    private func openConnection(inMemory: Bool) throws {
        let path = inMemory ? ":memory:" : databaseFileURL().path
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &pointer, flags, nil) != SQLITE_OK {
            let msg = pointer.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            throw PhotoPulseError.storageFailure(msg)
        }
        self.db = pointer
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA foreign_keys=ON;")
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw PhotoPulseError.storageFailure("Database not open") }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQL execution error"
            sqlite3_free(errMsg)
            throw PhotoPulseError.storageFailure(msg)
        }
    }

    private func createTablesIfNeeded() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS media_items (
            id TEXT PRIMARY KEY,
            namespace TEXT NOT NULL,
            captured_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            sync_state TEXT NOT NULL,
            kind TEXT NOT NULL,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_ns_date ON media_items(namespace, captured_at DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS media_search_fts USING fts5(
            media_id UNINDEXED,
            namespace UNINDEXED,
            title,
            caption,
            ocr_text,
            tags_text,
            place_name
        );

        CREATE TABLE IF NOT EXISTS albums (
            id TEXT PRIMARY KEY,
            namespace TEXT NOT NULL,
            updated_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS classification_rules (
            id TEXT PRIMARY KEY,
            priority INTEGER NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS face_clusters (
            id TEXT PRIMARY KEY,
            namespace TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS conflicts (
            id TEXT PRIMARY KEY,
            is_resolved INTEGER NOT NULL DEFAULT 0,
            detected_at REAL NOT NULL,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS audit_logs (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT UNIQUE NOT NULL,
            timestamp REAL NOT NULL,
            entry_hash TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );
        """)
    }

    // MARK: - Media CRUD + FTS5 Indexing

    func upsertMediaItem(_ item: MediaItemRecord) throws {
        try initializeIfNeeded()
        guard let db else { throw PhotoPulseError.storageFailure("DB closed") }

        let jsonData = try encoder.encode(item)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PhotoPulseError.storageFailure("Failed to encode MediaItemRecord")
        }

        let sql = """
        INSERT INTO media_items (id, namespace, captured_at, updated_at, sync_state, kind, is_favorite, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            namespace = excluded.namespace,
            captured_at = excluded.captured_at,
            updated_at = excluded.updated_at,
            sync_state = excluded.sync_state,
            kind = excluded.kind,
            is_favorite = excluded.is_favorite,
            payload_json = excluded.payload_json;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw PhotoPulseError.storageFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, item.namespace.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, item.capturedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 4, item.updatedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 5, item.syncState.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 6, item.kind.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 7, item.isFavorite ? 1 : 0)
        sqlite3_bind_text(stmt, 8, jsonString, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw PhotoPulseError.storageFailure(String(cString: sqlite3_errmsg(db)))
        }

        try updateFTSIndex(for: item)
    }

    private func updateFTSIndex(for item: MediaItemRecord) throws {
        guard let db else { return }
        let deleteSQL = "DELETE FROM media_search_fts WHERE media_id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let insertSQL = """
        INSERT INTO media_search_fts (media_id, namespace, title, caption, ocr_text, tags_text, place_name)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var insStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(insStmt) }

        sqlite3_bind_text(insStmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 2, item.namespace.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 3, item.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 4, item.caption, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 5, item.ocrText, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 6, item.tags.joined(separator: " "), -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(insStmt, 7, item.metadata.placeName ?? "", -1, SQLITE_TRANSIENT)
        sqlite3_step(insStmt)
    }

    func fetchMediaItems(
        namespace: NamespaceType? = nil,
        searchQuery: String = "",
        limit: Int = 500
    ) throws -> [MediaItemRecord] {
        try initializeIfNeeded()
        guard let db else { return [] }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var sql: String
        var bindStrings: [String] = []

        if !trimmedQuery.isEmpty {
            let ftsToken = trimmedQuery
                .split(separator: " ")
                .map { "\($0.replacingOccurrences(of: "\"", with: ""))*" }
                .joined(separator: " ")
            if let namespace {
                sql = """
                SELECT m.payload_json FROM media_items m
                JOIN media_search_fts f ON m.id = f.media_id
                WHERE m.namespace = ? AND media_search_fts MATCH ?
                ORDER BY m.captured_at DESC LIMIT ?;
                """
                bindStrings = [namespace.rawValue, ftsToken]
            } else {
                sql = """
                SELECT m.payload_json FROM media_items m
                JOIN media_search_fts f ON m.id = f.media_id
                WHERE media_search_fts MATCH ?
                ORDER BY m.captured_at DESC LIMIT ?;
                """
                bindStrings = [ftsToken]
            }
        } else if let namespace {
            sql = "SELECT payload_json FROM media_items WHERE namespace = ? ORDER BY captured_at DESC LIMIT ?;"
            bindStrings = [namespace.rawValue]
        } else {
            sql = "SELECT payload_json FROM media_items ORDER BY captured_at DESC LIMIT ?;"
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw PhotoPulseError.storageFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        for (index, val) in bindStrings.enumerated() {
            sqlite3_bind_text(stmt, Int32(index + 1), val, -1, SQLITE_TRANSIENT)
        }
        sqlite3_bind_int(stmt, Int32(bindStrings.count + 1), Int32(limit))

        var items: [MediaItemRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                let data = Data(String(cString: cStr).utf8)
                if let decoded = try? decoder.decode(MediaItemRecord.self, from: data) {
                    items.append(decoded)
                }
            }
        }
        return items
    }

    func deleteMediaItem(id: UUID) throws {
        try initializeIfNeeded()
        guard let db else { return }
        for sql in [
            "DELETE FROM media_items WHERE id = ?;",
            "DELETE FROM media_search_fts WHERE media_id = ?;"
        ] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    func fetchImportedLocalAssetIdentifiers() throws -> Set<String> {
        let all = try fetchMediaItems(namespace: nil, limit: 10000)
        return Set(all.compactMap(\.localAssetIdentifier))
    }

    // MARK: - Albums, Rules, Clusters, Conflicts

    func upsertAlbum(_ album: AlbumRecord) throws {
        try upsertJSON(table: "albums", id: album.id.uuidString, extraCols: [("namespace", album.namespace.rawValue), ("updated_at", album.updatedAt.timeIntervalSince1970)], value: album)
    }

    func fetchAlbums(namespace: NamespaceType? = nil) throws -> [AlbumRecord] {
        if let namespace {
            return try fetchJSONRows(sql: "SELECT payload_json FROM albums WHERE namespace = ? ORDER BY updated_at DESC;", binds: [namespace.rawValue])
        }
        return try fetchJSONRows(sql: "SELECT payload_json FROM albums ORDER BY updated_at DESC;", binds: [])
    }

    func upsertRule(_ rule: ClassificationRule) throws {
        try initializeIfNeeded()
        guard let db else { return }
        let json = String(data: try encoder.encode(rule), encoding: .utf8) ?? "{}"
        let sql = """
        INSERT INTO classification_rules (id, priority, payload_json) VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET priority = excluded.priority, payload_json = excluded.payload_json;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, rule.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(rule.priority))
        sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    func fetchRules() throws -> [ClassificationRule] {
        try fetchJSONRows(sql: "SELECT payload_json FROM classification_rules ORDER BY priority ASC;", binds: [])
    }

    func upsertFaceCluster(_ cluster: FaceClusterRecord) throws {
        try initializeIfNeeded()
        guard let db else { return }
        let json = String(data: try encoder.encode(cluster), encoding: .utf8) ?? "{}"
        let sql = """
        INSERT INTO face_clusters (id, namespace, payload_json) VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET namespace = excluded.namespace, payload_json = excluded.payload_json;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, cluster.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, cluster.namespace.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    func fetchFaceClusters(namespace: NamespaceType? = nil) throws -> [FaceClusterRecord] {
        if let namespace {
            return try fetchJSONRows(sql: "SELECT payload_json FROM face_clusters WHERE namespace = ?;", binds: [namespace.rawValue])
        }
        return try fetchJSONRows(sql: "SELECT payload_json FROM face_clusters;", binds: [])
    }

    func upsertConflict(_ conflict: ConflictRecord) throws {
        try initializeIfNeeded()
        guard let db else { return }
        let json = String(data: try encoder.encode(conflict), encoding: .utf8) ?? "{}"
        let sql = """
        INSERT INTO conflicts (id, is_resolved, detected_at, payload_json) VALUES (?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET is_resolved = excluded.is_resolved, payload_json = excluded.payload_json;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, conflict.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, conflict.isResolved ? 1 : 0)
        sqlite3_bind_double(stmt, 3, conflict.detectedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 4, json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    func fetchUnresolvedConflicts() throws -> [ConflictRecord] {
        try fetchJSONRows(sql: "SELECT payload_json FROM conflicts WHERE is_resolved = 0 ORDER BY detected_at DESC;", binds: [])
    }

    // MARK: - Tamper-Evident Audit Log

    @discardableResult
    func appendAuditLog(
        actorId: String,
        deviceId: String,
        namespace: NamespaceType,
        action: String,
        targetId: String,
        details: String
    ) throws -> AuditLogEntry {
        try initializeIfNeeded()
        guard let db else { throw PhotoPulseError.storageFailure("DB closed") }

        var prevHash = "GENESIS"
        var lastStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT entry_hash FROM audit_logs ORDER BY seq DESC LIMIT 1;", -1, &lastStmt, nil) == SQLITE_OK {
            if sqlite3_step(lastStmt) == SQLITE_ROW, let cStr = sqlite3_column_text(lastStmt, 0) {
                prevHash = String(cString: cStr)
            }
            sqlite3_finalize(lastStmt)
        }

        let now = Date()
        let entryId = UUID()
        let canonical = "\(prevHash)|\(entryId.uuidString)|\(now.timeIntervalSince1970)|\(actorId)|\(namespace.rawValue)|\(action)|\(targetId)|\(details)"
        let entryHash = CryptoVault.sha256Hex(canonical)

        let entry = AuditLogEntry(
            id: entryId,
            timestamp: now,
            actorId: actorId,
            deviceId: deviceId,
            namespace: namespace,
            action: action,
            targetId: targetId,
            details: details,
            prevHash: prevHash,
            entryHash: entryHash
        )

        let json = String(data: try encoder.encode(entry), encoding: .utf8) ?? "{}"
        let sql = "INSERT INTO audit_logs (id, timestamp, entry_hash, payload_json) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw PhotoPulseError.storageFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, entry.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, entryHash, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)

        return entry
    }

    func fetchAuditLogs(limit: Int = 200) throws -> [AuditLogEntry] {
        try fetchJSONRows(sql: "SELECT payload_json FROM audit_logs ORDER BY seq DESC LIMIT \(limit);", binds: [])
    }

    // MARK: - GDPR DSAR Export & Cryptographic Wipe

    func exportDSARPackage() throws -> Data {
        let media = try fetchMediaItems(namespace: nil, limit: 10000)
        let albums = try fetchAlbums(namespace: nil)
        let rules = try fetchRules()
        let logs = try fetchAuditLogs(limit: 5000)

        struct DSARBundle: Codable {
            let exportedAt: Date
            let mediaCount: Int
            let mediaItems: [MediaItemRecord]
            let albums: [AlbumRecord]
            let rules: [ClassificationRule]
            let auditLogs: [AuditLogEntry]
        }

        let bundle = DSARBundle(
            exportedAt: Date(),
            mediaCount: media.count,
            mediaItems: media,
            albums: albums,
            rules: rules,
            auditLogs: logs
        )
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    func wipeNamespaceData(_ namespace: NamespaceType) throws {
        try initializeIfNeeded()
        guard let db else { return }
        for sql in [
            "DELETE FROM media_items WHERE namespace = ?;",
            "DELETE FROM media_search_fts WHERE namespace = ?;",
            "DELETE FROM albums WHERE namespace = ?;",
            "DELETE FROM face_clusters WHERE namespace = ?;"
        ] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, namespace.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        try? execute("VACUUM;")
    }

    // MARK: - Helpers

    private func initializeIfNeeded() throws {
        if db == nil {
            try initialize()
        }
    }

    private func upsertJSON<T: Encodable>(
        table: String,
        id: String,
        extraCols: [(String, Any)],
        value: T
    ) throws {
        try initializeIfNeeded()
        guard let db else { return }
        let json = String(data: try encoder.encode(value), encoding: .utf8) ?? "{}"
        let sql = """
        INSERT INTO \(table) (id, \(extraCols.map(\.0).joined(separator: ", ")), payload_json)
        VALUES (?, \(extraCols.map { _ in "?" }.joined(separator: ", ")), ?)
        ON CONFLICT(id) DO UPDATE SET
            \(extraCols.map { "\($0.0) = excluded.\($0.0)" }.joined(separator: ", ")),
            payload_json = excluded.payload_json;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        for (idx, col) in extraCols.enumerated() {
            let bindIdx = Int32(idx + 2)
            if let str = col.1 as? String {
                sqlite3_bind_text(stmt, bindIdx, str, -1, SQLITE_TRANSIENT)
            } else if let dbl = col.1 as? Double {
                sqlite3_bind_double(stmt, bindIdx, dbl)
            }
        }
        sqlite3_bind_text(stmt, Int32(extraCols.count + 2), json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    private func fetchJSONRows<T: Decodable>(sql: String, binds: [String]) throws -> [T] {
        try initializeIfNeeded()
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw PhotoPulseError.storageFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (idx, val) in binds.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), val, -1, SQLITE_TRANSIENT)
        }
        var results: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                let data = Data(String(cString: cStr).utf8)
                if let obj = try? decoder.decode(T.self, from: data) {
                    results.append(obj)
                }
            }
        }
        return results
    }
}
