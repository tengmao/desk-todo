import SwiftUI
import TodoCore

struct CalendarPage: View {
    let snapshot: TaskSnapshot
    @Binding var selection: Date

    private let reporting = ReportingCalendar()
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
    private let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PeriodHeader(title: selection.formatted(NoteDate.month),
                             previous: { step(-1) }, next: { step(1) },
                             resetTitle: "今天", reset: { selection = .now })
                monthGrid
                    .padding(12)
                    .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 10))
                NoteRule()
                Text(selection.formatted(NoteDate.short) + " · " + selection.formatted(NoteDate.weekday))
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                ActivityLists(activity: snapshot.activity(in: reporting.interval(.day, containing: selection)),
                              includeDay: false)
            }
            .padding(20)
        }
    }

    private var monthGrid: some View {
        let month = reporting.interval(.month, containing: selection)
        let calendar = reporting.calendar
        let start = reporting.interval(.week, containing: month.start).start
        let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end)!
        let end = reporting.interval(.week, containing: lastDay).end
        let count = calendar.dateComponents([.day], from: start, to: end).day!
        let activity = snapshot.activity(in: DateInterval(start: start, end: end))
        let activeDays = Set(activity.created.map { calendar.startOfDay(for: $0.date) } +
                             snapshot.completions.lazy
                                 .filter { start <= $0.date && $0.date < end }
                                 .map { calendar.startOfDay(for: $0.date) })
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(weekdays, id: \.self) { day in
                Text(day)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotePalette.quiet)
                    .frame(height: 20)
            }
            ForEach(0..<count, id: \.self) { offset in
                let date = calendar.date(byAdding: .day, value: offset, to: start)!
                dayCell(date, inMonth: month.start <= date && date < month.end,
                        hasActivity: activeDays.contains(date))
            }
        }
    }

    private func dayCell(_ day: Date, inMonth: Bool, hasActivity: Bool) -> some View {
        let calendar = reporting.calendar
        let selected = calendar.isDate(day, inSameDayAs: selection)
        let today = calendar.isDateInToday(day)
        return Button {
            selection = day
        } label: {
            VStack(spacing: 2) {
                Text(calendar.component(.day, from: day).formatted())
                    .font(.system(size: 13, weight: selected || today ? .semibold : .regular))
                    .monospacedDigit()
                Circle()
                    .fill(hasActivity ? (selected ? NotePalette.onAccent : NotePalette.green) : Color.clear)
                    .frame(width: 4, height: 4)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(selected ? NotePalette.onAccent : (inMonth ? NotePalette.ink : NotePalette.quiet))
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(selected ? NotePalette.green : (today ? NotePalette.field : .clear),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(NoteDate.day) + (hasActivity ? "，有任务记录" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func step(_ amount: Int) {
        selection = reporting.step(.month, from: selection, by: amount)
    }
}

struct SummaryPage: View {
    @ObservedObject var model: TaskModel
    @Binding var weekSelection: Date
    @Binding var monthSelection: Date
    @Binding var period: ReportingCalendar.Period

    private let reporting = ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)

    var body: some View {
        let range = reporting.interval(period, containing: period == .week ? weekSelection : monthSelection)
        let activity = model.snapshot.activity(in: range)
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Picker("汇总周期", selection: $period) {
                    Text("每周").tag(ReportingCalendar.Period.week)
                    Text("每月").tag(ReportingCalendar.Period.month)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                PeriodHeader(title: title(for: range), previous: { step(-1) }, next: { step(1) },
                             resetTitle: period == .week ? "上周" : "本月", reset: reset)
                NoteRule()
                if period == .week {
                    WeeklyReportView(week: range, model: model)
                    NoteRule()
                    Text("任务记录")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                ActivityLists(activity: activity, includeDay: true)
            }
            .padding(20)
        }
    }

    private func step(_ amount: Int) {
        if period == .week {
            weekSelection = reporting.step(.week, from: weekSelection, by: amount)
        } else {
            monthSelection = reporting.step(.month, from: monthSelection, by: amount)
        }
    }

    private func reset() {
        if period == .week {
            weekSelection = reporting.lastCompletedWeek(containing: .now).start
        } else {
            monthSelection = .now
        }
    }

    private func title(for interval: DateInterval) -> String {
        var month = NoteDate.month
        month.timeZone = reporting.calendar.timeZone
        guard period == .week else { return interval.start.formatted(month) }
        var day = NoteDate.day
        day.timeZone = reporting.calendar.timeZone
        var short = NoteDate.short
        short.timeZone = reporting.calendar.timeZone
        let end = reporting.calendar.date(byAdding: .day, value: -1, to: interval.end)!
        return interval.start.formatted(day) + " – " + end.formatted(short)
    }
}

private struct PeriodHeader: View {
    let title: String
    let previous: () -> Void
    let next: () -> Void
    let resetTitle: String
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button(resetTitle, action: reset)
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
            arrow("chevron.left", label: "上一期", action: previous)
            arrow("chevron.right", label: "下一期", action: next)
        }
    }

    private func arrow(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct ActivityLists: View {
    let activity: TaskActivity
    let includeDay: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            section("新建", entries: activity.created, empty: "这段时间没有新建任务")
            section("完成", entries: activity.completed, empty: "这段时间没有完成任务")
        }
    }

    private func section(_ title: String, entries: [TaskActivity.Entry], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(title: title, count: entries.count)
            if entries.isEmpty {
                Text(empty).font(.system(size: 12))
                    .foregroundStyle(NotePalette.quiet)
                    .padding(.vertical, 3)
            }
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.task.title)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(includeDay ? entry.date.formatted(NoteDate.short) + " " +
                         entry.date.formatted(NoteDate.time) : entry.date.formatted(NoteDate.time))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(NotePalette.quiet)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                NoteRule()
            }
        }
    }
}
