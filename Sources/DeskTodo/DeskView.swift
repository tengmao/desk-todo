import AppKit
import Combine
import SwiftUI
import TodoCore
import UniformTypeIdentifiers

// Keep the property wrapper available to Command Line Tools without SwiftUI macros.
typealias ViewState<Value> = SwiftUI.State<Value>

enum NotePalette {
    private static func adaptive(_ light: (CGFloat, CGFloat, CGFloat, CGFloat),
                                 _ dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }

    static let paper = adaptive((0.938, 0.969, 0.897, 1), (0.115, 0.135, 0.120, 1))
    static let header = adaptive((0.855, 0.928, 0.749, 1), (0.155, 0.188, 0.160, 1))
    static let ink = adaptive((0.133, 0.211, 0.122, 1), (0.910, 0.938, 0.900, 1))
    static let quiet = adaptive((0.333, 0.407, 0.296, 1), (0.640, 0.700, 0.635, 1))
    static let green = adaptive((0.203, 0.357, 0.165, 1), (0.580, 0.780, 0.545, 1))
    static let overdue = adaptive((0.650, 0.190, 0.140, 1), (0.940, 0.480, 0.440, 1))
    static let line = adaptive((0.203, 0.357, 0.165, 0.21), (0.580, 0.780, 0.545, 0.24))
    static let field = adaptive((1, 1, 1, 0.78), (0.180, 0.212, 0.186, 1))
    static let surface = adaptive((1, 1, 1, 0.58), (0.210, 0.245, 0.216, 0.88))
    static let onAccent = adaptive((1, 1, 1, 1), (0.090, 0.140, 0.095, 1))
}

enum NoteDate {
    static let locale = Locale(identifier: "zh_CN")
    static let day = Date.FormatStyle().year().month().day().locale(locale)
    static let short = Date.FormatStyle().month().day().locale(locale)
    static let month = Date.FormatStyle().year().month().locale(locale)
    static let weekday = Date.FormatStyle().weekday(.wide).locale(locale)
    static let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale)
    static let stamp = Date.FormatStyle().year().month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        .locale(locale)
}

enum DeskPage: String, CaseIterable {
    case tasks = "清单"
    case clipboard = "剪贴板"
    case calendar = "日历"
    case summary = "汇总"

    var icon: String {
        switch self {
        case .tasks: return "checklist"
        case .clipboard: return "doc.on.clipboard"
        case .calendar: return "calendar"
        case .summary: return "list.bullet.rectangle"
        }
    }
}

