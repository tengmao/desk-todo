import Foundation
import Testing
@testable import TodoCore

struct ReminderTests {
    private func calendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zone)!
        return result
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func task(_ title: String = "提交报告", due: String?, completed: Bool = false,
                      id: UUID = UUID()) -> TodoTask {
        TodoTask(id: id, title: title, createdAt: date("2026-11-01T00:00:00Z"),
                 completedAt: completed ? date("2026-11-30T00:00:00Z") : nil,
                 dueAt: due.map(date))
    }

    @Test func remindersUsePreviousDayLocalNineAndExactDeadline() {
        let result = TaskReminderPlanner.plan(
            tasks: [task(due: "2026-12-03T10:00:00Z")], now: date("2026-12-01T00:00:00Z"),
            calendar: calendar())
        #expect(result.map(\.fireDate) == [date("2026-12-02T01:00:00Z"), date("2026-12-03T10:00:00Z")])
        #expect(result.allSatisfy { $0.body.contains("提交报告") })
    }

    @Test func earlyDeadlinesNeverReceiveLateOnDayReminder() {
        let result = TaskReminderPlanner.plan(
            tasks: [task(due: "2026-12-02T00:30:00Z")], now: date("2026-12-01T00:00:00Z"),
            calendar: calendar())
        #expect(result.map(\.fireDate) == [date("2026-12-01T01:00:00Z"), date("2026-12-02T00:30:00Z")])
    }

    @Test func excludesPastExactNowCompletedAndUndatedTasks() {
        let now = date("2026-12-01T01:00:00Z")
        let result = TaskReminderPlanner.plan(tasks: [
            task(due: "2026-11-30T10:00:00Z"), task(due: nil),
            task(due: "2026-12-03T10:00:00Z", completed: true),
            task(due: "2026-12-01T01:00:00Z")
        ], now: now, calendar: calendar())
        #expect(result.isEmpty)
        #expect(TaskReminderPlanner.plan(tasks: [], now: now, calendar: calendar()).isEmpty)
    }

    @Test func optionsControlIndividualReminderDays() {
        let tasks = [task(due: "2026-12-03T10:00:00Z")]
        let now = date("2026-12-01T00:00:00Z")
        let previousOnly = TaskReminderOptions(remindPreviousDay: true, remindOnDueDay: false)
        let dueOnly = TaskReminderOptions(remindPreviousDay: false, remindOnDueDay: true)
        #expect(TaskReminderPlanner.plan(tasks: tasks, now: now, calendar: calendar(), options: previousOnly)
            .map(\.fireDate) == [date("2026-12-02T01:00:00Z")])
        #expect(TaskReminderPlanner.plan(tasks: tasks, now: now, calendar: calendar(), options: dueOnly)
            .map(\.fireDate) == [date("2026-12-03T10:00:00Z")])
    }

    @Test func identitiesSurviveTitleAndDeadlineEditsWhileContentsUpdate() {
        let id = UUID()
        let now = date("2026-12-01T00:00:00Z")
        let first = TaskReminderPlanner.plan(tasks: [task("旧标题", due: "2026-12-03T10:00:00Z", id: id)],
                                            now: now, calendar: calendar())
        let edited = TaskReminderPlanner.plan(tasks: [task("新标题", due: "2026-12-04T10:00:00Z", id: id)],
                                             now: now, calendar: calendar())
        #expect(first.map(\.id) == edited.map(\.id))
        #expect(first.map(\.fireDate) != edited.map(\.fireDate))
        #expect(edited.allSatisfy { $0.body.contains("新标题") && !$0.body.contains("旧标题") })
    }

    @Test func notificationSignaturesInvalidateEditedCompletedDeletedAndUndatedTasks() {
        let id = UUID()
        let original = task("旧标题", due: "2026-12-03T10:00:00Z", id: id)
        let signature = TaskReminderPlanner.taskSignatures(for: [original])[id.uuidString]
        #expect(signature != nil)
        #expect(signature != TaskReminderPlanner.taskSignatures(for: [
            task("新标题", due: "2026-12-03T10:00:00Z", id: id)
        ])[id.uuidString])
        #expect(signature != TaskReminderPlanner.taskSignatures(for: [
            task("旧标题", due: "2026-12-04T10:00:00Z", id: id)
        ])[id.uuidString])
        #expect(TaskReminderPlanner.taskSignatures(for: [
            task(due: "2026-12-03T10:00:00Z", completed: true, id: id), task(due: nil)
        ]).isEmpty)
        #expect(TaskReminderPlanner.taskSignatures(for: []).isEmpty)
    }

    @Test func daylightSavingTransitionPreservesLocalNine() {
        let result = TaskReminderPlanner.plan(
            tasks: [task(due: "2026-03-09T07:30:00Z")], now: date("2026-03-06T00:00:00Z"),
            calendar: calendar("America/Los_Angeles"))
        #expect(result.map(\.fireDate) == [date("2026-03-08T16:00:00Z"), date("2026-03-09T07:30:00Z")])
    }

    @Test func fallClockChangeAndMidnightUseCalendarDaysRatherThanTwentyFourHours() {
        let result = TaskReminderPlanner.plan(
            tasks: [task(due: "2026-11-02T07:30:00Z")], now: date("2026-10-30T00:00:00Z"),
            calendar: calendar("America/Los_Angeles"))
        #expect(result.map(\.fireDate) == [date("2026-10-31T16:00:00Z"), date("2026-11-02T07:30:00Z")])
        let midnight = TaskReminderPlanner.plan(
            tasks: [task(due: "2026-12-02T16:00:00Z")], now: date("2026-12-01T00:00:00Z"),
            calendar: calendar())
        #expect(midnight.map(\.fireDate) == [date("2026-12-02T01:00:00Z"), date("2026-12-02T16:00:00Z")])
    }

    @Test func taskAddedAfterNineStillReceivesItsFutureDeadlineReminder() {
        let result = TaskReminderPlanner.plan(tasks: [task(due: "2026-12-01T10:00:00Z")],
            now: date("2026-12-01T04:00:00Z"), calendar: calendar())
        #expect(result.map(\.fireDate) == [date("2026-12-01T10:00:00Z")])
    }

    @Test func digestCountsEarlyMorningDeadlinesAsOverdueAtFireTime() {
        let result = TaskReminderPlanner.plan(tasks: [
            task("早上到期", due: "2026-12-01T00:30:00Z"),
            task("九点到期", due: "2026-12-01T01:00:00Z"),
            task("今晚到期", due: "2026-12-01T10:00:00Z")
        ], now: date("2026-12-01T00:00:00Z"), calendar: calendar(),
            options: TaskReminderOptions(mode: .dailyDigest))
        #expect(result.first?.body.contains("逾期 2") == true)
        #expect(result.first?.body.contains("今天 1") == true)
    }

    @Test func capKeepsNearestRemindersInDeterministicOrder() {
        let tasks = (0..<80).map { index in
            TodoTask(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                     title: "任务 \(index)", createdAt: date("2026-11-01T00:00:00Z"), completedAt: nil,
                     dueAt: date("2026-12-03T10:00:00Z").addingTimeInterval(Double(index) * 86400))
        }
        let now = date("2026-12-01T00:00:00Z")
        let result = TaskReminderPlanner.plan(tasks: tasks, now: now, calendar: calendar(), limit: 1000)
        #expect(result.count == 60)
        #expect(result == TaskReminderPlanner.plan(tasks: tasks.reversed(), now: now, calendar: calendar()))
        #expect(result.map(\.fireDate) == result.map(\.fireDate).sorted())
        #expect(TaskReminderPlanner.plan(tasks: tasks, now: now, calendar: calendar(), limit: 0).isEmpty)
    }

    @Test func digestIncludesOnlyRelevantUnfinishedTasksAndSchedulesOneFutureOccurrence() {
        let result = TaskReminderPlanner.plan(tasks: [
            task("昨日逾期", due: "2026-11-30T10:00:00Z"),
            task("今日任务", due: "2026-12-01T10:00:00Z"),
            task("明日任务", due: "2026-12-02T10:00:00Z"),
            task("远期任务", due: "2026-12-04T10:00:00Z"),
            task("已完成", due: "2026-12-01T10:00:00Z", completed: true), task("无日期", due: nil)
        ], now: date("2026-12-01T00:00:00Z"), calendar: calendar(),
           options: TaskReminderOptions(mode: .dailyDigest))
        #expect(result.count == 1)
        #expect(result.first?.fireDate == date("2026-12-01T01:00:00Z"))
        #expect(result.first?.body.contains("逾期 1") == true)
        #expect(result.first?.body.contains("今天 1") == true)
        #expect(result.first?.body.contains("明天 1") == true)
        #expect(result.first?.body.contains("远期任务") == false)
        #expect(result.first?.body.contains("已完成") == false)
    }

    @Test func digestDoesNotRepeatAtOrAfterNineAndDoesNotScheduleEmptySummary() {
        let now = date("2026-12-01T01:00:00Z")
        let options = TaskReminderOptions(mode: .dailyDigest)
        let result = TaskReminderPlanner.plan(tasks: [task(due: "2026-12-02T10:00:00Z")],
                                            now: now, calendar: calendar(), options: options)
        #expect(result.first?.fireDate == date("2026-12-02T01:00:00Z"))
        #expect(TaskReminderPlanner.plan(tasks: [task(due: "2026-12-10T10:00:00Z")],
                                        now: now, calendar: calendar(), options: options).isEmpty)
    }
}
