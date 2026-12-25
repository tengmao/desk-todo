import Foundation
import Testing
import TodoCore

struct BatchImportTests {
    @Test func pastedListsPreserveTitlesAndCheckboxStates() {
        let input = "普通任务\r\n- [ ] 待办项\n* [X] 已勾选\n1. 第一项\n2、第二项\n• 另一项\n- [ ]   \n\n2026.12 计划"
        let tasks = ImportedTask.parse(input)
        #expect(tasks.map(\.title) == ["普通任务", "待办项", "已勾选", "第一项", "第二项", "另一项", "2026.12 计划"])
        #expect(tasks.map(\.isCompleted) == [false, false, true, false, false, false, false])
    }

    @Test func importingAppendsPendingTasksAndRecordsCompletedHistory() throws {
        let store = try TodoStore()
        try store.add("已有任务")
        let importedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let imported = ImportedTask.parse("新增第一条\n- [x] 已经做好\n新增第二条")
        try store.importTasks(imported, at: importedAt)

        let snapshot = try store.snapshot()
        #expect(snapshot.pending.map(\.title) == ["已有任务", "新增第一条", "新增第二条"])
        #expect(snapshot.pending.last?.createdAt == importedAt)
        #expect(snapshot.completed.map(\.title) == ["已经做好"])
        #expect(snapshot.completed.first?.createdAt == importedAt)
        #expect(snapshot.completed.first?.completedAt == importedAt)
        #expect(snapshot.completions.map(\.date) == [importedAt])
        #expect(snapshot.completions.first?.taskID == snapshot.completed.first?.id)
    }

    @Test func editingAnImportedCompletedTaskPreservesItsHistory() throws {
        let store = try TodoStore()
        let importedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try store.importTasks(ImportedTask.parse("- [x] 旧标题"), at: importedAt)
        let id = try #require(store.snapshot().completed.first?.id)
        try store.rename(id, to: "新标题")

        let snapshot = try store.snapshot()
        #expect(snapshot.completed.first?.title == "新标题")
        #expect(snapshot.completed.first?.createdAt == importedAt)
        #expect(snapshot.completed.first?.completedAt == importedAt)
        let interval = DateInterval(start: importedAt, duration: 60)
        #expect(snapshot.activity(in: interval).completed.first?.task.title == "新标题")
    }

}
