import Foundation

public struct WeeklyReportItem: Codable, Equatable {
    public let project: String
    public let title: String
    public let detail: String
    public let sources: [String]

    /// Only reviewed link schemes become clickable. Other references remain plain text.
    public static func sourceURL(_ source: String) -> URL? {
        guard !source.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              let parts = URLComponents(string: source), parts.user == nil, parts.password == nil else { return nil }
        if parts.scheme == "https", let host = parts.host, !host.isEmpty { return parts.url }
        guard parts.port == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let uuid = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
        if parts.scheme == "codex", parts.host == "threads",
           source.range(of: "^codex://threads/\(uuid)$", options: .regularExpression) != nil {
            return parts.url
        }
        if parts.scheme == "conversation",
           source.range(of: "^conversation://\(uuid)$", options: .regularExpression) != nil {
            return parts.url
        }
        return nil
    }

    public static func displaySource(_ source: String) -> String {
        if source.range(of: #"^git://[A-Za-z0-9._-]+/[0-9a-fA-F]{7,40}$"#, options: .regularExpression) != nil {
            let trimmed = String(source.dropFirst("git://".count))
            return "Git · " + trimmed.replacingOccurrences(of: "/", with: "@")
        }
        return source
    }
}

public struct WeeklyReportTodoCounts: Codable, Equatable {
    public let created: Int
    public let completed: Int
    public let pending: Int
    public let overdue: Int

    public var summary: String { "新建 \(created) · 完成 \(completed) · 待办 \(pending) · 逾期 \(overdue)" }
}

public struct WeeklyProjectSection: Identifiable {
    public let name: String
    public let accomplishments: [WeeklyReportItem]
    public let inProgress: [WeeklyReportItem]
    public let nextWeek: [WeeklyReportItem]
    public var id: String { name }
}

public struct WeeklyFocusItem: Codable, Equatable, Identifiable {
    public let project: String
    public let title: String
    public let detail: String
    public let dueAt: Date?
    public let sources: [String]

    public var id: String { "\(project)::\(title)" }

    public var taskTitle: String {
        let trimmedProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedProject.isEmpty || trimmedProject == "ToDo 任务" {
            return trimmedTitle
        }
        return "[\(trimmedProject)] \(trimmedTitle)"
    }

    public func taskNotes(weekStart: String) -> String {
        let body = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = "来源：\(weekStart) 周报重点建议"
        return body.isEmpty ? tag : "\(body)\n\(tag)"
    }

    public func dedupKey(weekStart: String) -> String {
        "weeklyFocus:\(weekStart):\(project):\(title)"
    }

    private enum CodingKeys: String, CodingKey {
        case project, title, detail, dueAt, sources
    }

    public init(project: String, title: String, detail: String, dueAt: Date? = nil, sources: [String] = []) {
        self.project = project
        self.title = title
        self.detail = detail
        self.dueAt = dueAt
        self.sources = sources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decode(String.self, forKey: .project)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decode(String.self, forKey: .detail)
        sources = try container.decode([String].self, forKey: .sources)
        if let rawDue = try container.decodeIfPresent(String.self, forKey: .dueAt) {
            guard let parsed = WeeklyReportDates.timestamp(rawDue) else {
                throw WeeklyReportError.invalidDate("weeklyFocus.dueAt")
            }
            dueAt = parsed
        } else {
            dueAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(project, forKey: .project)
        try container.encode(title, forKey: .title)
        try container.encode(detail, forKey: .detail)
        if let dueAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: dueAt), forKey: .dueAt)
        }
        try container.encode(sources, forKey: .sources)
    }
}

public struct WeeklyReport: Codable, Equatable {
    public let version: Int
    public let weekStart: String
    public let generatedAt: Date
    public let coverageEnd: Date
    public let overview: String
    public let weeklyFocus: [WeeklyFocusItem]
    public let accomplishments: [WeeklyReportItem]
    public let inProgress: [WeeklyReportItem]
    public let nextWeek: [WeeklyReportItem]
    public let limitations: [String]
    public let todoCounts: WeeklyReportTodoCounts?

