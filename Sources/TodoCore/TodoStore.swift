import CSQLite
import Foundation

public enum TodoStoreError: LocalizedError {
    case blankTitle
    case database(String)

    public var errorDescription: String? {
        switch self {
        case .blankTitle: return "请输入任务内容。"
        case .database(let message): return "无法访问任务数据库（\(message)）。"
        }
    }
}

public final class TodoStore {
    private let db: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let trashRetention: TimeInterval = 30 * 24 * 60 * 60

    public init(url: URL? = nil) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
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
        try execute("PRAGMA foreign_keys = ON")
        try execute("""
            CREATE TABLE IF NOT EXISTS tasks (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                created_at REAL NOT NULL,
                completed_at REAL,
                due_at REAL,
                deleted_at REAL,
                notes TEXT,
                recurrence TEXT,
                position INTEGER NOT NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS completions (
                id INTEGER PRIMARY KEY,
                task_id TEXT NOT NULL REFERENCES tasks(id),
                completed_at REAL NOT NULL,
                sync_id TEXT
            )
            """)
        try transaction {
            let taskColumns = try query("PRAGMA table_info(tasks)") { string($0, 1) }
            if !taskColumns.contains("due_at") {
                try execute("ALTER TABLE tasks ADD COLUMN due_at REAL")
            }
            if !taskColumns.contains("deleted_at") {
                try execute("ALTER TABLE tasks ADD COLUMN deleted_at REAL")
            }
            if !taskColumns.contains("notes") {
                try execute("ALTER TABLE tasks ADD COLUMN notes TEXT")
            }
            if !taskColumns.contains("recurrence") {
                try execute("ALTER TABLE tasks ADD COLUMN recurrence TEXT")
            }
            let columns = try query("PRAGMA table_info(completions)") { string($0, 1) }
            if !columns.contains("sync_id") {
                try execute("ALTER TABLE completions ADD COLUMN sync_id TEXT")
            }
            try execute("CREATE UNIQUE INDEX IF NOT EXISTS completion_sync_id ON completions(sync_id)")
            try execute("CREATE TABLE IF NOT EXISTS sync_state (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    public func add(_ title: String, at date: Date = .now, dueAt: Date? = nil,
                    notes: String? = nil, recurrence: RecurrenceRule? = nil) throws -> UUID {
        try mutate { try insertTask(title, at: date, dueAt: dueAt, notes: notes, recurrence: recurrence) }
    }

    private func insertTask(_ title: String, at date: Date, dueAt: Date? = nil,
                            notes: String? = nil, recurrence: RecurrenceRule? = nil) throws -> UUID {
        let title = try normalized(title)
        let notes = normalizedNotes(notes)
        let id = UUID()
        try execute("""
            INSERT INTO tasks (id, title, created_at, due_at, notes, recurrence, position)
            VALUES (?, ?, ?, ?, ?, ?, (SELECT COALESCE(MAX(position) + 1, 0) FROM tasks WHERE completed_at IS NULL))
            """, [.text(id.uuidString), .text(title), .date(date), dueAt.map(Value.date) ?? .null,
                  notes.map(Value.text) ?? .null, recurrence.map { .text($0.rawValue) } ?? .null])
        return id
    }

    public func importTasks(_ tasks: [ImportedTask], at date: Date = .now) throws {
        guard !tasks.isEmpty else { return }
        try mutate {
            for task in tasks {
                let id = try insertTask(task.title, at: date, dueAt: task.dueAt)
                if task.isCompleted {
                    try complete(.text(id.uuidString), at: date)
                }
            }
        }
    }

    public func rename(_ id: UUID, to title: String) throws {
        try mutate {
            try execute("UPDATE tasks SET title = ? WHERE id = ? AND deleted_at IS NULL",
                        [.text(try normalized(title)), .text(id.uuidString)])
        }
    }

    public func edit(_ original: TodoTask, title: String, dueAt: Date?) throws {
        try edit(original, title: title, dueAt: dueAt, notes: original.notes, recurrence: original.recurrence)
    }

    public func edit(_ original: TodoTask, title: String, dueAt: Date?, notes: String?, recurrence: RecurrenceRule?) throws {
        let title = try normalized(title)
        let cleanNotes = normalizedNotes(notes)
        let titleChanged = title != original.title
        let dueChanged = dueAt != original.dueAt
        let notesChanged = cleanNotes != original.notes
        let recurrenceChanged = recurrence != original.recurrence
        guard titleChanged || dueChanged || notesChanged || recurrenceChanged else { return }
        try mutate {
            try execute("""
                UPDATE tasks SET title = COALESCE(?, title),
                    due_at = CASE WHEN ? THEN ? ELSE due_at END,
                    notes = CASE WHEN ? THEN ? ELSE notes END,
                    recurrence = CASE WHEN ? THEN ? ELSE recurrence END
                WHERE id = ? AND deleted_at IS NULL
                """, [titleChanged ? .text(title) : .null,
                      .integer(dueChanged ? 1 : 0), dueAt.map(Value.date) ?? .null,
                      .integer(notesChanged ? 1 : 0), cleanNotes.map(Value.text) ?? .null,
                      .integer(recurrenceChanged ? 1 : 0), recurrence.map { .text($0.rawValue) } ?? .null,
                      .text(original.id.uuidString)])
        }
    }

    public func delete(_ id: UUID) throws {
        let key = Value.text(id.uuidString)
        try mutate {
            try removeTask(key)
        }
    }

    /// Confirms only the deletion generation shown to the user, even if sync changes it meanwhile.
    public func deleteFromTrash(_ id: UUID, expectedDeletedAt: Date) throws {
        let bindings: [Value] = [.text(id.uuidString), .date(expectedDeletedAt)]
        try mutate {
            try execute("""
                DELETE FROM completions WHERE task_id IN
                    (SELECT id FROM tasks WHERE id = ? AND deleted_at = ?)
                """, bindings)
            try execute("DELETE FROM tasks WHERE id = ? AND deleted_at = ?", bindings)
        }
    }

    public func moveToTrash(_ id: UUID, at date: Date = .now) throws {
        try mutate {
            try execute("UPDATE tasks SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL",
                        [.date(date), .text(id.uuidString)])
        }
    }

    public func restore(_ id: UUID) throws {
        try mutate {
            try execute("UPDATE tasks SET deleted_at = NULL WHERE id = ? AND deleted_at IS NOT NULL",
                        [.text(id.uuidString)])
        }
    }

    /// Trash expires after exactly 30 × 24 hours, independent of device time zone or DST.
    public func purgeExpiredTrash(at date: Date = .now) throws {
        try transaction {
            guard var state = try readSyncState() else {
                try removeExpiredTrash(at: date)
                return
            }
            let previous = state
            state.capture(try readLocalSyncTasks())
            try expireTrash(at: date, state: &state)
            if state != previous { try saveSyncState(state) }
        }
    }

    private func removeExpiredTrash(at date: Date) throws {
        let cutoff = Value.date(date.addingTimeInterval(-Self.trashRetention))
        try execute("DELETE FROM completions WHERE task_id IN (SELECT id FROM tasks WHERE deleted_at <= ?)",
                    [cutoff])
        try execute("DELETE FROM tasks WHERE deleted_at <= ?", [cutoff])
    }

    public func setCompleted(_ id: UUID, _ completed: Bool, at date: Date = .now) throws {
        let key = Value.text(id.uuidString)
        try mutate {
            if completed {
                try complete(key, at: date)
            } else {
                try execute("""
                    UPDATE tasks SET completed_at = NULL,
                        position = (SELECT COALESCE(MAX(position) + 1, 0) FROM tasks WHERE completed_at IS NULL)
                    WHERE id = ? AND completed_at IS NOT NULL AND deleted_at IS NULL
                    """, [key])
            }
        }
    }

    private func complete(_ key: Value, at date: Date) throws {
        let info = try query("SELECT due_at, recurrence FROM tasks WHERE id = ? AND completed_at IS NULL AND deleted_at IS NULL",
                             bindings: [key]) { row in
            (dueAt: optionalDate(row, 0), recurrence: optionalString(row, 1).flatMap(RecurrenceRule.init(rawValue:)))
        }.first
        guard let info else { return }
        if let rule = info.recurrence {
            let nextDue = rule.nextDate(after: info.dueAt ?? date, relativeTo: date)
            try execute("UPDATE tasks SET due_at = ? WHERE id = ? AND completed_at IS NULL AND deleted_at IS NULL",
                        [.date(nextDue), key])
            if sqlite3_changes(db) == 1 {
                try execute("INSERT INTO completions (task_id, completed_at, sync_id) VALUES (?, ?, ?)",
                            [key, .date(date), .text(UUID().uuidString)])
            }
        } else {
            try execute("UPDATE tasks SET completed_at = ? WHERE id = ? AND completed_at IS NULL AND deleted_at IS NULL",
                        [.date(date), key])
            if sqlite3_changes(db) == 1 {
                try execute("INSERT INTO completions (task_id, completed_at, sync_id) VALUES (?, ?, ?)",
                            [key, .date(date), .text(UUID().uuidString)])
            }
        }
    }

    public func revertLastRecurringCompletion(_ id: UUID, restoringDueAt previousDueAt: Date?) throws {
        let key = Value.text(id.uuidString)
        try mutate {
            try execute("""
                DELETE FROM completions WHERE id = (
                    SELECT id FROM completions WHERE task_id = ? ORDER BY completed_at DESC, id DESC LIMIT 1
                )
                """, [key])
            try execute("UPDATE tasks SET due_at = ? WHERE id = ? AND completed_at IS NULL AND deleted_at IS NULL",
                        [previousDueAt.map(Value.date) ?? .null, key])
        }
    }

    public func move(_ id: UUID, relativeTo target: UUID, after: Bool) throws {
        guard id != target else { return }
        try mutate {
            let ranks = try query("""
                SELECT id, position, due_at FROM tasks
                WHERE completed_at IS NULL AND deleted_at IS NULL ORDER BY position, id
                """) { row in
                (id: try uuid(row), position: Int(sqlite3_column_int64(row, 1)), dueAt: optionalDate(row, 2))
            }
            guard let task = ranks.first(where: { $0.id == id }) else { return }
            let group = ranks.filter { $0.dueAt == task.dueAt }
            var ids = group.map(\.id)
            guard let source = ids.firstIndex(of: id), ids.contains(target) else { return }
            ids.remove(at: source)
            let destination = ids.firstIndex(of: target)!
            ids.insert(id, at: after ? destination + 1 : destination)
            let positions = group.map(\.position)
            // Devices working offline can assign the same rank to different tasks.
            let slots = Set(positions).count == group.count ? positions : Array(group.indices)
            for (position, taskID) in zip(slots, ids) {
                try execute("UPDATE tasks SET position = ? WHERE id = ? AND position != ?",
                            [.integer(position), .text(taskID.uuidString), .integer(position)])
            }
        }
    }

    public func snapshot() throws -> TaskSnapshot {
        try transaction(immediate: false) { try readSnapshot() }
    }

    private func readSnapshot() throws -> TaskSnapshot {
        let pending = try pendingTasks()
        let completed = try query("""
            SELECT id, title, created_at, completed_at, due_at, notes, recurrence FROM tasks
            WHERE completed_at IS NOT NULL AND deleted_at IS NULL ORDER BY completed_at DESC, position DESC, id
            """, row: task)
        let events = try query("""
            SELECT completions.task_id, completions.completed_at FROM completions
            JOIN tasks ON tasks.id = completions.task_id WHERE tasks.deleted_at IS NULL
            ORDER BY completions.completed_at DESC, completions.id DESC
            """) { row in
            Completion(taskID: try uuid(row), date: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)))
        }
        let trash = try query("""
            SELECT id, title, created_at, completed_at, due_at, notes, recurrence, deleted_at FROM tasks
            WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC, id
            """) { row in
            TrashedTask(task: try task(row), deletedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 7)))
        }
        return TaskSnapshot(pending: pending, completed: completed, completions: events, trash: trash)
    }

    private func pendingTasks() throws -> [TodoTask] {
        try query("""
            SELECT id, title, created_at, completed_at, due_at, notes, recurrence FROM tasks
            WHERE completed_at IS NULL AND deleted_at IS NULL ORDER BY due_at IS NULL, due_at, position, id
            """, row: task)
    }

    private func task(_ row: OpaquePointer) throws -> TodoTask {
        return TodoTask(id: try uuid(row), title: string(row, 1),
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)),
                        completedAt: optionalDate(row, 3), dueAt: optionalDate(row, 4),
                        notes: optionalString(row, 5),
                        recurrence: optionalString(row, 6).flatMap(RecurrenceRule.init(rawValue:)))
    }

    private func optionalString(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : string(row, column)
    }

    private func optionalDate(_ row: OpaquePointer, _ column: Int32) -> Date? {
        sqlite3_column_type(row, column) == SQLITE_NULL
            ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, column))
    }

    private func string(_ row: OpaquePointer, _ column: Int32) -> String {
        let bytes = UnsafeBufferPointer(start: sqlite3_column_text(row, column),
                                        count: Int(sqlite3_column_bytes(row, column)))
        return String(decoding: bytes, as: UTF8.self)
    }

    private func uuid(_ row: OpaquePointer) throws -> UUID {
        guard let raw = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: raw)) else {
            throw TodoStoreError.database("任务 ID 无效")
        }
        return id
    }

    private func normalized(_ title: String) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TodoStoreError.blankTitle }
        return title
    }

    private func normalizedNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private enum Value {
        case text(String), date(Date), integer(Int), null

        func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
            switch self {
            case .text(let value):
                let bytes = value.utf8CString
                return bytes.withUnsafeBufferPointer {
                    sqlite3_bind_text64(statement, index, $0.baseAddress, UInt64($0.count - 1), TodoStore.transient,
                                        UInt8(SQLITE_UTF8))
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

    private func transaction<Result>(immediate: Bool = true, _ work: () throws -> Result) throws -> Result {
        try execute(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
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

extension TodoStore {
    func exchangeSyncState(deviceID: UUID, remote: [SyncState], pruneExpiredTrashAt date: Date? = nil) throws -> SyncState {
        try transaction {
            let previous = try readSyncState()
            var current = previous ?? SyncState(deviceID: deviceID)
            current.deviceID = deviceID
            current.capture(try readLocalSyncTasks())

            let localRecords = current.records
            for state in remote { current.merge(state) }
            for (key, record) in current.records where record != localRecords[key] {
                try applySyncRecord(record, key: .text(key))
            }
            if let date {
                // Read and apply remote restores before making any expiry tombstones.
                try expireTrash(at: date, state: &current)
            }
            if current != previous {
                try saveSyncState(current)
            }
            return current
        }
    }

    private func expireTrash(at date: Date, state: inout SyncState) throws {
        let cutoff = date.addingTimeInterval(-Self.trashRetention)
        for (key, record) in state.records {
            guard case .task(let task) = record,
                  let deletion = task.deletedAt, let deletedAt = deletion.value,
                  deletedAt <= cutoff else { continue }
            state.records[key] = .expired(deletion.stamp)
        }
        try removeExpiredTrash(at: date)
        state.capture(try readLocalSyncTasks())
    }

    private func mutate<Result>(_ work: () throws -> Result) throws -> Result {
        try transaction {
            let result = try work()
            if var state = try readSyncState() {
                let previous = state
                state.capture(try readLocalSyncTasks())
                if state != previous { try saveSyncState(state) }
            }
            return result
        }
    }

    private func readSyncState() throws -> SyncState? {
        try query("SELECT payload FROM sync_state WHERE id = 1") { row in
            try JSONDecoder().decode(SyncState.self, from: Data(string(row, 0).utf8))
        }.first
    }

    private func saveSyncState(_ state: SyncState) throws {
        let payload = try JSONEncoder().encode(state)
        try execute("INSERT OR REPLACE INTO sync_state (id, payload) VALUES (1, ?)",
                    [.text(String(decoding: payload, as: UTF8.self))])
    }

    private func readLocalSyncTasks() throws -> [String: LocalSyncTask] {
        // Assign stable cross-device IDs to completion events from older app versions.
        let legacy = try query("SELECT id FROM completions WHERE sync_id IS NULL") {
            Int(sqlite3_column_int64($0, 0))
        }
        for id in legacy {
            try execute("UPDATE completions SET sync_id = ? WHERE id = ?", [.text(UUID().uuidString), .integer(id)])
        }

        let rows = try query("SELECT id, title, created_at, completed_at, due_at, notes, recurrence, position, deleted_at FROM tasks") { row in
            let task = try task(row)
            return (task.id.uuidString, LocalSyncTask(title: task.title, createdAt: task.createdAt,
                completedAt: task.completedAt, dueAt: task.dueAt, position: Int(sqlite3_column_int64(row, 7)),
                deletedAt: optionalDate(row, 8), notes: task.notes, recurrence: task.recurrence))
        }
        var tasks = Dictionary(uniqueKeysWithValues: rows)
        let events = try query("SELECT task_id, sync_id, completed_at FROM completions") { row in
            (string(row, 0), string(row, 1), Date(timeIntervalSince1970: sqlite3_column_double(row, 2)))
        }
        for (taskID, eventID, date) in events {
            tasks[taskID]?.events[eventID] = date
        }
        return tasks
    }

    private func applySyncRecord(_ record: SyncRecord, key: Value) throws {
        switch record {
        case .deleted, .expired:
            try removeTask(key)
        case .task(let task):
            try execute("""
                INSERT INTO tasks (id, title, created_at, completed_at, due_at, notes, recurrence, position, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title,
                    completed_at = excluded.completed_at, due_at = excluded.due_at,
                    notes = excluded.notes, recurrence = excluded.recurrence,
                    position = excluded.position, deleted_at = excluded.deleted_at
                """, [key, .text(task.title.value), .date(task.createdAt),
                      task.completedAt.value.map(Value.date) ?? .null,
                      task.dueAt?.value.map(Value.date) ?? .null,
                      task.notes?.value.map(Value.text) ?? .null,
                      task.recurrence?.value.map { .text($0.rawValue) } ?? .null,
                      .integer(task.position.value),
                      task.deletedAt?.value.map(Value.date) ?? .null])
            for (eventID, date) in task.events {
                try execute("""
                    INSERT INTO completions (task_id, completed_at, sync_id) VALUES (?, ?, ?)
                    ON CONFLICT(sync_id) DO UPDATE SET completed_at = MIN(completed_at, excluded.completed_at)
                    """, [key, .date(date), .text(eventID)])
            }
        }
    }

    private func removeTask(_ key: Value) throws {
        try execute("DELETE FROM completions WHERE task_id = ?", [key])
        try execute("DELETE FROM tasks WHERE id = ?", [key])
    }
}
