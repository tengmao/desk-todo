import Foundation
import Testing
import TodoCore

struct TaskDateGroupTests {
    private var calendar: Calendar {
        ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!).calendar
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    @Test func groupsUseExactDeadlineAndLocalDayBoundaries() throws {
        let store = try TodoStore()
        let now = date("2026-12-01T04:00:00Z")
        let undated = try store.add("未定日期")
        let late = try store.add("第八天", dueAt: date("2026-12-08T16:00:00Z"))
        let seventh = try store.add("第七天结束前", dueAt: date("2026-12-08T15:59:59Z"))
        let tomorrow = try store.add("明天零点", dueAt: date("2026-12-01T16:00:00Z"))
        let today = try store.add("今天结束前", dueAt: date("2026-12-01T15:59:59Z"))
        let overdue = try store.add("正好到期", dueAt: now)
        let past = try store.add("昨天", dueAt: date("2026-11-30T15:59:59Z"))
        let done = try store.add("已经完成", dueAt: now)
        try store.setCompleted(done, true, at: now)
        let snapshot = try store.snapshot()
        let sections = TaskDateGroup.sections(tasks: snapshot.pending + snapshot.completed,
                                               now: now, calendar: calendar)
        #expect(sections.map(\.group) == [.overdue, .today, .nextSevenDays, .later, .undated])
        #expect(sections.map { $0.tasks.map(\.id) } == [[past, overdue], [today], [tomorrow, seventh], [late], [undated]])
    }

    @Test func groupingPreservesManualOrderAndHidesEmptyGroups() throws {
        let store = try TodoStore()
        let first = try store.add("一")
        let second = try store.add("二")
        try store.move(second, relativeTo: first, after: false)
        let sections = TaskDateGroup.sections(tasks: try store.snapshot().pending,
                                               now: .now, calendar: calendar)
        #expect(sections.map(\.group) == [.undated])
        #expect(sections.first?.tasks.map(\.id) == [second, first])
        #expect(TaskDateGroup.sections(tasks: [], now: .now, calendar: calendar).isEmpty)
    }

    @Test func sevenDaysUsesCalendarAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let store = try TodoStore()
        let now = date("2026-03-07T20:00:00Z")
        let seventh = try store.add("第七天末", dueAt: date("2026-03-15T06:59:59Z"))
        let eighth = try store.add("第八天开始", dueAt: date("2026-03-15T07:00:00Z"))
        let sections = TaskDateGroup.sections(tasks: try store.snapshot().pending,
                                               now: now, calendar: calendar)
        #expect(sections.map(\.group) == [.nextSevenDays, .later])
        #expect(sections.map { $0.tasks.map(\.id) } == [[seventh], [eighth]])
    }
}
