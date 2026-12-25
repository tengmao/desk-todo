import Foundation

public struct AgentInboxItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let project: String?
    public let title: String
    public let notes: String?
    public let dueAt: Date?
    public let source: String?

    public var taskTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let project = project?.trimmingCharacters(in: .whitespacesAndNewlines),
              !project.isEmpty, project != "ToDo 任务" else {
            return trimmedTitle
        }
        return "[\(project)] \(trimmedTitle)"
    }

    public var taskNotes: String? {
        var lines: [String] = []
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            lines.append(notes)
        }
        if let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty {
            lines.append("来源：\(WeeklyReportItem.displaySource(source))")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private enum CodingKeys: String, CodingKey {
        case id, project, title, notes, dueAt, source
    }

    public init(id: String, project: String? = nil, title: String, notes: String? = nil,
                dueAt: Date? = nil, source: String? = nil) {
        self.id = id
        self.project = project
        self.title = title
        self.notes = notes
        self.dueAt = dueAt
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        project = try container.decodeIfPresent(String.self, forKey: .project)
        title = try container.decode(String.self, forKey: .title)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        if let rawDue = try container.decodeIfPresent(String.self, forKey: .dueAt) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = rawDue.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            guard let parsed = formatter.date(from: rawDue) else {
                throw WeeklyReportError.invalidDate("agentInbox.dueAt")
            }
            dueAt = parsed
        } else {
            dueAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(project, forKey: .project)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(notes, forKey: .notes)
        if let dueAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: dueAt), forKey: .dueAt)
        }
        try container.encodeIfPresent(source, forKey: .source)
    }
}

public struct AgentInboxDocument: Codable, Equatable {
    public let version: Int
    public let items: [AgentInboxItem]

    public init(version: Int = 1, items: [AgentInboxItem]) {
        self.version = version
        self.items = items
    }
}

public struct AgentInboxStore {
    public let fileURL: URL
    private static let maximumBytes = 1_048_576

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(near taskDatabaseURL: URL) -> URL {
        taskDatabaseURL.deletingLastPathComponent().appendingPathComponent("agent-inbox.json")
    }

    public func readPending() throws -> [AgentInboxItem] {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw WeeklyReportError.fileTooLarge }
        let doc = try JSONDecoder().decode(AgentInboxDocument.self, from: data)
        guard doc.version == 1 else { throw WeeklyReportError.unsupportedVersion(doc.version) }
        return doc.items
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
