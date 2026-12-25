import Foundation
import Testing
import TodoCore

struct SmartImportTests {
    private let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    private let reference = ISO8601DateFormatter().date(from: "2026-11-30T01:00:00Z")!

    @Test func extractsActionItemsAndRelativeDeadlinesFromNotes() {
        let notes = """
        会议纪要：
        昨天已经发了初稿。明天下午3点前给客户发报价，周五前整理测试报告；补一份验证清单。
        背景：客户已经确认需求。
        """
        let tasks = SmartTaskParser.parse(notes, relativeTo: reference, in: zone)
        #expect(tasks.map(\.title) == ["给客户发报价", "整理测试报告", "补一份验证清单"])
        #expect(tasks.map(\.dueAt) == [date("2026-12-01T07:00:00Z"), date("2026-12-04T15:59:00Z"), nil])
    }

    @Test func attachesExplicitDeadlinesAndLeavesDocumentDatesUnassigned() {
        let notes = """
        - 整理12月5日会议纪要
        - 提交验收文档，截止 2026-12-06 18:30
        - 下周一前确认测试环境
        - 晚上八点前回复邮件
        """
        let tasks = SmartTaskParser.parse(notes, relativeTo: reference, in: zone)
        #expect(tasks.map(\.title) == ["整理12月5日会议纪要", "提交验收文档", "确认测试环境", "回复邮件"])
        #expect(tasks.map(\.dueAt) == [nil, date("2026-12-06T10:30:00Z"), date("2026-12-07T15:59:00Z"),
                                       date("2026-11-30T12:00:00Z")])
    }

    @Test func doesNotInventDeadlineFromAnInvalidDateOrAnUnrelatedTime() {
        let input = "请提交审阅稿，截止2月30日。检查接口耗时 10:30 和 10:45 的日志。"
        let tasks = SmartTaskParser.parse(input, relativeTo: reference, in: zone)
        #expect(tasks.count == 2)
        #expect(tasks.allSatisfy { $0.dueAt == nil })
    }

    @Test func handlesCommonShorthandAndKeepsDatesInTaskSubjects() {
        let tasks = SmartTaskParser.parse(
            "明晚八点前交方案；12月5日的材料要审阅；把发票发给王姐，12/5",
            relativeTo: reference, in: zone
        )
        #expect(tasks.map(\.title) == ["交方案", "12月5日的材料要审阅", "把发票发给王姐"])
        #expect(tasks.map(\.dueAt) == [date("2026-12-01T12:00:00Z"), nil, date("2026-12-05T15:59:00Z")])
    }

    @Test func savesPreviewEditsAndDueDatesInOneBatch() throws {
        let tasks = SmartTaskParser.parse("明天下午3点前发报告", relativeTo: reference, in: zone)
        let task = try #require(tasks.first)
        let store = try TodoStore()
        try store.importTasks([ImportedTask(title: "发最终报告", dueAt: task.dueAt)], at: reference)
        let saved = try #require(store.snapshot().pending.first)
        #expect(saved.title == "发最终报告")
        #expect(saved.dueAt == date("2026-12-01T07:00:00Z"))
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
