import Foundation

public struct ActionPlanItem: Sendable {
    public let task: ImportedTask
    public let system: String?
    public let owner: String?
    public let sourceDue: String?

    init(task: ImportedTask, system: String?, owner: String?, sourceDue: String?) {
        self.task = task
        self.system = system
        self.owner = owner
        self.sourceDue = sourceDue
    }
}

public enum ActionPlanParser {
    public static func parse(_ text: String, relativeTo now: Date = .now,
                             in timeZone: TimeZone = .autoupdatingCurrent) -> [ActionPlanItem]? {
        let rawLines = text.split(whereSeparator: \.isNewline).map(String.init)
        if text.contains("\t"), let table = tableRows(from: tabSeparatedRows(text)) {
            return table.items(relativeTo: now, in: timeZone)
        }

        let pipeRows = rawLines.map { line -> [String] in
            let line = trim(line)
            guard line.contains("|") else { return [line] }
            let inner = line.dropFirst(line.hasPrefix("|") ? 1 : 0).dropLast(line.hasSuffix("|") ? 1 : 0)
            return inner.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        }
        if let table = tableRows(from: pipeRows) {
            return table.items(relativeTo: now, in: timeZone)
        }

        let spacedRows = rawLines.map { line in
            let separated = line.replacingOccurrences(of: #" {2,}"#, with: "\t", options: .regularExpression)
            return separated.components(separatedBy: "\t")
        }
        if let table = tableRows(from: spacedRows, joinExtraActionCells: true) {
            return table.items(relativeTo: now, in: timeZone)
        }

        let stacked = rawLines.map(trim).filter { !$0.isEmpty }
        return stackedTable(from: stacked, relativeTo: now, in: timeZone)
    }

    static func dueDate(_ raw: String, relativeTo now: Date, in zone: TimeZone) -> Date? {
        let text = trim(raw).precomposedStringWithCompatibilityMapping
        if let match = usDate.firstMatch(in: text) {
            func component(_ index: Int) -> String {
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
            let date = "\(component(3))-\(component(1))-\(component(2))\(component(4))"
            return TaskDeadline(relativeTo: now, in: zone).extract(from: date).dueAt
        }

        return TaskDeadline(relativeTo: now, in: zone).extract(from: text).dueAt
    }

    private enum Column: Equatable {
        case system, action, owner, due

        init?(_ header: String) {
            let name = header.lowercased().filter { $0.isLetter || $0.isNumber }
            switch name {
            case "system", "project", "系统", "项目": self = .system
            case "action", "actions", "actionitem", "actionitems", "task", "任务", "行动项", "待办", "任务内容":
                self = .action
            case "owner", "assignee", "负责人", "责任人": self = .owner
            case "due", "duedate", "deadline", "到期时间", "到期日期", "截止时间", "截止日期": self = .due
            default: return nil
            }
        }
    }

    private static let usDate = TaskTextPattern(#"^([0-9]{1,2})/([0-9]{1,2})/([0-9]{4})(\s+.+)?$"#)
    private static let separator = TaskTextPattern(#"^:?-{2,}:?$"#)
    private static let unsetDue = Set(["tbd", "tba", "n/a", "na", "待定", "—", "-"])

    private struct Table {
        let columns: [Column?]
        let rows: [[String]]

        func items(relativeTo now: Date, in zone: TimeZone) -> [ActionPlanItem] {
            rows.compactMap { row in
                func field(_ column: Column) -> String? {
                    guard let index = columns.firstIndex(of: column), row.indices.contains(index) else { return nil }
                    let value = row[index].split(whereSeparator: \.isNewline).map { ActionPlanParser.trim(String($0)) }
                        .joined(separator: " ")
                    let trimmed = ActionPlanParser.trim(value)
                    return trimmed.isEmpty ? nil : trimmed
                }

                guard let action = field(.action) else { return nil }
                let due = field(.due)
                return ActionPlanItem(task: ImportedTask(title: action, dueAt: due.flatMap {
                    ActionPlanParser.dueDate($0, relativeTo: now, in: zone)
                }), system: field(.system), owner: field(.owner), sourceDue: due)
            }
        }
    }

    private static func tableRows(from lines: [[String]], joinExtraActionCells: Bool = false) -> Table? {
        for (index, raw) in lines.enumerated() {
            let columns = raw.map(Column.init)
            guard let actionIndex = columns.firstIndex(of: .action), columns.contains(.due) else { continue }
            var body: [[String]] = []
            for rawRow in lines.dropFirst(index + 1) {
                var row = rawRow.map(trim)
                if row.allSatisfy({ separator.firstMatch(in: $0) != nil }) { continue }
                if joinExtraActionCells && row.count > columns.count {
                    let end = actionIndex + row.count - columns.count
                    row.replaceSubrange(actionIndex...end, with: [row[actionIndex...end].joined(separator: " ")])
                }
                if row.count != columns.count || row.allSatisfy(\.isEmpty) {
                    if body.isEmpty && row.allSatisfy(\.isEmpty) { continue }
                    break
                }
                if row.map(Column.init) == columns { break }
                body.append(row)
            }
            return Table(columns: columns, rows: body)
        }
        return nil
    }

    private static func stackedTable(from lines: [String], relativeTo now: Date,
                                     in zone: TimeZone) -> [ActionPlanItem]? {
        let columns: [Column?] = [.system, .action, .owner, .due]
        guard let header = lines.indices.first(where: {
            lines[$0...].prefix(4).map(Column.init) == columns
        }) else { return nil }

        var rows: [[String]] = []
        var next = header + 4
        while next + 3 < lines.count {
            let system = lines[next]
            guard system.count <= 35, !system.contains(where: \.isWhitespace),
                  let dateIndex = lines.indices.dropFirst(next + 3).first(where: {
                      let cell = lines[$0]
                      return unsetDue.contains(cell.lowercased()) || usDate.firstMatch(in: cell) != nil ||
                          (cell.count <= 30 && dueDate(cell, relativeTo: now, in: zone) != nil)
                  })
            else { break }
            let title = lines[(next + 1)..<(dateIndex - 1)].joined(separator: " ")
            rows.append([system, title, lines[dateIndex - 1], lines[dateIndex]])
            next = dateIndex + 1
        }
        return Table(columns: columns, rows: rows).items(relativeTo: now, in: zone)
    }

    private static func tabSeparatedRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var quoted = false
        var characters = text.makeIterator()
        var character = characters.next()
        while let current = character {
            character = characters.next()
            if quoted {
                if current == "\"" {
                    if character == "\"" {
                        cell.append("\"")
                        character = characters.next()
                    } else {
                        quoted = false
                    }
                } else {
                    cell.append(current)
                }
            } else if current == "\"" && cell.isEmpty {
                quoted = true
            } else if current == "\t" || current.isNewline {
                row.append(cell)
                cell = ""
                if current.isNewline {
                    rows.append(row)
                    row = []
                }
            } else {
                cell.append(current)
            }
        }
        if !row.isEmpty || !cell.isEmpty { rows.append(row + [cell]) }
        return rows
    }

    private static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
