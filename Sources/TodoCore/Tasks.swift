import Foundation

public enum RecurrenceRule: String, Codable, CaseIterable, Equatable, Sendable {
    case daily
    case weekly
    case monthly

    public var label: String {
        switch self {
        case .daily: return "每天"
        case .weekly: return "每周"
        case .monthly: return "每月"
        }
    }

    public func nextDate(after base: Date, relativeTo now: Date = .now, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let component: Calendar.Component
        switch self {
        case .daily: component = .day
        case .weekly: component = .weekOfYear
        case .monthly: component = .month
        }
        var candidate = calendar.date(byAdding: component, value: 1, to: base) ?? base.addingTimeInterval(86_400)
        var guardSteps = 0
        while candidate <= now && guardSteps < 500 {
            candidate = calendar.date(byAdding: component, value: 1, to: candidate) ?? candidate.addingTimeInterval(86_400)
            guardSteps += 1
        }
        return candidate
    }
}

public struct TodoTask: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let createdAt: Date
    public let completedAt: Date?
    public let dueAt: Date?
    public let notes: String?
    public let recurrence: RecurrenceRule?

    public init(id: UUID, title: String, createdAt: Date, completedAt: Date?, dueAt: Date?,
                notes: String? = nil, recurrence: RecurrenceRule? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.dueAt = dueAt
        self.notes = notes
        self.recurrence = recurrence
    }

    public var copyText: String {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return title
        }
        return title + "\n" + trimmed
    }
}

public struct Completion: Equatable {
    public let taskID: UUID
    public let date: Date
}

public struct TrashedTask: Identifiable, Equatable {
    public var id: UUID { task.id }
    public let task: TodoTask
    public let deletedAt: Date

    public init(task: TodoTask, deletedAt: Date) {
        self.task = task
        self.deletedAt = deletedAt
    }
}

public struct TaskActivity {
    public struct Entry: Identifiable {
        public var id: UUID { task.id }
        public let task: TodoTask
        public let date: Date
    }

    public let created: [Entry]
    public let completed: [Entry]
}

public struct TaskSnapshot: Equatable {
    public let pending: [TodoTask]
    public let completed: [TodoTask]
    public let completions: [Completion]
    public let trash: [TrashedTask]

    public init(pending: [TodoTask], completed: [TodoTask], completions: [Completion], trash: [TrashedTask] = []) {
        self.pending = pending
        self.completed = completed
        self.completions = completions
        self.trash = trash
    }

    public static let empty = TaskSnapshot(pending: [], completed: [], completions: [])

    public func activity(in interval: DateInterval) -> TaskActivity {
        let tasks = pending + completed
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let created = tasks
            .filter { interval.start <= $0.createdAt && $0.createdAt < interval.end }
            .map { TaskActivity.Entry(task: $0, date: $0.createdAt) }
            .sorted { $0.date > $1.date }

        var seen = Set<UUID>()
        let finished = completions.compactMap { event -> TaskActivity.Entry? in
            guard interval.start <= event.date, event.date < interval.end,
                  let task = byID[event.taskID], seen.insert(task.id).inserted else { return nil }
            return TaskActivity.Entry(task: task, date: event.date)
        }
        return TaskActivity(created: created, completed: finished)
    }
}

public struct ReportingCalendar {
    public enum Period {
        case day, week, month

        var component: Calendar.Component {
            switch self {
            case .day: return .day
            case .week: return .weekOfYear
            case .month: return .month
            }
        }
    }

    public let calendar: Calendar

    public init(timeZone: TimeZone = .autoupdatingCurrent) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        self.calendar = calendar
    }

    public func interval(_ period: Period, containing date: Date) -> DateInterval {
        calendar.dateInterval(of: period.component, for: date)!
    }

    public func step(_ period: Period, from date: Date, by amount: Int) -> Date {
        let start = interval(period, containing: date).start
        return calendar.date(byAdding: period.component, value: amount, to: start)!
    }

    public func lastCompletedWeek(containing date: Date) -> DateInterval {
        interval(.week, containing: step(.week, from: date, by: -1))
    }
}
