import Foundation
import Testing
import TodoCore

struct TodoCoreTests {
    @Test func testOrderAndTimestampsSurviveReopeningDatabase() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        let start = date("2026-11-29T23:00:00Z")
        let finish = date("2026-11-30T10:00:00Z")

        let store = try TodoStore(url: url)
        let first = try store.add("第一项", at: start)
        let second = try store.add("第二项", at: start.addingTimeInterval(1))
        let third = try store.add("第三项", at: start.addingTimeInterval(2))
        try store.move(third, relativeTo: first, after: false)
        try store.setCompleted(first, true, at: finish)

        let reopened = try TodoStore(url: url).snapshot()
        #expect(reopened.pending.map(\.id) == [third, second])
        #expect(reopened.completed.map(\.id) == [first])
        #expect(reopened.completed.first?.createdAt == start)
        #expect(reopened.completed.first?.completedAt == finish)
    }

    @Test func testReopeningTaskRetainsHistoryAndReturnsItToPending() throws {
        let store = try TodoStore()
        let first = try store.add("第一项")
        let second = try store.add("第二项")
        let finish = date("2026-11-30T10:00:00Z")
        try store.setCompleted(first, true, at: finish)
        try store.setCompleted(first, true, at: finish.addingTimeInterval(1))
        try store.setCompleted(first, false)

        let snapshot = try store.snapshot()
        #expect(snapshot.pending.map(\.id) == [second, first])
        #expect(snapshot.pending.last?.completedAt == nil)
        #expect(snapshot.completions.map(\.date) == [finish])
    }

    @Test func testMoveAfterAndIgnoreCompletedTargets() throws {
        let store = try TodoStore()
        let first = try store.add("第一项")
        let second = try store.add("第二项")
        let third = try store.add("第三项")
        try store.move(first, relativeTo: third, after: true)
        try store.setCompleted(third, true)
        try store.move(first, relativeTo: third, after: false)
        #expect(try store.snapshot().pending.map(\.id) == [second, first])
    }

    @Test func testDayWeekAndMonthUseLocalHalfOpenIntervals() throws {
        let store = try TodoStore()
        let task = try store.add("跨日任务", at: date("2026-11-29T15:59:59Z"))
        let start = date("2026-11-29T16:00:00Z")
        let other = try store.add("月末任务", at: start)
        try store.setCompleted(task, true, at: start)
        try store.setCompleted(task, false)
        try store.setCompleted(task, true, at: start.addingTimeInterval(60))
        try store.setCompleted(other, true, at: date("2026-11-30T16:00:00Z"))

        let calendar = ReportingCalendar(timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        let snapshot = try store.snapshot()
        let day = snapshot.activity(in: calendar.interval(.day, containing: start))
        #expect(day.created.map(\.task.id) == [other])
        #expect(day.completed.map(\.task.id) == [task])
        #expect(day.completed.first?.date == start.addingTimeInterval(60))

        let week = snapshot.activity(in: calendar.interval(.week, containing: start))
        #expect(week.created.map(\.task.id) == [other])
        #expect(Set(week.completed.map(\.task.id)) == [task, other])

        let month = snapshot.activity(in: calendar.interval(.month, containing: start))
        #expect(Set(month.created.map(\.task.id)) == [task, other])
        #expect(month.completed.map(\.task.id) == [task])
    }

    @Test func testBlankTitlesAreRejectedAndRenamePersists() throws {
        let store = try TodoStore()
        #expect(throws: TodoStoreError.self) { try store.add(" \n ") }
        let id = try store.add("  项目 'A'  ")
        #expect(try store.snapshot().pending.first?.title == "项目 'A'")
        #expect(throws: TodoStoreError.self) { try store.rename(id, to: " ") }
        try store.rename(id, to: "项目 B")
        #expect(try store.snapshot().pending.first?.title == "项目 B")
    }

    @Test func testDeletionPersistsAndRemovesOnlyTheSelectedTasksAndTheirHistory() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        let start = date("2026-11-30T04:00:00Z")
        let store = try TodoStore(url: url)
        let keepPending = try store.add("保留待办", at: start)
        let removePending = try store.add("删除待办", at: start)
        let removeCompleted = try store.add("删除已完成", at: start)
        let keepCompleted = try store.add("保留已完成", at: start)

        try store.setCompleted(removePending, true, at: start)
        try store.setCompleted(removePending, false)
        try store.setCompleted(removeCompleted, true, at: start)
        try store.setCompleted(keepCompleted, true, at: start)

        try store.delete(removePending)
        try store.delete(removeCompleted)

        let snapshot = try TodoStore(url: url).snapshot()
        #expect(snapshot.pending.map(\.id) == [keepPending])
        #expect(snapshot.completed.map(\.id) == [keepCompleted])
        #expect(snapshot.completions.map(\.taskID) == [keepCompleted])
        let activity = snapshot.activity(in: DateInterval(start: start, duration: 60))
        #expect(Set(activity.created.map(\.task.id)) == [keepPending, keepCompleted])
        #expect(activity.completed.map(\.task.id) == [keepCompleted])
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
