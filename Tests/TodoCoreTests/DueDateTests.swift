import Foundation
import Testing
import TodoCore

struct DueDateTests {
    @Test func pendingTasksWithDeadlinesAppearFirstInDeadlineOrder() throws {
        let store = try TodoStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let undated = try store.add("无到期时间", at: now)
        let later = try store.add("晚到期", at: now, dueAt: now.addingTimeInterval(7200))
        let earliest = try store.add("早到期", at: now, dueAt: now.addingTimeInterval(3600))
        let overdue = try store.add("已过期", at: now, dueAt: now.addingTimeInterval(-60))

        #expect(try store.snapshot().pending.map(\.id) == [overdue, earliest, later, undated])

        try store.setCompleted(overdue, true, at: now)
        let snapshot = try store.snapshot()
        #expect(snapshot.pending.map(\.id) == [earliest, later, undated])
        #expect(snapshot.completed.map(\.id) == [overdue])

        let task = try #require(snapshot.pending.last)
        try store.edit(task, title: task.title, dueAt: now)
        #expect(try store.snapshot().pending.map(\.id) == [undated, earliest, later])
    }

    @Test func manualOrderAppliesWithinEqualDeadlinesAndUndatedTasks() throws {
        let store = try TodoStore()
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try store.add("同一到期时间 1", dueAt: due)
        let noDate = try store.add("无到期时间 1")
        let later = try store.add("较晚到期", dueAt: due.addingTimeInterval(60))
        let second = try store.add("同一到期时间 2", dueAt: due)
        let anotherNoDate = try store.add("无到期时间 2")

        try store.move(second, relativeTo: first, after: false)
        try store.move(anotherNoDate, relativeTo: noDate, after: false)
        try store.move(later, relativeTo: second, after: false)
        #expect(try store.snapshot().pending.map(\.id) == [second, first, later, anotherNoDate, noDate])

        let moved = try #require(store.snapshot().pending.first { $0.id == later })
        try store.edit(moved, title: moved.title, dueAt: nil)
        #expect(try store.snapshot().pending.map(\.id) == [second, first, anotherNoDate, later, noDate])
    }

    @Test func savingAndClearingDeadlinePreservesLifecycleTimestamps() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite3")
        defer { try? FileManager.default.removeItem(at: path) }
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        let completed = created.addingTimeInterval(600)
        let due = created.addingTimeInterval(3600)
        let store = try TodoStore(url: path)
        let id = try store.add("先做这条", at: created, dueAt: due)
        try store.setCompleted(id, true, at: completed)

        let reopened = try TodoStore(url: path)
        let original = try #require(reopened.snapshot().completed.first)
        #expect(original.dueAt == due)
        try reopened.edit(original, title: "改标题并清除到期时间", dueAt: nil)
        let edited = try #require(store.snapshot().completed.first)
        #expect(edited.dueAt == nil)
        #expect(edited.title == "改标题并清除到期时间")
        #expect(edited.createdAt == created)
        #expect(edited.completedAt == completed)
    }

    @Test func syncMergesDeadlineChangesWithTitleEditsAndPropagatesClearing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try TodoStore()
        let second = try TodoStore()
        let a = FolderSync(directory: folder, deviceID: UUID())
        let b = FolderSync(directory: folder, deviceID: UUID())
        let due = Date(timeIntervalSince1970: 1_800_003_600)
        try first.add("初始标题")
        try a.exchange(with: first)
        try b.exchange(with: second)
        let firstTask = try #require(first.snapshot().pending.first)
        let secondTask = try #require(second.snapshot().pending.first)

        try first.edit(firstTask, title: firstTask.title, dueAt: due)
        try second.edit(secondTask, title: "另一台 Mac 改的标题", dueAt: nil)
        try a.exchange(with: first)
        try b.exchange(with: second)
        try a.exchange(with: first)
        let merged = try #require(first.snapshot().pending.first)
        #expect(merged.title == "另一台 Mac 改的标题")
        #expect(merged.dueAt == due)
        try first.edit(merged, title: merged.title, dueAt: nil)
        try a.exchange(with: first)
        try b.exchange(with: second)
        #expect(try second.snapshot().pending.first?.dueAt == nil)
    }
}
