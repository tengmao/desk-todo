import Foundation

public struct ImportedTask: Sendable {
    public let title: String
    public let isCompleted: Bool
    public let dueAt: Date?

    public init(title: String, isCompleted: Bool = false, dueAt: Date? = nil) {
        self.title = title
        self.isCompleted = isCompleted
        self.dueAt = dueAt
    }

    private static let listMarker = try! NSRegularExpression(
        pattern: #"^(?:[-*+•]\s+|\d+[.)]\s+|\d+、\s*)"#
    )
    private static let checkbox = try! NSRegularExpression(
        pattern: #"^\[([ xX])\](?:\s+|$)"#
    )

    public static func parse(_ text: String) -> [ImportedTask] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var title = line.trimmingCharacters(in: .whitespacesAndNewlines)
            var completed = false
            if let marker = listMarker.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
               let range = Range(marker.range, in: title) {
                title.removeSubrange(range)
            }
            if let marker = checkbox.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
               let range = Range(marker.range, in: title),
               let state = Range(marker.range(at: 1), in: title) {
                completed = title[state] != " "
                title.removeSubrange(range)
            }
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return ImportedTask(title: title, isCompleted: completed)
        }
    }
}
