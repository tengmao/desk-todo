import Foundation

public enum TaskDateGroup: String, CaseIterable, Identifiable {
    case overdue = "已逾期"
    case today = "今天"
    case nextSevenDays = "未来七天"
    case later = "更晚"
    case undated = "未定日期"

    public var id: Self { self }

    /// Keeps the store's due-date and manual order within each nonempty section.
    public static func sections(tasks: [TodoTask], now: Date = .now,
                                calendar: Calendar = .autoupdatingCurrent) -> [TaskDateSection] {
        let start = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        let afterSevenDays = calendar.date(byAdding: .day, value: 8, to: start)!
        let groups = Dictionary(grouping: tasks.filter { $0.completedAt == nil }) { task -> Self in
            guard let due = task.dueAt else { return .undated }
            if due <= now { return .overdue }
            if due < tomorrow { return .today }
            if due < afterSevenDays { return .nextSevenDays }
            return .later
        }
        return allCases.compactMap { group in
            guard let tasks = groups[group], !tasks.isEmpty else { return nil }
            return TaskDateSection(group: group, tasks: tasks)
        }
    }
}

public struct TaskDateSection: Identifiable {
    public let group: TaskDateGroup
    public let tasks: [TodoTask]
    public var id: TaskDateGroup { group }
}
