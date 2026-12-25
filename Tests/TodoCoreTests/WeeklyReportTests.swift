import Foundation
import Testing
import TodoCore

struct WeeklyReportTests {
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func fixture(_ changes: [String: Any] = [:]) throws -> Data {
        var json: [String: Any] = [
            "version": 1, "weekStart": "2026-11-30",
            "generatedAt": "2026-12-04T10:00:00Z", "coverageEnd": "2026-12-04T10:00:00+00:00",
            "overview": "发布了周报", "accomplishments": [["project": "ToDo", "title": "周报展示",
                "detail": "支持中文内容", "sources": ["codex://threads/123e4567-e89b-12d3-a456-426614174000"]]],
            "inProgress": [["project": "服务", "title": "部署验证", "detail": "待验证", "sources": []]],
            "nextWeek": [["project": "ToDo", "title": "继续改进", "detail": "检查反馈", "sources": []]],
            "limitations": ["部分聊天未能读取"]
        ]
        json.merge(changes) { _, new in new }
        return try JSONSerialization.data(withJSONObject: json)
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("weekly-tests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @Test func reportGroupsStatusesUnderEachCodexProject() throws {
        let data = try fixture([
            "accomplishments": [
                ["project": "alpha-service", "title": "评测", "detail": "已测", "sources": []],
                ["project": "doc-parser", "title": "修图", "detail": "已修", "sources": []]
            ],
            "inProgress": [["project": "doc-parser", "title": "验收", "detail": "待验", "sources": []]],
            "nextWeek": [["project": "alpha-service", "title": "回归", "detail": "下周", "sources": []]]
        ])
        let report = try JSONDecoder().decode(WeeklyReport.self, from: data)
        let groups = report.projectSections
        #expect(groups.map(\.name) == ["alpha-service", "doc-parser"])
        #expect(groups[0].accomplishments.map(\.title) == ["评测"])
        #expect(groups[0].inProgress.isEmpty)
        #expect(groups[0].nextWeek.map(\.title) == ["回归"])
        #expect(groups[1].accomplishments.map(\.title) == ["修图"])
        #expect(groups[1].inProgress.map(\.title) == ["验收"])
    }

    @Test func weekKeysUseShanghaiMondayAcrossYearBoundary() {
        #expect(WeeklyReportStore.weekStartKey(for: date("2026-11-29T15:59:59Z")) == "2026-11-23")
        #expect(WeeklyReportStore.weekStartKey(for: date("2026-11-29T16:00:00Z")) == "2026-11-30")
        #expect(WeeklyReportStore.weekStartKey(for: date("2027-01-01T00:00:00Z")) == "2026-12-28")
        #expect(WeeklyReportStore.weekStartKey(for: date("2027-01-03T16:00:00Z")) == "2027-01-04")
    }

    @Test func weeklySummaryDefaultsToTheLastCompletedBeijingWeek() {
        let calendar = ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)
        for now in ["2026-12-06T15:59:59Z", "2026-12-06T16:00:00Z", "2026-12-08T09:00:00Z"] {
            let expected = now == "2026-12-06T15:59:59Z" ? "2026-11-23" : "2026-11-30"
            let week = calendar.lastCompletedWeek(containing: date(now))
            #expect(WeeklyReportStore.weekStartKey(forDisplayedWeek: week) == expected)
        }
        #expect(WeeklyReportStore.weekStartKey(forDisplayedWeek:
            calendar.lastCompletedWeek(containing: date("2027-01-03T16:00:00Z"))) == "2026-12-28")
    }

    @Test func displayedWeekLoadsTheMatchingMondayInEasternAndWesternTimeZones() throws {
        try withDirectory { directory in
            for key in ["2026-11-23", "2026-11-30", "2026-03-02", "2026-03-09", "2026-10-26", "2026-11-02"] {
                try fixture(["weekStart": key, "overview": key, "generatedAt": key + "T10:00:00Z",
                             "coverageEnd": key + "T10:00:00Z"])
                    .write(to: directory.appendingPathComponent(key + ".json"))
            }
            let store = WeeklyReportStore(directory: directory)
            for zone in ["Asia/Tokyo", "Pacific/Auckland", "America/Los_Angeles"] {
                let calendar = ReportingCalendar(timeZone: TimeZone(identifier: zone)!)
                let current = calendar.interval(.week, containing: date("2026-12-02T12:00:00Z"))
                let previous = calendar.interval(.week, containing: calendar.step(.week, from: current.start, by: -1))
                #expect(WeeklyReportStore.weekStartKey(forDisplayedWeek: current) == "2026-11-30")
                #expect(try store.report(forDisplayedWeek: current)?.overview == "2026-11-30")
                #expect(try store.report(forDisplayedWeek: previous)?.overview == "2026-11-23")

                // The displayed week can span 167 or 169 hours during Los Angeles DST changes.
                for (selected, monday, followingMonday) in [
                    ("2026-03-04T12:00:00Z", "2026-03-02", "2026-03-09"),
                    ("2026-10-28T12:00:00Z", "2026-10-26", "2026-11-02")
                ] {
                    let week = calendar.interval(.week, containing: date(selected))
                    let following = calendar.interval(.week, containing: calendar.step(.week, from: week.start, by: 1))
                    #expect(try store.report(forDisplayedWeek: week)?.overview == monday)
                    #expect(try store.report(forDisplayedWeek: following)?.overview == followingMonday)
                }
            }
        }
    }

    @Test func missingReportReturnsNilThenNewFileIsLoaded() throws {
        try withDirectory { directory in
            let store = WeeklyReportStore(directory: directory)
            #expect(try store.report(for: date("2026-12-04T10:00:00Z")) == nil)
            try fixture(["futureField": true]).write(to: directory.appendingPathComponent("2026-11-30.json"))
            let report = try #require(try store.report(for: date("2026-12-04T10:00:00Z")))
            #expect(report.overview == "发布了周报")
            #expect(report.todoCounts == nil)
            #expect(report.generatedAt == date("2026-12-04T10:00:00Z"))
        }
    }

    @Test func rejectsCorruptUnsupportedOrWrongWeekReports() throws {
        try withDirectory { directory in
            let store = WeeklyReportStore(directory: directory)
            let file = directory.appendingPathComponent("2026-11-30.json")
            for data in [Data(), Data("{".utf8), try fixture(["version": 2]),
                         try fixture(["weekStart": "2026-11-23"]),
                         try fixture(["weekStart": "2026-11-31"]),
                         try fixture(["weekStart": "2026-12-01"])] {
                try data.write(to: file)
                #expect(throws: Error.self) { try store.report(for: date("2026-12-04T10:00:00Z")) }
            }
            try fixture(["weekStart": "2026-11-23", "generatedAt": "2026-11-27T10:00:00Z",
                         "coverageEnd": "2026-11-27T10:00:00Z"]).write(to: file)
            #expect(throws: WeeklyReportError.mismatchedWeek(expected: "2026-11-30", actual: "2026-11-23")) {
                try store.report(for: date("2026-12-04T10:00:00Z"))
            }
        }
    }

    @Test func rejectsInvalidDatesAndAcceptsFractionalISO8601() throws {
        try withDirectory { directory in
            let store = WeeklyReportStore(directory: directory)
            let file = directory.appendingPathComponent("2026-11-30.json")
            for value in ["yesterday", "2026-12-04", "2026-02-30T10:00:00Z", "2026-12-04T25:00:00Z",
                          "2026-12-04T18:00:00+08:99", "2026-12-04T10:00:00"] {
                try fixture(["coverageEnd": value]).write(to: file)
                #expect(throws: Error.self) { try store.report(for: date("2026-12-04T10:00:00Z")) }
            }
            try fixture(["generatedAt": "2026-12-04T18:00:00.123+08:00"]).write(to: file)
            let report = try #require(try store.report(for: date("2026-12-04T10:00:00Z")))
            #expect(abs(report.generatedAt.timeIntervalSince(date("2026-12-04T10:00:00Z")) - 0.123) < 0.001)
        }
    }

    @Test func rejectsOversizedFile() throws {
        try withDirectory { directory in
            try Data(repeating: 32, count: 1_048_577).write(to: directory.appendingPathComponent("2026-11-30.json"))
            #expect(throws: WeeklyReportError.fileTooLarge) {
                try WeeklyReportStore(directory: directory).report(for: date("2026-12-04T10:00:00Z"))
            }
        }
    }

    @Test func rejectsCoverageOutsideTheWeekOrAfterGeneration() throws {
        try withDirectory { directory in
            let store = WeeklyReportStore(directory: directory)
            let file = directory.appendingPathComponent("2026-11-30.json")
            for value in ["2026-11-29T15:59:59Z", "2026-12-06T16:00:01Z", "2026-12-04T10:00:01Z"] {
                try fixture(["coverageEnd": value]).write(to: file)
                #expect(throws: Error.self) { try store.report(for: date("2026-12-04T10:00:00Z")) }
            }
            try fixture(["coverageEnd": "2026-12-06T16:00:00Z", "generatedAt": "2026-12-07T10:00:00Z"]).write(to: file)
            #expect(try store.report(for: date("2026-12-04T10:00:00Z")) != nil)
        }
    }

    @Test func rejectsNegativeCountsOrMoreOverdueThanPending() throws {
        try withDirectory { directory in
            let store = WeeklyReportStore(directory: directory)
            let file = directory.appendingPathComponent("2026-11-30.json")
            for counts in [["created": -1, "completed": 0, "pending": 2, "overdue": 1],
                           ["created": 1, "completed": 0, "pending": 2, "overdue": 3]] {
                try fixture(["todoCounts": counts]).write(to: file)
                #expect(throws: Error.self) { try store.report(for: date("2026-12-04T10:00:00Z")) }
            }
        }
    }

    @Test func reencodingPreservesReportDatesAndContents() throws {
        let report = try JSONDecoder().decode(WeeklyReport.self, from: fixture())
        let copy = try JSONDecoder().decode(WeeklyReport.self, from: JSONEncoder().encode(report))
        #expect(copy == report)
    }

    @Test func copiedReportPreservesEverySectionCountsSourcesAndLimitations() throws {
        try withDirectory { directory in
            try fixture(["todoCounts": ["created": 4, "completed": 3, "pending": 2, "overdue": 1]])
                .write(to: directory.appendingPathComponent("2026-11-30.json"))
            let report = try #require(try WeeklyReportStore(directory: directory).report(for: date("2026-12-04T10:00:00Z")))
            #expect(report.todoCounts?.completed == 3)
            for value in ["2026-11-30", "发布了周报", "ToDo", "周报展示", "支持中文内容", "部署验证", "待验证",
                          "继续改进", "检查反馈", "部分聊天未能读取", "codex://threads/123e4567-e89b-12d3-a456-426614174000"] {
                #expect(report.plainText.contains(value))
            }
            #expect(report.plainText.contains("新建 4"))
            #expect(report.plainText.contains("逾期 1"))
        }
    }

    @Test func clickableSourcesRejectExecutableSchemesAndInvalidThreadURLs() {
        #expect(WeeklyReportItem.sourceURL("codex://threads/123e4567-e89b-12d3-a456-426614174000") != nil)
        #expect(WeeklyReportItem.sourceURL("conversation://123e4567-e89b-12d3-a456-426614174000") != nil)
        #expect(WeeklyReportItem.sourceURL("https://example.com/report") != nil)
        #expect(WeeklyReportItem.sourceURL("git://desk-todo/4b81b16") == nil)
        #expect(WeeklyReportItem.displaySource("git://desk-todo/4b81b16") == "Git · desk-todo@4b81b16")
        #expect(WeeklyReportItem.sourceURL("http://example.com/report") == nil)
        for value in ["file:///tmp/run.sh", "javascript:alert(1)", "codex://run/command", "codex://threads/not-a-uuid",
                      "codex://threads/123e4567-e89b-12d3-a456-426614174000?exec=bad",
                      "conversation://not-a-uuid", "conversation://123e4567-e89b-12d3-a456-426614174000?run=1",
                      "https://user:pass@example.com"] {
            #expect(WeeklyReportItem.sourceURL(value) == nil)
        }
    }

    @Test func weeklyFocusDecodesFormatsPlainTextAndRejectsInvalidDueAt() throws {
        let data = try fixture([
            "weeklyFocus": [
                ["project": "web-app", "title": "完成前端界面验收",
                 "detail": "确认生产构建与版本界面差异。",
                 "dueAt": "2026-12-09T18:00:00+08:00",
                 "sources": ["git://web-app/a1d8817"]],
                ["project": "ToDo 任务", "title": "清理逾期任务",
                 "detail": "逐项核对。", "sources": []]
            ]
        ])
        let report = try JSONDecoder().decode(WeeklyReport.self, from: data)
        #expect(report.weeklyFocus.count == 2)
        #expect(report.weeklyFocus[0].taskTitle == "[web-app] 完成前端界面验收")
        #expect(report.weeklyFocus[0].dueAt != nil)
        #expect(report.weeklyFocus[0].taskNotes(weekStart: "2026-11-30").contains("确认生产构建与版本界面差异。"))
        #expect(report.weeklyFocus[1].taskTitle == "清理逾期任务")
        #expect(report.plainText.contains("本周工作重点建议"))
        #expect(report.plainText.contains("[web-app] 完成前端界面验收"))

        let badDue = try fixture([
            "weeklyFocus": [["project": "web-app", "title": "bad", "detail": "d", "dueAt": "2026-12-09", "sources": []]]
        ])
        #expect(throws: Error.self) { try JSONDecoder().decode(WeeklyReport.self, from: badDue) }

        let taskOnlyTitle = TodoTask(id: UUID(), title: "修复检索排序", createdAt: .now, completedAt: nil, dueAt: nil)
        #expect(taskOnlyTitle.copyText == "修复检索排序")
        let taskWithNotes = TodoTask(id: UUID(), title: "修复检索排序", createdAt: .now, completedAt: nil, dueAt: nil,
                                     notes: "  检查 BM25 权重  ")
        #expect(taskWithNotes.copyText == "修复检索排序\n检查 BM25 权重")
    }
}
