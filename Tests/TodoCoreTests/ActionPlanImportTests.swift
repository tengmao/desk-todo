import Foundation
import Testing
import TodoCore

struct ActionPlanImportTests {
    let zone = TimeZone(secondsFromGMT: 8 * 3600)!

    @Test func parsesCopiedEmailTableWithoutImportingBackgroundOrChangingYears() throws {
        let text = """
        Hi Team,
        Please review the discussion points below.
        • Update the search strategy when possible.
        Action plan:
        System\tAction\tOwner\tDue
        CRM\t"Update the test dataset, add 100 queries
        each for Web and API."\tAlice Chen\t12/1/2026
        Docs\tReview the test datasets\tBob Li\tTBD
        Docs\tConfirm the timeline for E2E testing\tCarol Zhao\t12/2/2025

        Please feel free to reach out with questions.
        Thanks!
        """

        let rows = try #require(ActionPlanParser.parse(text, in: zone))
        #expect(rows.map(\.task.title) == ["Update the test dataset, add 100 queries each for Web and API.",
                                         "Review the test datasets", "Confirm the timeline for E2E testing"])
        #expect(rows.map(\.system) == ["CRM", "Docs", "Docs"])
        #expect(rows.map(\.owner) == ["Alice Chen", "Bob Li", "Carol Zhao"])
        #expect(rows.map(\.sourceDue) == ["12/1/2026", "TBD", "12/2/2025"])
        #expect(rows.map(\.task.dueAt) == [date("2026-12-01T15:59:00Z"), nil, date("2025-12-02T15:59:00Z")])
    }

    @Test func mapsColumnsByHeaderAndKeepsBlankDueDates() throws {
        let text = """
        | Due Date | Assignee | Action item |
        | --- | --- | --- |
        | 12/31/2026 | Alex | Deliver report |
        | | Sam | Review the report |
        | 02/30/2026 | Alex | Verify calendar |
        """
        let rows = try #require(ActionPlanParser.parse(text, in: zone))
        #expect(rows.map(\.owner) == ["Alex", "Sam", "Alex"])
        #expect(rows.map(\.task.dueAt) == [date("2026-12-31T15:59:00Z"), nil, nil])
        #expect(rows.last?.sourceDue == "02/30/2026")
    }

    @Test func parsesCellsCopiedAsSeparateLines() throws {
        let text = """
        Action plan:
        System
        Action
        Owner
        Due
        CRM
        Improve retrieval and rerun accuracy tests.
        Deliver an updated report on staging data.
        Alice Chen
        12/3/2026
        Docs
        Break down test results by language.
        Bob Li
        TBD
        Thanks,
        """
        let rows = try #require(ActionPlanParser.parse(text, in: zone))
        #expect(rows.map(\.task.title) == ["Improve retrieval and rerun accuracy tests. Deliver an updated report on staging data.",
                                         "Break down test results by language."])
        #expect(rows.map(\.task.dueAt) == [date("2026-12-03T15:59:00Z"), nil])
        #expect(rows.map(\.owner) == ["Alice Chen", "Bob Li"])
    }

    @Test func leavesPlainNotesForOrdinarySmartParsing() {
        #expect(ActionPlanParser.parse("明天提交报告；今天回复邮件", in: zone) == nil)
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
