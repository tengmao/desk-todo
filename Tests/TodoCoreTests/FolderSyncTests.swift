import Foundation
import Testing
import TodoCore

struct FolderSyncTests {
    @Test func twoMacsMergeOfflineChangesAndKeepCompletionHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = try TodoStore()
        let second = try TodoStore()
        let firstSync = FolderSync(directory: folder, deviceID: UUID())
        let secondSync = FolderSync(directory: folder, deviceID: UUID())
        let date = Date(timeIntervalSince1970: 1_800_001_000)
        let item = try first.add("原始标题", at: date)
        try first.setCompleted(item, true, at: date.addingTimeInterval(30))
        try first.setCompleted(item, false)
        let other = try second.add("第二台 Mac 的任务", at: date)

        try firstSync.exchange(with: first)
        try secondSync.exchange(with: second)
        try firstSync.exchange(with: first)
        #expect(Set(try second.snapshot().pending.map(\.id)) == [item, other])

        try first.rename(item, to: "更新标题")
        try second.setCompleted(item, true, at: date.addingTimeInterval(90))
        try firstSync.exchange(with: first)
        try secondSync.exchange(with: second)
        try firstSync.exchange(with: first)
        let merged = try first.snapshot()
        #expect(merged.completed.first?.title == "更新标题")
        #expect(merged.completed.first?.createdAt == date)
        #expect(merged.completed.first?.completedAt == date.addingTimeInterval(90))
        #expect(merged.completions.map(\.date) == [date.addingTimeInterval(90), date.addingTimeInterval(30)])

        try first.delete(item)
        try second.rename(item, to: "离线编辑")
        try firstSync.exchange(with: first)
        try secondSync.exchange(with: second)
        let afterDelete = try second.snapshot()
        #expect(afterDelete.pending.map(\.id) == [other])
        #expect(afterDelete.completed.isEmpty)
        #expect(afterDelete.completions.isEmpty)
    }

    @Test func reorderAndNewWorkPersistAfterRestartAndResync() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = scratch.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let db = scratch.appendingPathComponent("first.sqlite3")
        let first = try TodoStore(url: db)
        let firstSync = FolderSync(directory: folder, deviceID: UUID())
        let secondSync = FolderSync(directory: folder, deviceID: UUID())
        let second = try TodoStore()
        let firstItem = try first.add("第一项")
        let secondItem = try first.add("第二项")
        try firstSync.exchange(with: first)
        try secondSync.exchange(with: second)
        try second.move(secondItem, relativeTo: firstItem, after: false)

        try secondSync.exchange(with: second)
        let reopened = try TodoStore(url: db)
        try firstSync.exchange(with: reopened)
        #expect(try reopened.snapshot().pending.map(\.id) == [secondItem, firstItem])
        let third = try reopened.add("第三项")
        try firstSync.exchange(with: reopened)
        try secondSync.exchange(with: second)
        #expect(try second.snapshot().pending.map(\.id) == [secondItem, firstItem, third])
    }
}
