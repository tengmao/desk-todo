import Foundation

struct TaskDeadline {
    private let now: Date
    private let calendar: Calendar

    init(relativeTo now: Date, in timeZone: TimeZone) {
        self.now = now
        calendar = ReportingCalendar(timeZone: timeZone).calendar
    }

    private static let dayNumber = "[0-9一二两三四五六七八九十]{1,3}"
    private static let fullDate = #"[0-9]{4}(?:[-./][0-9]{1,2}[-./][0-9]{1,2}|年[0-9]{1,2}月[0-9]{1,2}(?:日|号)?)"#
    private static let shortDate = #"(?<![0-9./-])[0-9]{1,2}/[0-9]{1,2}(?![0-9./-])"#
    private static let monthDate = "\(dayNumber)月\(dayNumber)(?:日|号)"
    private static let weekday = #"(?:下下|下|本|这)?(?:周|星期|礼拜)[一二三四五六日天]"#
    private static let relative = #"今晚|今早|今天|今日|明晚|明早|明天|明日|大后天|后天|tomorrow\b|today\b"#
    private static let clock = #"(?:上午|早上|下午|傍晚|晚上|夜里|中午|凌晨)?\s*\#(dayNumber)(?::[0-9]{2}(?![0-9])|(?:点|时)(?:半|\#(dayNumber)(?:分)?)?)"#
    private static let timestamp = TaskTextPattern(
        #"(?:((?<![0-9])(?:\#(fullDate)|\#(monthDate)|\#(shortDate)|\#(weekday)|\#(relative))(?![0-9]))(?:[ T]*?(\#(clock)))?)|((?<![0-9])\#(clock))"#
    )
    private static let prefix = TaskTextPattern(
        #"(?:截止(?:到|时间|日期)?|到期(?:时间|日期)?|最晚|不迟于|务必在|(?:须|要)?在|于|deadline|due(?:\s+by)?|by)\s*[:：]?\s*$"#
    )
    private static let suffix = TaskTextPattern(#"^\s*(?:之前|以前|前|截止|到期)"#)
    private static let dateParts = TaskTextPattern(
        #"(?:([0-9]{4})[-./年])?([0-9一二两三四五六七八九十]+)[-./月]([0-9一二两三四五六七八九十]+)(?:日|号)?"#
    )
    private static let weekdayParts = TaskTextPattern(#"(下下|下|本|这)?(?:周|星期|礼拜)([一二三四五六日天])"#)
    private static let clockParts = TaskTextPattern(
        #"(上午|早上|下午|傍晚|晚上|夜里|中午|凌晨)?\s*(\#(dayNumber))(?::([0-9]{2})|(?:点|时)(半|\#(dayNumber))?分?)"#
    )
    private static let whitespace = CharacterSet.whitespacesAndNewlines

    func extract(from text: String) -> (title: String, dueAt: Date?) {
        for match in Self.timestamp.matches(in: text) {
            guard let range = Range(match.range, in: text) else { continue }
            let leading = String(text[..<range.lowerBound])
            let trailing = String(text[range.upperBound...])
            let hint = Self.prefix.firstMatch(in: leading).flatMap { Range($0.range, in: leading) }
            let qualifier = Self.suffix.firstMatch(in: trailing).flatMap { Range($0.range, in: trailing) }
            let bracketed = leading.last == "(" && trailing.first == ")"
            let dayText = part(1, of: match, in: text)
            let rest = trailing.trimmingCharacters(in: Self.whitespace)
            let leadingDate = leading.trimmingCharacters(in: Self.whitespace).isEmpty && !rest.hasPrefix("的")
            let trailingDate = dayText != nil && leading.last?.isWhitespace == true && rest.isEmpty
            guard leadingDate || trailingDate || hint != nil || qualifier != nil || bracketed else { continue }

            let timeText = part(2, of: match, in: text) ?? part(3, of: match, in: text)
            guard let dueAt = resolve(dayText, timeText) else { continue }

            let left = hint.map { String(leading[..<$0.lowerBound]) } ??
                (bracketed ? String(leading.dropLast()) : leading)
            let right = qualifier.map { String(trailing[$0.upperBound...]) } ??
                (bracketed ? String(trailing.dropFirst()) : trailing)
            let title = left + right
            return (title, dueAt)
        }
        return (text, nil)
    }

    private func resolve(_ day: String?, _ clock: String?) -> Date? {
        guard let clock = time(for: clock, day: day), let day = date(for: day) else { return nil }
        let dateParts = calendar.dateComponents([.year, .month, .day], from: day)
        var target = dateParts
        target.hour = clock.hour
        target.minute = clock.minute
        guard let result = calendar.date(from: target),
              calendar.dateComponents([.year, .month, .day, .hour, .minute], from: result) == target
        else { return nil }
        return result
    }

    private func date(for text: String?) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch text?.lowercased() {
        case nil, "今晚", "今早", "今天", "今日", "today": return today
        case "明晚", "明早", "明天", "明日", "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        case "后天": return calendar.date(byAdding: .day, value: 2, to: today)
        case "大后天": return calendar.date(byAdding: .day, value: 3, to: today)
        default: break
        }
        guard let text else { return nil }
        if let match = Self.weekdayParts.firstMatch(in: text),
           let weekday = part(2, of: match, in: text) {
            let wanted = number(weekday).map { $0 % 7 + 1 } ?? 1
            let current = calendar.component(.weekday, from: today)
            let currentOffset = (current + 5) % 7
            let targetOffset = (wanted + 5) % 7
            let delta: Int
            switch part(1, of: match, in: text) {
            case "下下": delta = targetOffset - currentOffset + 14
            case "下": delta = targetOffset - currentOffset + 7
            case "本", "这": delta = targetOffset - currentOffset
            default: delta = (wanted + 7 - current) % 7
            }
            return calendar.date(byAdding: .day, value: delta, to: today)
        }
        guard let match = Self.dateParts.firstMatch(in: text),
              let month = part(2, of: match, in: text).flatMap(number),
              let day = part(3, of: match, in: text).flatMap(number)
        else { return nil }
        let year = part(1, of: match, in: text).flatMap(Int.init) ?? calendar.component(.year, from: today)
        let target = DateComponents(year: year, month: month, day: day)
        guard let result = calendar.date(from: target),
              calendar.dateComponents([.year, .month, .day], from: result) == target
        else { return nil }
        return result
    }

    private func time(for clock: String?, day: String?) -> (hour: Int, minute: Int)? {
        guard let clock else { return (23, 59) }
        guard let match = Self.clockParts.firstMatch(in: clock),
              let hour = part(2, of: match, in: clock).flatMap(number)
        else { return nil }
        let minutes = part(3, of: match, in: clock) ?? part(4, of: match, in: clock)
        let minute = minutes == "半" ? 30 : minutes.flatMap(number) ?? 0
        var adjusted = hour
        let meridiem = part(1, of: match, in: clock) ?? (day?.hasSuffix("晚") == true ? "晚上" : nil)
        switch meridiem {
        case "下午", "傍晚", "晚上", "夜里":
            if hour < 12 { adjusted += 12 }
        case "中午":
            if hour < 7 { adjusted += 12 }
        case "凌晨", "上午", "早上":
            if hour == 12 { adjusted = 0 }
        default: break
        }
        guard (0..<24).contains(adjusted), (0..<60).contains(minute) else { return nil }
        return (adjusted, minute)
    }

    private func part(_ index: Int, of match: NSTextCheckingResult, in text: String) -> String? {
        Range(match.range(at: index), in: text).map { String(text[$0]) }
    }

    private func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                         "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if text.count == 1, let digit = text.first, let value = digits[digit] { return value }
        let parts = text.split(separator: "十", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.isEmpty || ($0.count == 1 && digits[$0.first!] != nil) })
        else { return nil }
        let tens = parts[0].first.flatMap { digits[$0] } ?? 1
        let ones = parts[1].first.flatMap { digits[$0] } ?? 0
        return tens * 10 + ones
    }
}
