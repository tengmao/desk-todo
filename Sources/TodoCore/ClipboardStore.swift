import CryptoKit
import CSQLite
import Foundation

public enum ClipboardKind: String, Codable, Equatable, Sendable {
    case text
    case image
}

public struct ClipboardEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipboardKind
    public let text: String?
    public let imageFilename: String?
    public let sourceApp: String?
    public let createdAt: Date
    public let updatedAt: Date
    public let pinned: Bool

    public init(id: UUID, kind: ClipboardKind, text: String?, imageFilename: String?,
                sourceApp: String?, createdAt: Date, updatedAt: Date, pinned: Bool) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imageFilename = imageFilename
        self.sourceApp = sourceApp
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pinned = pinned
    }
}

public final class ClipboardStore {
    private let db: OpaquePointer
    private let imagesDirectory: URL?
    private let maxUnpinnedItems: Int
    private let maxUnpinnedImages: Int
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL? = nil, imagesDirectory: URL? = nil,
                maxUnpinnedItems: Int = 500, maxUnpinnedImages: Int = 60) throws {
        self.maxUnpinnedItems = max(1, maxUnpinnedItems)
        self.maxUnpinnedImages = max(1, maxUnpinnedImages)
        if let url {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            self.imagesDirectory = imagesDirectory ?? parent.appendingPathComponent("ClipboardImages", isDirectory: true)
        } else {
            self.imagesDirectory = imagesDirectory
        }

        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url?.path ?? ":memory:", &handle,
                                     SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite \(result)"
            sqlite3_close(handle)
            throw TodoStoreError.database(message)
        }
        db = handle
        sqlite3_busy_timeout(db, 2_000)
        try execute("""
            CREATE TABLE IF NOT EXISTS clipboard_items (
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL,
                text TEXT,
                image_filename TEXT,
                content_hash TEXT NOT NULL UNIQUE,
                source_app TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS clipboard_order ON clipboard_items(pinned DESC, updated_at DESC)")
    }

    deinit { sqlite3_close(db) }

    public func imageURL(for entry: ClipboardEntry) -> URL? {
        guard let filename = entry.imageFilename, let imagesDirectory else { return nil }
        return imagesDirectory.appendingPathComponent(filename)
    }

    @discardableResult
    public func recordText(_ raw: String, sourceApp: String? = nil, at date: Date = .now) throws -> UUID? {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let hash = "text:" + Self.sha256(Data(raw.utf8))
        return try transaction {
            if let existingID = try existingID(forHash: hash) {
                try execute("""
                    UPDATE clipboard_items SET updated_at = ?, source_app = COALESCE(?, source_app)
                    WHERE id = ?
                    """, [.date(date), sourceApp.map(Value.text) ?? .null, .text(existingID.uuidString)])
                return existingID
            }
            let id = UUID()
            try execute("""
                INSERT INTO clipboard_items (id, kind, text, image_filename, content_hash, source_app, created_at, updated_at, pinned)
                VALUES (?, 'text', ?, NULL, ?, ?, ?, ?, 0)
                """, [.text(id.uuidString), .text(raw), .text(hash),
                      sourceApp.map(Value.text) ?? .null, .date(date), .date(date)])
            try pruneOverflow()
            return id
        }
    }

    @discardableResult
    public func recordImage(_ pngData: Data, sourceApp: String? = nil, at date: Date = .now) throws -> UUID? {
        guard !pngData.isEmpty, let imagesDirectory else { return nil }
        let hash = "image:" + Self.sha256(pngData)
        return try transaction {
            if let existingID = try existingID(forHash: hash) {
                try execute("""
                    UPDATE clipboard_items SET updated_at = ?, source_app = COALESCE(?, source_app)
                    WHERE id = ?
                    """, [.date(date), sourceApp.map(Value.text) ?? .null, .text(existingID.uuidString)])
                return existingID
            }
            let id = UUID()
            let filename = id.uuidString + ".png"
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try pngData.write(to: imagesDirectory.appendingPathComponent(filename), options: .atomic)
            try execute("""
                INSERT INTO clipboard_items (id, kind, text, image_filename, content_hash, source_app, created_at, updated_at, pinned)
                VALUES (?, 'image', NULL, ?, ?, ?, ?, ?, 0)
                """, [.text(id.uuidString), .text(filename), .text(hash),
                      sourceApp.map(Value.text) ?? .null, .date(date), .date(date)])
            try pruneOverflow()
            return id
        }
    }

    public func entries() throws -> [ClipboardEntry] {
        try query("""
            SELECT id, kind, text, image_filename, source_app, created_at, updated_at, pinned
            FROM clipboard_items
            ORDER BY pinned DESC, updated_at DESC, id
            """) { row in
            ClipboardEntry(
                id: try uuid(row),
                kind: ClipboardKind(rawValue: string(row, 1)) ?? .text,
                text: optionalString(row, 2),
                imageFilename: optionalString(row, 3),
                sourceApp: optionalString(row, 4),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 5)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)),
                pinned: sqlite3_column_int64(row, 7) != 0
            )
        }
    }

    public func setPinned(_ id: UUID, _ pinned: Bool) throws {
        try execute("UPDATE clipboard_items SET pinned = ? WHERE id = ?",
                    [.integer(pinned ? 1 : 0), .text(id.uuidString)])
    }

    public func delete(_ id: UUID) throws {
        let filename = try transaction { () -> String? in
            let file = try query("SELECT image_filename FROM clipboard_items WHERE id = ?",
                                 bindings: [.text(id.uuidString)]) { optionalString($0, 0) }.first ?? nil
            try execute("DELETE FROM clipboard_items WHERE id = ?", [.text(id.uuidString)])
            return file
        }
        removeImageFile(filename)
    }

    public func clearUnpinned() throws {
        let files = try transaction { () -> [String] in
            let names = try query("SELECT image_filename FROM clipboard_items WHERE pinned = 0 AND image_filename IS NOT NULL") {
                string($0, 0)
            }
            try execute("DELETE FROM clipboard_items WHERE pinned = 0")
            return names
        }
        for name in files { removeImageFile(name) }
    }

    private func pruneOverflow() throws {
        let staleItems = try query("""
            SELECT id, image_filename FROM clipboard_items
            WHERE pinned = 0
            ORDER BY updated_at DESC, id
            LIMIT -1 OFFSET ?
            """, bindings: [.integer(maxUnpinnedItems)]) { row in
            (string(row, 0), optionalString(row, 1))
        }
        let staleImages = try query("""
            SELECT id, image_filename FROM clipboard_items
            WHERE pinned = 0 AND kind = 'image'
            ORDER BY updated_at DESC, id
            LIMIT -1 OFFSET ?
            """, bindings: [.integer(maxUnpinnedImages)]) { row in
            (string(row, 0), optionalString(row, 1))
        }
        var removed = Set<String>()
        for (id, filename) in staleItems + staleImages where removed.insert(id).inserted {
            try execute("DELETE FROM clipboard_items WHERE id = ?", [.text(id)])
            removeImageFile(filename)
        }
    }

    private func removeImageFile(_ filename: String?) {
        guard let filename, let imagesDirectory else { return }
        try? FileManager.default.removeItem(at: imagesDirectory.appendingPathComponent(filename))
    }

    private func existingID(forHash hash: String) throws -> UUID? {
        try query("SELECT id FROM clipboard_items WHERE content_hash = ?", bindings: [.text(hash)]) {
            try uuid($0)
        }.first
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func optionalString(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : string(row, column)
    }

    private func string(_ row: OpaquePointer, _ column: Int32) -> String {
        let bytes = UnsafeBufferPointer(start: sqlite3_column_text(row, column),
                                        count: Int(sqlite3_column_bytes(row, column)))
        return String(decoding: bytes, as: UTF8.self)
    }

    private func uuid(_ row: OpaquePointer) throws -> UUID {
        guard let raw = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: raw)) else {
            throw TodoStoreError.database("剪贴板记录 ID 无效")
        }
        return id
    }

    private enum Value {
        case text(String), date(Date), integer(Int), null

        func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
            switch self {
            case .text(let value):
                let bytes = value.utf8CString
                return bytes.withUnsafeBufferPointer {
                    sqlite3_bind_text64(statement, index, $0.baseAddress, UInt64($0.count - 1),
                                        ClipboardStore.transient, UInt8(SQLITE_UTF8))
                }
            case .date(let value):
                return sqlite3_bind_double(statement, index, value.timeIntervalSince1970)
            case .integer(let value):
                return sqlite3_bind_int64(statement, index, Int64(value))
            case .null:
                return sqlite3_bind_null(statement, index)
            }
        }
    }

    private func transaction<Result>(_ work: () throws -> Result) throws -> Result {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func execute(_ sql: String, _ bindings: [Value] = []) throws {
        try statement(sql) { statement in
            for (index, value) in bindings.enumerated() {
                guard value.bind(to: statement, at: Int32(index + 1)) == SQLITE_OK else { throw failure() }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
    }

    private func query<T>(_ sql: String, bindings: [Value] = [], row: (OpaquePointer) throws -> T) throws -> [T] {
        try statement(sql) { statement in
            for (index, value) in bindings.enumerated() {
                guard value.bind(to: statement, at: Int32(index + 1)) == SQLITE_OK else { throw failure() }
            }
            var rows: [T] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: rows.append(try row(statement))
                case SQLITE_DONE: return rows
                default: throw failure()
                }
            }
        }
    }

    private func statement<T>(_ sql: String, _ work: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        return try work(statement)
    }

    private func failure() -> TodoStoreError {
        .database(String(cString: sqlite3_errmsg(db)))
    }
}
