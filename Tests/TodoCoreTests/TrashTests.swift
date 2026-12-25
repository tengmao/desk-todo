import CSQLite
import Foundation
import Testing
import TodoCore

struct TrashTests {
    @Test func trashSurvivesRestartAndRestorePreservesDatesAndCompletionHistory() throws {
        let url = scratchURL().appendingPathExtension("sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        let firstFinish = created.addingTimeInterval(60)
        let lastFinish = created.addingTimeInterval(120)
        let deleted = created.addingTimeInterval(180)
        let due = created.addingTimeInterval(3600)
        let store = try TodoStore(url: url)
        let id = try store.add("保留完整记录", at: created, dueAt: due)
        try store.setCompleted(id, true, at: firstFinish)
        try store.setCompleted(id, false)
        try store.setCompleted(id, true, at: lastFinish)
        let original = try #require(store.snapshot().completed.first)
        try store.moveToTrash(id, at: deleted)

        let reopened = try TodoStore(url: url)
        let hidden = try reopened.snapshot()
        #expect(hidden.pending.isEmpty)
        #expect(hidden.completed.isEmpty)
        #expect(hidden.completions.isEmpty)
        #expect(hidden.trash.first?.task == original)
        #expect(hidden.trash.first?.deletedAt == deleted)
        let activity = hidden.activity(in: DateInterval(start: created, duration: 7200))
        #expect(activity.created.isEmpty)
        #expect(activity.completed.isEmpty)

        try reopened.restore(id)
        let restored = try reopened.snapshot()
        #expect(restored.trash.isEmpty)
        #expect(restored.completed == [original])
        #expect(restored.completions.map(\.date) == [lastFinish, firstFinish])
    }

    @Test func staleTaskActionsCannotEditCompleteOrMoveTrashedTasks() throws {
        let store = try TodoStore()
        let first = try store.add("第一项")
        let second = try store.add("第二项")
        let third = try store.add("第三项")
        let original = try #require(store.snapshot().pending.first)
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        try store.moveToTrash(first, at: deleted)
        try store.moveToTrash(first, at: deleted.addingTimeInterval(60))
        try store.rename(first, to: "不应改名")
        try store.edit(original, title: "不应编辑", dueAt: deleted)
        try store.setCompleted(first, true)
        try store.move(first, relativeTo: third, after: true)
        try store.move(second, relativeTo: first, after: false)
        #expect(try store.snapshot().trash.first?.task == original)
        #expect(try store.snapshot().trash.first?.deletedAt == deleted)
        try store.restore(first)
        #expect(try store.snapshot().pending.map(\.id) == [first, second, third])
        #expect(try store.snapshot().completions.isEmpty)

        try store.setCompleted(first, true, at: deleted)
        try store.moveToTrash(first, at: deleted)
        try store.setCompleted(first, false)
        try store.restore(first)
        #expect(try store.snapshot().completed.first?.completedAt == deleted)
    }

    @Test func purgeUsesExactThirtyDayCutoffAndPermanentDeleteCannotBeRestored() throws {
        let store = try TodoStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expired = try store.add("正好到期")
        let older = try store.add("更早到期")
        let recent = try store.add("还差一秒")
        let active = try store.add("保留活动任务")
        try store.setCompleted(expired, true, at: now.addingTimeInterval(-3_000_000))
        try store.moveToTrash(expired, at: now.addingTimeInterval(-2_592_000))
        try store.moveToTrash(older, at: now.addingTimeInterval(-2_592_001))
        try store.moveToTrash(recent, at: now.addingTimeInterval(-2_591_999))
        try store.purgeExpiredTrash(at: now)
        try store.restore(expired)
        try store.restore(older)
        #expect(try store.snapshot().trash.map(\.id) == [recent])
        #expect(try store.snapshot().pending.map(\.id) == [active])
        #expect(try store.snapshot().completions.isEmpty)
        try store.delete(recent)
        try store.restore(recent)
        #expect(try store.snapshot().trash.isEmpty)
        #expect(try store.snapshot().pending.map(\.id) == [active])
    }

    @Test func databaseWithoutTrashColumnMigratesWithoutLosingTasksOrHistory() throws {
        let url = scratchURL().appendingPathExtension("sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE tasks (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL,
                created_at REAL NOT NULL, completed_at REAL, position INTEGER NOT NULL);
            CREATE TABLE completions (id INTEGER PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id),
                completed_at REAL NOT NULL);
            INSERT INTO tasks VALUES ('\(id.uuidString)', '旧数据库任务', 1800000000, 1800000060, 0);
            INSERT INTO completions VALUES (1, '\(id.uuidString)', 1800000060);
            """
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        #expect(result == SQLITE_OK)
        let store = try TodoStore(url: url)
        #expect(try store.snapshot().completed.first?.id == id)
        #expect(try store.snapshot().trash.isEmpty)
        try store.moveToTrash(id)
        try TodoStore(url: url).restore(id)
        #expect(try store.snapshot().completed.first?.title == "旧数据库任务")
        #expect(try store.snapshot().completions.first?.date == Date(timeIntervalSince1970: 1_800_000_060))
    }

    @Test func offlineEditsDoNotResurrectTrashAndRestoreSyncsAllHistory() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try first.add("同步任务", at: date, dueAt: date.addingTimeInterval(3600))
        try a.exchange(with: first)
        try b.exchange(with: second)
        try first.moveToTrash(id, at: date.addingTimeInterval(30))
        try second.rename(id, to: "离线标题")
        try second.setCompleted(id, true, at: date.addingTimeInterval(60))
        try a.exchange(with: first)
        try b.exchange(with: second)
        try a.exchange(with: first)
        let hidden = try second.snapshot()
        #expect(hidden.pending.isEmpty)
        #expect(hidden.completed.isEmpty)
        #expect(hidden.completions.isEmpty)
        #expect(hidden.trash.first?.task.title == "离线标题")
        #expect(hidden.trash.first?.task.completedAt == date.addingTimeInterval(60))
        #expect(try first.snapshot() == hidden)
        try second.restore(id)
        try b.exchange(with: second)
        try a.exchange(with: first)
        #expect(try first.snapshot().trash.isEmpty)
        #expect(try first.snapshot().completed.first?.title == "离线标题")
        #expect(try first.snapshot().completions.map(\.date) == [date.addingTimeInterval(60)])
    }

    @Test func explicitPermanentTombstoneWinsConcurrentRestore() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try first.add("永久删除胜出")
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second)
        try first.delete(id)
        try second.restore(id)
        try second.rename(id, to: "离线恢复的修改")
        try b.exchange(with: second)
        try a.exchange(with: first)
        try b.exchange(with: second)
        #expect(try first.snapshot() == .empty)
        #expect(try second.snapshot() == .empty)
    }

    @Test func legacySyncDocumentIsReadAndRepublishedWithTrashSafeVersion() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = UUID()
        let id = UUID()
        let file = folder.appendingPathComponent("DeskTodo-\(device.uuidString).json")
        let legacy = """
        {"version":1,"state":{"deviceID":"\(device)","clock":1,"records":{
          "\(id)":{"task":{"_0":{"createdAt":800000000,
            "title":{"value":"旧同步任务","stamp":{"counter":1,"deviceID":"\(device)"}},
            "completedAt":{"value":null,"stamp":{"counter":1,"deviceID":"\(device)"}},
            "position":{"value":0,"stamp":{"counter":1,"deviceID":"\(device)"}},"events":{}}}}
        }}}
        """
        try Data(legacy.utf8).write(to: file)
        let store = try TodoStore()
        let sync = FolderSync(directory: folder, deviceID: device)
        try sync.exchange(with: store)
        #expect(try store.snapshot().pending.first?.id == id)
        #expect(try store.snapshot().pending.first?.title == "旧同步任务")
        #expect(try store.snapshot().trash.isEmpty)
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(document["version"] as? Int == 2)
        try store.moveToTrash(id)
        try sync.exchange(with: store)
        let other = try TodoStore()
        try FolderSync(directory: folder, deviceID: UUID()).exchange(with: other)
        #expect(try other.snapshot().pending.isEmpty)
        #expect(try other.snapshot().trash.first?.id == id)
    }

    @Test func syncReadsRemoteRestoreBeforeApplyingLocalTrashExpiry() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try first.add("另一台已恢复")
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second)
        try second.restore(id)
        try b.exchange(with: second, pruneExpiredTrashAt: deleted.addingTimeInterval(2_500_000))

        // This Mac has been offline past the retention window, but must first read the restore.
        try a.exchange(with: first, pruneExpiredTrashAt: deleted.addingTimeInterval(2_592_000))
        #expect(try first.snapshot().pending.map(\.id) == [id])
        #expect(try first.snapshot().trash.isEmpty)
        try b.exchange(with: second)
        #expect(try second.snapshot().pending.map(\.id) == [id])
    }

    @Test func syncPrunesExpiredMergedTrashAndPublishesExpiryImmediately() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let third = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try first.add("到期清理并发布")
        try first.setCompleted(id, true, at: deleted.addingTimeInterval(-60))
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second, pruneExpiredTrashAt: deleted.addingTimeInterval(2_592_000))
        #expect(try second.snapshot() == .empty)
        // The first exchange must already publish its deletion for another Mac to consume.
        try FolderSync(directory: folder, deviceID: UUID()).exchange(with: third)
        #expect(try third.snapshot() == .empty)
        try a.exchange(with: first)
        #expect(try first.snapshot() == .empty)
    }

    @Test func delayedRestoreSurvivesAutomaticExpiryButOfflineTitleEditCannotReviveOldGeneration() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let third = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let c = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try first.add("恢复尚未上传")
        try a.exchange(with: first)
        try b.exchange(with: second)
        try c.exchange(with: third)
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second)
        try second.restore(id)
        try third.rename(id, to: "不知删除的离线编辑")

        try a.exchange(with: first, pruneExpiredTrashAt: deleted.addingTimeInterval(2_592_000))
        #expect(try first.snapshot() == .empty)
        try c.exchange(with: third)
        #expect(try third.snapshot() == .empty)
        // The restore was made against the old deletion, but reaches the folder after expiry.
        try b.exchange(with: second)
        try a.exchange(with: first)
        try c.exchange(with: third)
        #expect(try first.snapshot().pending.map(\.id) == [id])
        #expect(try second.snapshot().pending.map(\.id) == [id])
        #expect(try third.snapshot().pending.map(\.id) == [id])
    }

    @Test func laterTrashGenerationSurvivesPriorExpiryUntilItsOwnRetentionEnds() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let laterDeletion = deleted.addingTimeInterval(86_400)
        let id = try first.add("恢复后再次删除")
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second)
        try second.restore(id)
        try second.moveToTrash(id, at: laterDeletion)
        // Standalone cleanup must also use a conditional expiry once sync metadata exists.
        try first.purgeExpiredTrash(at: deleted.addingTimeInterval(2_592_000))
        try a.exchange(with: first)
        #expect(try first.snapshot() == .empty)
        try b.exchange(with: second)
        try a.exchange(with: first, pruneExpiredTrashAt: deleted.addingTimeInterval(2_592_000))
        #expect(try first.snapshot().trash.first?.id == id)
        #expect(try first.snapshot().trash.first?.deletedAt == laterDeletion)
        try a.exchange(with: first, pruneExpiredTrashAt: laterDeletion.addingTimeInterval(2_592_000))
        try b.exchange(with: second)
        #expect(try first.snapshot() == .empty)
        #expect(try second.snapshot() == .empty)
    }

    @Test(arguments: [false, true])
    func failedSyncReadNeverPurgesRecoverableTrash(unreadableFile: Bool) throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try TodoStore()
        let sync = FolderSync(directory: folder, deviceID: UUID())
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try store.add("同步失败保留回收站")
        try store.setCompleted(id, true, at: deleted)
        try store.moveToTrash(id, at: deleted)
        try sync.exchange(with: store)
        let before = try store.snapshot()
        let badFile = folder.appendingPathComponent("DeskTodo-\(UUID()).json")
        if unreadableFile {
            try FileManager.default.createDirectory(at: badFile, withIntermediateDirectories: false)
        } else {
            try Data("malformed sync document".utf8).write(to: badFile)
        }

        #expect(throws: (any Error).self) {
            try sync.exchange(with: store, pruneExpiredTrashAt: deleted.addingTimeInterval(2_592_000))
        }
        #expect(try store.snapshot() == before)
        try store.restore(id)
        #expect(try store.snapshot().completed.map(\.id) == [id])
        #expect(try store.snapshot().completions.map(\.date) == [deleted])
    }

    @Test func stalePermanentDeleteConfirmationCannotRemoveRestoredOrRetrashedTask() throws {
        let store = try TodoStore()
        let id = try store.add("确认期间被恢复")
        let deleted = Date(timeIntervalSince1970: 1_800_000_000)
        try store.setCompleted(id, true, at: deleted.addingTimeInterval(-60))
        try store.moveToTrash(id, at: deleted)
        try store.restore(id)
        try store.deleteFromTrash(id, expectedDeletedAt: deleted)
        #expect(try store.snapshot().completed.map(\.id) == [id])
        #expect(try store.snapshot().completions.count == 1)

        let laterDeletion = deleted.addingTimeInterval(30)
        try store.moveToTrash(id, at: laterDeletion)
        try store.deleteFromTrash(id, expectedDeletedAt: deleted)
        #expect(try store.snapshot().trash.first?.deletedAt == laterDeletion)
        try store.deleteFromTrash(id, expectedDeletedAt: laterDeletion)
        try store.restore(id)
        #expect(try store.snapshot() == .empty)
    }

    @Test func matchingPermanentDeleteConfirmationPublishesTombstoneAndRemovesHistory() throws {
        let folder = scratchURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let id = try first.add("确认永久删除")
        let deleted = Date(timeIntervalSince1970: 1_800_000_000.125)
        try first.setCompleted(id, true, at: deleted)
        try first.moveToTrash(id, at: deleted)
        try a.exchange(with: first)
        try b.exchange(with: second)
        let confirmation = try #require(first.snapshot().trash.first)
        try first.deleteFromTrash(id, expectedDeletedAt: confirmation.deletedAt)
        try second.restore(id)
        try b.exchange(with: second)
        try a.exchange(with: first)
        try b.exchange(with: second)
        #expect(try first.snapshot() == .empty)
        #expect(try second.snapshot() == .empty)
    }

    private func scratchURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
}
