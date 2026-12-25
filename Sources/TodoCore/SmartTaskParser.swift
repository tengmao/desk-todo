import Foundation

public enum SmartTaskParser {
    public static func parse(_ text: String, relativeTo now: Date = .now,
                             in timeZone: TimeZone = .autoupdatingCurrent) -> [ImportedTask] {
        let dates = TaskDeadline(relativeTo: now, in: timeZone)
        var tasks: [ImportedTask] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let source = String(line).precomposedStringWithCompatibilityMapping
            guard let item = ImportedTask.parse(source).first else { continue }
            let isListItem = listMarker.firstMatch(in: source) != nil
            let sentences = item.title.split { "。;；!！?？".contains($0) }
            for (index, sentence) in sentences.enumerated() {
                let sections = sentence.split { ",，".contains($0) }
                let firstTaskInSentence = tasks.count
                var leadingDue: Date?
                for (offset, section) in sections.enumerated() {
                    let line = clean(String(section))
                    guard !line.isEmpty, metadata.firstMatch(in: line) == nil, !isCompletedNarration(line) else { continue }
                    let extracted = dates.extract(from: line)
                    let title = clean(extracted.title)
                    if title.isEmpty, let dueAt = extracted.dueAt {
                        if tasks.count == firstTaskInSentence {
                            leadingDue = dueAt
                        } else if let last = tasks.last, last.dueAt == nil {
                            tasks[tasks.count - 1] = ImportedTask(title: last.title, isCompleted: last.isCompleted, dueAt: dueAt)
                        }
                    } else if !title.isEmpty,
                              (isListItem && index == 0 && offset == 0) || action.firstMatch(in: title) != nil {
                        tasks.append(ImportedTask(title: title, isCompleted: item.isCompleted,
                                                  dueAt: extracted.dueAt ?? leadingDue))
                        leadingDue = nil
                    }
                }
            }
        }
        return tasks
    }

    private static let listMarker = TaskTextPattern(#"^\s*(?:[-*+•]\s+|\d+[.)]\s+|\d+、|\[[ xX]\])"#)
    private static let metadata = TaskTextPattern(
        #"^(?:背景|备注|说明|进展|结论|议题|会议纪要|情况)\s*[:：]|^(?:昨天|前天|上周|此前|无需|不用|不必)"#
    )
    private static let completedNarration = TaskTextPattern(#"已经|已于|已完成|已提交|已发送|已交付|已确认|已发布|已取消"#)
    private static let action = TaskTextPattern(
        #"提交|发送|发给|发出|发版|发邮件|发报价|发报告|发[\p{Han}]{1,6}(?:材料|文档|清单|方案|稿)|交付|交(?:报告|材料|文档|作业|方案)|完成|整理|准备|确认|跟进|联系|回复|检查|核对|对齐|对一下|验证|审核|评审|审阅|部署|上线|发布|修复|修订|更新|补充|补一|补齐|安排|预约|制定|撰写|测试|设计|实现|查看|阅读|购买|买(?=[\p{Han}A-Za-z0-9])|寄送|取件|支付|提醒|参加|开会|开例会|写|录入|登记|删除|修改|复盘|汇总|申报|申领|报销|同步|转发|回访|约定|确定|问|处理|清理|\b(?:send|submit|finish|review|check|schedule|draft|follow up|update|prepare|fix|call|buy|reply|test)\b"#
    )
    private static let leadIn = TaskTextPattern(
        #"^(?:(?:待办事项|待办|行动项|todo|任务)\s*[:：]\s*|(?:另外|接下来|然后|再|先|请|麻烦|务必|记得|需要|还要|还没)\s*)+"#
    )

    private static func isCompletedNarration(_ text: String) -> Bool {
        guard let match = completedNarration.firstMatch(in: text), match.range.location <= 8,
              let range = Range(match.range, in: text) else { return false }
        return action.firstMatch(in: String(text[..<range.lowerBound])) == nil
    }

    private static func clean(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = leadIn.firstMatch(in: result), let range = Range(match.range, in: result) {
            result.removeSubrange(range)
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：,，;；。.!！？?"))
        return result.trimmingCharacters(in: separators)
    }
}

struct TaskTextPattern {
    private let regex: NSRegularExpression

    init(_ pattern: String) {
        regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    func firstMatch(in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func matches(in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}
