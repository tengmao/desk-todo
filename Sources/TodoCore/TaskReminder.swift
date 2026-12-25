import Foundation

public enum TaskReminderMode: String, CaseIterable {
    case individual, dailyDigest
}

public struct TaskReminderOptions: Equatable {
    public var mode: TaskReminderMode
    public var remindPreviousDay: Bool
    public var remindOnDueDay: Bool

    public init(mode: TaskReminderMode = .individual, remindPreviousDay: Bool = true,
                remindOnDueDay: Bool = true) {
        self.mode = mode
        self.remindPreviousDay = remindPreviousDay
        self.remindOnDueDay = remindOnDueDay
    }
}

public struct TaskReminder: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let taskIDs: [UUID]
}

public enum TaskReminderPlanner {
    public static let identifierPrefix = "desktodo.reminder."

    public static func taskSignatures(for tasks: [TodoTask]) -> [String: String] {
        tasks.reduce(into: [:]) { signatures, task in
            guard task.completedAt == nil, let due = task.dueAt else { return }
            signatures[task.id.uuidString] = "\(due.timeIntervalSince1970)\n\(task.title)"
        }
    }

    public static func plan(tasks: [TodoTask], now: Date, calendar: Calendar,
                            options: TaskReminderOptions = .init(), limit: Int = 60) -> [TaskReminder] {
        let capacity = min(60, max(0, limit))
        guard capacity > 0 else { return [] }
        let pending = tasks.filter { $0.completedAt == nil && $0.dueAt != nil }.sorted {
            if $0.dueAt != $1.dueAt { return $0.dueAt! < $1.dueAt! }
            return $0.id.uuidString < $1.id.uuidString
        }
        if options.mode == .dailyDigest {
            return digest(tasks: pending, now: now, calendar: calendar)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M月d日 HH:mm"
        var reminders: [TaskReminder] = []
        for task in pending {
            guard let due = task.dueAt, due > now else { continue }
            let body = "\(shortTitle(task.title)) · \(formatter.string(from: due)) 到期"
            let prefix = identifierPrefix + task.id.uuidString.lowercased()
            if options.remindPreviousDay,
               let yesterday = calendar.date(byAdding: .day, value: -1, to: due),
               let fire = nineAM(on: yesterday, calendar: calendar), fire > now {
                reminders.append(TaskReminder(id: prefix + ".previous", title: "明天到期",
                                              body: body, fireDate: fire, taskIDs: [task.id]))
            }
            if options.remindOnDueDay {
                reminders.append(TaskReminder(id: prefix + ".due", title: "任务到期",
                                              body: body, fireDate: due, taskIDs: [task.id]))
            }
        }
        return Array(reminders.sorted {
            $0.fireDate == $1.fireDate ? $0.id < $1.id : $0.fireDate < $1.fireDate
        }.prefix(capacity))
    }

    private static func nineAM(on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
    }

    private static func shortTitle(_ title: String) -> String {
        String(title.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(100))
    }

    private static func digest(tasks: [TodoTask], now: Date, calendar: Calendar) -> [TaskReminder] {
        guard var fire = nineAM(on: now, calendar: calendar) else { return [] }
        if fire <= now {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  let next = nineAM(on: tomorrow, calendar: calendar) else { return [] }
            fire = next
        }
        let today = calendar.startOfDay(for: fire)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
              let end = calendar.date(byAdding: .day, value: 2, to: today) else { return [] }
        let relevant = tasks.filter { $0.dueAt! < end }
        guard !relevant.isEmpty else { return [] }
        let overdue = relevant.filter { $0.dueAt! <= fire }.count
        let dueToday = relevant.filter { fire < $0.dueAt! && $0.dueAt! < tomorrow }.count
        let dueTomorrow = relevant.count - overdue - dueToday
        let counts = "逾期 \(overdue) · 今天 \(dueToday) · 明天 \(dueTomorrow)"
        let details = relevant.prefix(3).map { shortTitle($0.title) }.joined(separator: "；")
        let remainder = relevant.count > 3 ? " 等 \(relevant.count) 项" : ""
        // One non-repeating snapshot only: the running app replenishes the next morning.
        let id = identifierPrefix + "digest.\(Int(fire.timeIntervalSince1970))"
        return [TaskReminder(id: id, title: "待办每日汇总", body: counts + "\n" + details + remainder,
                             fireDate: fire, taskIDs: relevant.map(\.id))]
    }
}