struct DeskView: View {
    @ObservedObject var model: TaskModel
    @AppStorage("pinned") private var pinned = true
    @AppStorage("showTimestamps") private var showTimestamps = true
    @ViewState private var page: DeskPage = .tasks
    @ViewState private var calendarDate: Date = .now
    private static let shanghaiReporting = ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)

    @ViewState private var summaryWeekDate: Date = DeskView.shanghaiReporting.lastCompletedWeek(containing: .now).start
    @ViewState private var lastKnownCompletedWeek: Date = DeskView.shanghaiReporting.lastCompletedWeek(containing: .now).start
    @ViewState private var summaryMonthDate: Date = .now
    @ViewState private var lastKnownCurrentMonth: Date = DeskView.shanghaiReporting.interval(.month, containing: .now).start
    @ViewState private var period: ReportingCalendar.Period = .week
    @ViewState private var draft: String = ""
    @ViewState private var draftDueAt: Date? = nil
    @ViewState private var showingSync: Bool = false
    @ViewState private var showingReminders: Bool = false
    @ViewState private var showingTrash: Bool = false

    private let syncTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.ready {
                switch page {
                case .tasks:
                    TaskList(model: model, showTimestamps: $showTimestamps, draft: $draft, draftDueAt: $draftDueAt)
                case .clipboard:
                    ClipboardPage(controller: model.clipboard) { title in
                        model.addFromClipboard(title)
                    }
                case .calendar: CalendarPage(snapshot: model.snapshot, selection: $calendarDate)
                case .summary:
                    SummaryPage(model: model, weekSelection: $summaryWeekDate,
                                monthSelection: $summaryMonthDate, period: $period)
                }
            } else {
                VStack(spacing: 12) {
                    Text("任务数据库暂时不可用").font(.headline)
                    Button("重新连接", action: model.connect)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(NotePalette.paper)
        .background(WindowLevel(pinned: pinned))
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
        .overlay(alignment: .bottom) {
            if let banner = model.undoBanner {
                HStack(spacing: 10) {
                    Text(banner.message)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("撤销") { model.performUndo() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NotePalette.green)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(NotePalette.line) }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onReceive(syncTimer) { _ in
            refreshCurrentPeriodsIfNeeded()
            model.maintain()
        }
        .onChange(of: page) { _ in
            refreshCurrentPeriodsIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshCurrentPeriodsIfNeeded()
            model.reminders.refreshAuthorization()
            model.maintain()
        }
        .sheet(isPresented: $showingSync) { SyncSettings(model: model) }
        .sheet(isPresented: $showingReminders) { ReminderSettingsSheet(controller: model.reminders) }
        .sheet(isPresented: $showingTrash) { TrashSheet(model: model) }
        .alert("任务数据库", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("好", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private func refreshCurrentPeriodsIfNeeded() {
        let reporting = Self.shanghaiReporting
        let latestWeek = reporting.lastCompletedWeek(containing: .now).start
        if latestWeek != lastKnownCompletedWeek {
            if reporting.interval(.week, containing: summaryWeekDate).start == lastKnownCompletedWeek {
                summaryWeekDate = latestWeek
            }
            lastKnownCompletedWeek = latestWeek
        }
        let latestMonth = reporting.interval(.month, containing: .now).start
        if latestMonth != lastKnownCurrentMonth {
            if reporting.interval(.month, containing: summaryMonthDate).start == lastKnownCurrentMonth {
                summaryMonthDate = latestMonth
            }
            lastKnownCurrentMonth = latestMonth
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TimelineView(.everyMinute) { context in
                    HStack(spacing: 7) {
                        Text(context.date, format: NoteDate.day)
                        Text(context.date, format: NoteDate.weekday)
                        Text(context.date, format: NoteDate.time)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NotePalette.quiet)
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 5)
                Button {
                    showingSync = true
                } label: {
                    Image(systemName: model.syncDirectory == nil ? "icloud" : "checkmark.icloud")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 27, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("iCloud Drive 同步设置")
                .accessibilityLabel("iCloud Drive 同步")
                Button {
                    pinned.toggle()
                } label: {
                    Label(pinned ? "已置顶" : "置顶", systemImage: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(pinned ? NotePalette.green : NotePalette.field, in: Capsule())
                        .foregroundStyle(pinned ? NotePalette.onAccent : NotePalette.green)
                }
                .buttonStyle(.plain)
                .help(pinned ? "取消窗口置顶" : "在桌面上置顶窗口")
            }

            HStack(alignment: .center) {
                Text("ToDo")
                    .font(.system(size: 34, weight: .semibold))
                    .tracking(-1.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showingReminders = true } label: {
                    Image(systemName: "bell")
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("到期提醒设置")
                .accessibilityLabel("到期提醒设置")
                Button { showingTrash = true } label: {
                    Image(systemName: model.snapshot.trash.isEmpty ? "trash" : "trash.fill")
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("回收站（\(model.snapshot.trash.count)）")
                .accessibilityLabel("回收站，\(model.snapshot.trash.count) 条任务")
            }

            HStack(spacing: 4) {
                ForEach(DeskPage.allCases, id: \.self) { item in
                    Button {
                        page = item
                    } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .font(.system(size: 12, weight: page == item ? .semibold : .medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(page == item ? NotePalette.field : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            .padding(3)
            .background(NotePalette.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 21)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(NotePalette.header)
        .overlay(alignment: .bottom) { Rectangle().fill(NotePalette.line).frame(height: 1) }
    }
}

private struct SyncSettings: View {
    @ObservedObject var model: TaskModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choosingFolder: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("iCloud Drive 同步")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("在每台 Mac 选择 iCloud Drive 里的同一个文件夹。任务和完成记录会写入该文件夹。")
                .font(.system(size: 12))
                .foregroundStyle(NotePalette.quiet)
                .fixedSize(horizontal: false, vertical: true)

            if let directory = model.syncDirectory {
                Label(directory.lastPathComponent, systemImage: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .help(directory.path)
            }
            Text(status)
                .font(.system(size: 12))
                .foregroundStyle(NotePalette.quiet)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(model.syncDirectory == nil ? "选择同步文件夹…" : "更换文件夹…") {
                    choosingFolder = true
                }
                .disabled(model.syncRunning)
                if model.syncDirectory != nil {
                    Button("立即同步", action: model.syncNow)
                        .disabled(model.syncRunning)
                }
            }

            HStack {
                if model.syncDirectory != nil {
                    Button("关闭同步", action: model.disableSync)
                        .disabled(model.syncRunning)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 374)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let directory): model.enableSync(in: directory)
            case .failure(let error): model.syncError = error.localizedDescription
            }
        }
    }

    private var status: String {
        if model.syncRunning { return "正在检查同步文件…" }
        if let error = model.syncError { return error }
        if let lastSync = model.lastSync {
            return "上次检查 \(lastSync.formatted(NoteDate.time))。iCloud Drive 会在后台传输文件。"
        }
        return model.syncDirectory == nil ? "同步已关闭" : "等待首次检查"
    }
}