    private enum CodingKeys: String, CodingKey {
        case version, weekStart, generatedAt, coverageEnd, overview, weeklyFocus, accomplishments, inProgress, nextWeek, limitations, todoCounts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else { throw WeeklyReportError.unsupportedVersion(version) }
        weekStart = try container.decode(String.self, forKey: .weekStart)
        guard let start = WeeklyReportDates.day(weekStart), WeeklyReportDates.calendar.component(.weekday, from: start) == 2 else {
            throw WeeklyReportError.invalidDate("weekStart")
        }
        func timestamp(_ key: CodingKeys) throws -> Date {
            let value = try container.decode(String.self, forKey: key)
            guard let date = WeeklyReportDates.timestamp(value) else { throw WeeklyReportError.invalidDate(key.stringValue) }
            return date
        }
        generatedAt = try timestamp(.generatedAt)
        coverageEnd = try timestamp(.coverageEnd)
        let end = WeeklyReportDates.calendar.date(byAdding: .day, value: 7, to: start)!
        guard start <= coverageEnd, coverageEnd <= end, coverageEnd <= generatedAt else {
            throw WeeklyReportError.invalidCoverage
        }
        overview = try container.decode(String.self, forKey: .overview)
        weeklyFocus = try container.decodeIfPresent([WeeklyFocusItem].self, forKey: .weeklyFocus) ?? []
        accomplishments = try container.decode([WeeklyReportItem].self, forKey: .accomplishments)
        inProgress = try container.decode([WeeklyReportItem].self, forKey: .inProgress)
        nextWeek = try container.decode([WeeklyReportItem].self, forKey: .nextWeek)
        limitations = try container.decode([String].self, forKey: .limitations)
        todoCounts = try container.decodeIfPresent(WeeklyReportTodoCounts.self, forKey: .todoCounts)
        if let counts = todoCounts {
            guard ![counts.created, counts.completed, counts.pending, counts.overdue].contains(where: { $0 < 0 }),
                  counts.overdue <= counts.pending else { throw WeeklyReportError.invalidCounts }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(weekStart, forKey: .weekStart)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try container.encode(formatter.string(from: generatedAt), forKey: .generatedAt)
        try container.encode(formatter.string(from: coverageEnd), forKey: .coverageEnd)
        try container.encode(overview, forKey: .overview)
        if !weeklyFocus.isEmpty {
            try container.encode(weeklyFocus, forKey: .weeklyFocus)
        }
        try container.encode(accomplishments, forKey: .accomplishments)
        try container.encode(inProgress, forKey: .inProgress)
        try container.encode(nextWeek, forKey: .nextWeek)
        try container.encode(limitations, forKey: .limitations)
        try container.encodeIfPresent(todoCounts, forKey: .todoCounts)
    }

    public var generatedAtText: String { WeeklyReportDates.display(generatedAt) }
    public var coverageEndText: String { WeeklyReportDates.display(coverageEnd) }

    public var projectSections: [WeeklyProjectSection] {
        let items = accomplishments + inProgress + nextWeek
        var seen = Set<String>()
        let names = items.compactMap { item -> String? in
            seen.insert(item.project).inserted ? item.project : nil
        }
        return names.map { name in
            WeeklyProjectSection(name: name,
                                 accomplishments: accomplishments.filter { $0.project == name },
                                 inProgress: inProgress.filter { $0.project == name },
                                 nextWeek: nextWeek.filter { $0.project == name })
        }
    }

