import Foundation
import Testing
@testable import TodoCore

@Suite
struct NotesAndRecurrenceTests {
    @Test
    func notesAndRecurrencePersistAndSyncAcrossDevices() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let macA = try TodoStore()
        let macB = try TodoStore()
        let syncA = FolderSync(directory: dir, deviceID: UUID())
        let syncB = FolderSync(directory: dir, deviceID: UUID())

        let due = Date(timeIntervalSince1970: 1_764_585_600) // 2025-12-01 10:40 UTC
        let id = try macA.add("每月模型报销", at: due, dueAt: due, notes: "  保留发票和账单  ", recurrence: .monthly)
        try syncA.exchange(with: macA)
        try syncB.exchange(with: macB)

        let synced = try #require(try macB.snapshot().pending.first(where: { $0.id == id }))
        #expect(synced.notes == "保留发票和账单")
        #expect(synced.recurrence == .monthly)

        // Clearing notes and changing recurrence merges back to macA.
        try macB.edit(synced, title: synced.title, dueAt: synced.dueAt, notes: "   ", recurrence: .weekly)
        try syncB.exchange(with: macB)
        try syncA.exchange(with: macA)

        let updated = try #require(try macA.snapshot().pending.first(where: { $0.id == id }))
        #expect(updated.notes == nil)
        #expect(updated.recurrence == .weekly)
    }

    @Test
    func completingRecurringTaskRecordsCompletionAdvancesDueDateAndCanRevert() throws {
        let store = try TodoStore()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let startDue = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9, minute: 0))!
        let completeTime = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10, minute: 0))!

        let id = try store.add("每周核对周报", at: startDue, dueAt: startDue, recurrence: .weekly)
        try store.setCompleted(id, true, at: completeTime)

        let afterComplete = try store.snapshot()
        #expect(afterComplete.completed.isEmpty)
        let nextTask = try #require(afterComplete.pending.first(where: { $0.id == id }))
        #expect(nextTask.completedAt == nil)
        let expectedNext = RecurrenceRule.weekly.nextDate(after: startDue, relativeTo: completeTime)
        #expect(nextTask.dueAt == expectedNext)
        #expect(afterComplete.completions.count == 1)
        #expect(afterComplete.completions.first?.taskID == id)

        try store.revertLastRecurringCompletion(id, restoringDueAt: startDue)
        let reverted = try store.snapshot()
        #expect(reverted.completions.isEmpty)
        #expect(reverted.pending.first(where: { $0.id == id })?.dueAt == startDue)
    }

    @Test
    func multiPeriodOverdueRecurrenceAdvancesIntoTheFuture() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let oldDue = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 9, minute: 0))!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 14, minute: 0))!
        let next = RecurrenceRule.weekly.nextDate(after: oldDue, relativeTo: now, calendar: calendar)
        #expect(next > now)
        #expect(calendar.component(.weekday, from: next) == calendar.component(.weekday, from: oldDue))
        #expect(calendar.component(.hour, from: next) == 9)
    }
}