    public var plainText: String {
        var lines = ["工作周报 · \(weekStart) 当周", "生成：\(generatedAtText)（北京时间）",
                     "覆盖至：\(coverageEndText)（北京时间）", "", overview]
        if let counts = todoCounts { lines += ["", "ToDo：\(counts.summary)"] }
        if !weeklyFocus.isEmpty {
            lines += ["", "本周工作重点建议"]
            for item in weeklyFocus {
                lines += ["• \(item.taskTitle)", item.detail]
            }
        }
        for project in projectSections {
            lines += ["", "项目：\(project.name)"]
            for (title, items) in [("本周完成", project.accomplishments),
                                   ("进行中", project.inProgress), ("下周计划", project.nextWeek)] where !items.isEmpty {
                lines.append(title)
                for item in items {
                    lines += ["• \(item.title)", item.detail]
                    lines += item.sources.enumerated().map { "  来源 \($0.offset + 1)：\($0.element)" }
                }
            }
        }
        lines += ["", "来源与可用性"]
        lines += limitations.isEmpty ? ["未记录来源限制"] : limitations.map { "• \($0)" }
        return lines.joined(separator: "\n")
    }
}

public enum WeeklyReportError: Error, Equatable, LocalizedError {
    case fileTooLarge
    case unsupportedVersion(Int)
    case invalidDate(String)
    case mismatchedWeek(expected: String, actual: String)
    case invalidCounts
    case invalidCoverage

    public var errorDescription: String? {
        switch self {
        case .fileTooLarge: return "周报文件超过 1 MB，请重新生成。"
        case .unsupportedVersion(let version): return "暂不支持周报格式版本 \(version)。"
        case .invalidDate(let field): return "周报日期格式无效（\(field)）。"
        case .mismatchedWeek: return "周报内容与所选周不符，请检查文件。"
        case .invalidCounts: return "周报任务数量无效，逾期数不能超过待办数。"
        case .invalidCoverage: return "周报覆盖时间必须在所选周内，且不能晚于生成时间。"
        }
    }
}

public struct WeeklyReportStore {
    public let directory: URL
    private static let maximumBytes = 1_048_576

    public init(directory: URL = WeeklyReportStore.defaultDirectory) { self.directory = directory }

    public static var defaultDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["DESK_TODO_WEEKLY_REPORTS"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let path = Bundle.main.infoDictionary?["DeskTodoWeeklyReportsDirectory"] as? String, !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DeskTodo/WeeklyReports", isDirectory: true)
    }

    /// File names always use the Monday in Beijing time, including on Macs in other time zones.
    public static func weekStartKey(for date: Date) -> String {
        let calendar = WeeklyReportDates.calendar
        let offset = (calendar.component(.weekday, from: date) + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: date))!
        return WeeklyReportDates.dayFormatter().string(from: monday)
    }

    /// Match the local Monday label of a displayed week, rather than interpreting its
    /// midnight in Shanghai (which can still be Sunday). The midpoint stays in the
    /// same named week across time zones and daylight-saving transitions.
    public static func weekStartKey(forDisplayedWeek interval: DateInterval) -> String {
        weekStartKey(for: interval.start.addingTimeInterval(interval.duration / 2))
    }

    public func report(forDisplayedWeek interval: DateInterval) throws -> WeeklyReport? {
        try readReport(key: Self.weekStartKey(forDisplayedWeek: interval))
    }

    public func report(for date: Date) throws -> WeeklyReport? {
        try readReport(key: Self.weekStartKey(for: date))
    }

    private func readReport(key: String) throws -> WeeklyReport? {
        let url = directory.appendingPathComponent(key + ".json")
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        defer { try? handle.close() }
        // Bound the actual read too, so replacing/growing a file cannot bypass a size preflight.
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw WeeklyReportError.fileTooLarge }
        let report = try JSONDecoder().decode(WeeklyReport.self, from: data)
        guard report.weekStart == key else { throw WeeklyReportError.mismatchedWeek(expected: key, actual: report.weekStart) }
        return report
    }
}

private enum WeeklyReportDates {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        value.firstWeekday = 2
        return value
    }

    static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    static func day(_ value: String) -> Date? {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let formatter = dayFormatter()
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return date
    }

    static func timestamp(_ value: String) -> Date? {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])$"#,
                          options: .regularExpression) != nil,
              day(String(value.prefix(10))) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func display(_ date: Date) -> String {
        let formatter = dayFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
