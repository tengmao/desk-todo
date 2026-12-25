import AppKit
import Combine
import SwiftUI
import TodoCore
import UniformTypeIdentifiers

enum WeeklyReportDirectory {
    private static let bookmarkKey = "weeklyReportsFolderBookmark"
    private static let pathKey = "weeklyReportsFolderPath"

    static var customURL: URL? {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: bookmarkKey) {
            var stale = false
            if let resolved = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withSecurityScope],
                                       relativeTo: nil, bookmarkDataIsStale: &stale) {
                if stale {
                    let scoped = resolved.startAccessingSecurityScopedResource()
                    defer { if scoped { resolved.stopAccessingSecurityScopedResource() } }
                    if let refreshed = try? resolved.bookmarkData(options: .withSecurityScope) {
                        defaults.set(refreshed, forKey: bookmarkKey)
                    }
                }
                return resolved
            }
        }
        if let path = defaults.string(forKey: pathKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }

    static var activeURL: URL {
        customURL ?? WeeklyReportStore.defaultDirectory
    }

    static func setCustom(_ url: URL) {
        let defaults = UserDefaults.standard
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = scoped ? try? url.bookmarkData(options: .withSecurityScope) : nil
        defaults.set(bookmark, forKey: bookmarkKey)
        defaults.set(url.path, forKey: pathKey)
    }

    static func resetToDefault() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: pathKey)
    }
}

struct WeeklyReportView: View {
    let week: DateInterval
    @ObservedObject var model: TaskModel

    @ViewState private var state: LoadState = .loading
    @ViewState private var expanded = true
    @ViewState private var copied = false
    @ViewState private var expandedProjects: Set<String> = []
    @ViewState private var showingLimitations = false
    @ViewState private var folderError: String?
    @ViewState private var choosingFolder = false
    @ViewState private var customDirectory: URL? = WeeklyReportDirectory.customURL

    private let refreshTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private enum LoadState {
        case loading
        case missing
        case loaded(WeeklyReport)
        case failed(String)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 13) {
                content
                controls
            }
            .padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("工作周报")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(WeeklyReportStore.weekStartKey(forDisplayedWeek: week) + " 当周 · 北京时间")
                    .font(.system(size: 10))
                    .foregroundStyle(NotePalette.quiet)
            }
        }
        .tint(NotePalette.green)
        .padding(12)
        .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 9))
        .onAppear { reload(for: week) }
        .onChange(of: week) { newWeek in
            copied = false
            expandedProjects = []
            showingLimitations = false
            reload(for: newWeek)
        }
        .onReceive(refreshTimer) { _ in reload(for: week) }
        .alert("无法打开周报文件夹", isPresented: Binding(
            get: { folderError != nil }, set: { if !$0 { folderError = nil } }
        )) {
            Button("好", role: .cancel) { folderError = nil }
        } message: {
            Text(folderError ?? "")
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                WeeklyReportDirectory.setCustom(url)
                customDirectory = url
                reload(for: week, directory: url)
            case .failure(let error):
                folderError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var content: some View {
        let expectedKey = WeeklyReportStore.weekStartKey(forDisplayedWeek: week)
        switch state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取周报…").font(.system(size: 12))
            }
        case .missing:
            VStack(alignment: .leading, spacing: 6) {
                Text("这一周还没有周报")
                    .font(.system(size: 13, weight: .medium))
                Text("每周一 08:00（北京时间）自动结合本机 Git 提交、Antigravity 对话与 ToDo 记录生成上一周报告；生成后会自动出现在这里。")
                    .font(.system(size: 12))
                    .foregroundStyle(NotePalette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("周报读取失败", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13, weight: .medium))
                Text(verbatim: message)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(NotePalette.quiet)
            }
        case .loaded(let report) where report.weekStart == expectedKey:
            reportContent(report)
        case .loaded:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取周报…").font(.system(size: 12))
            }
        }
    }

    private func reportContent(_ report: WeeklyReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("生成于 \(report.generatedAtText)")
                Text("内容覆盖至 \(report.coverageEndText)")
            }
            .font(.system(size: 11))
            .foregroundStyle(NotePalette.quiet)

            Text(verbatim: report.overview)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)

            if let counts = report.todoCounts {
                Text("ToDo · " + counts.summary)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotePalette.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !report.weeklyFocus.isEmpty {
                weeklyFocusSection(report)
            }

            ForEach(report.projectSections) { project in
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedProjects.contains(project.name) },
                    set: { isExpanded in
                        if isExpanded { expandedProjects.insert(project.name) }
                        else { expandedProjects.remove(project.name) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 12) {
                        if !project.accomplishments.isEmpty {
                            itemsSection("本周完成", items: project.accomplishments)
                        }
                        if !project.inProgress.isEmpty {
                            itemsSection("进行中", items: project.inProgress)
                        }
                        if !project.nextWeek.isEmpty {
                            itemsSection("下周计划", items: project.nextWeek)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: project.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(NotePalette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("完成 \(project.accomplishments.count) · 进行中 \(project.inProgress.count) · 下周 \(project.nextWeek.count)")
                            .font(.system(size: 11))
                            .foregroundStyle(NotePalette.quiet)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NotePalette.surface, in: RoundedRectangle(cornerRadius: 9))
            }

            DisclosureGroup("来源与可用性", isExpanded: $showingLimitations) {
                VStack(alignment: .leading, spacing: 6) {
                    if report.limitations.isEmpty {
                        Text("未记录来源限制")
                            .font(.system(size: 11.5))
                            .foregroundStyle(NotePalette.quiet)
                    }
                    ForEach(Array(report.limitations.enumerated()), id: \.offset) { _, limitation in
                        Text(verbatim: "• " + limitation)
                            .font(.system(size: 11.5))
                            .foregroundStyle(NotePalette.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12, weight: .medium))
        }
        .textSelection(.enabled)
    }

    private func weeklyFocusSection(_ report: WeeklyReport) -> some View {
        let pendingTitles = Set(model.snapshot.pending.map(\.title))
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Label("本周工作重点建议", systemImage: "star.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(NotePalette.green)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("自动同步待办")
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotePalette.quiet)
            }
            ForEach(report.weeklyFocus) { item in
                let alreadyInPending = pendingTitles.contains(item.taskTitle)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: item.taskTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NotePalette.ink)
                        Spacer(minLength: 4)
                        if alreadyInPending {
                            Label("已在待办", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(NotePalette.green)
                        } else {
                            Button {
                                model.addWeeklyFocusItem(item, weekStart: report.weekStart)
                            } label: {
                                Label("加入待办", systemImage: "plus.circle")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(NotePalette.green)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Text(verbatim: item.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(NotePalette.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NotePalette.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(NotePalette.green.opacity(0.3)) }
    }

    private func itemsSection(_ title: String, items: [WeeklyReportItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title)
            if items.isEmpty {
                Text("暂无记录").font(.system(size: 12)).foregroundStyle(NotePalette.quiet)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.title)
                        .font(.system(size: 13, weight: .medium))
                    Text(verbatim: item.detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(NotePalette.quiet)
                    ForEach(Array(item.sources.enumerated()), id: \.offset) { index, source in
                        if let url = WeeklyReportItem.sourceURL(source) {
                            Link("来源 \(index + 1) ↗", destination: url)
                                .font(.system(size: 10))
                                .help(source)
                        } else {
                            Text(verbatim: "来源 \(index + 1)：" + WeeklyReportItem.displaySource(source))
                                .font(.system(size: 10))
                                .foregroundStyle(NotePalette.quiet)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 3)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(NotePalette.green)
            .accessibilityAddTraits(.isHeader)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if case .loaded(let report) = state {
                Button(copied ? "已复制" : "复制周报") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.plainText, forType: .string)
                }
            }
            Button("打开文件夹", action: openFolder)
            Button(customDirectory == nil ? "自定义目录…" : "更换目录…") { choosingFolder = true }
                .help(activeDirectory.path)
            if customDirectory != nil {
                Button("恢复默认") {
                    WeeklyReportDirectory.resetToDefault()
                    customDirectory = nil
                    reload(for: week, directory: WeeklyReportStore.defaultDirectory)
                }
            }
            Spacer(minLength: 0)
            Button { reload(for: week) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("刷新周报")
            .help("刷新周报")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 11, weight: .medium))
    }

    private var activeDirectory: URL {
        customDirectory ?? WeeklyReportStore.defaultDirectory
    }

    private func reload(for targetWeek: DateInterval, directory: URL? = nil) {
        let dir = directory ?? activeDirectory
        let scoped = dir.startAccessingSecurityScopedResource()
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        do {
            let loaded = try WeeklyReportStore(directory: dir).report(forDisplayedWeek: targetWeek)
            state = loaded.map(LoadState.loaded) ?? .missing
            if let report = loaded {
                let latestKey = WeeklyReportStore.weekStartKey(
                    forDisplayedWeek: ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)
                        .lastCompletedWeek(containing: .now)
                )
                if report.weekStart == latestKey {
                    model.syncWeeklyFocusIfNeeded(from: report)
                }
            }
        } catch let error as WeeklyReportError {
            state = .failed(error.localizedDescription)
        } catch is DecodingError {
            state = .failed("周报文件内容不完整或格式损坏，请重新生成后刷新。")
        } catch {
            state = .failed("无法读取周报文件。请检查文件夹访问权限后刷新。")
        }
    }

    private func openFolder() {
        let dir = activeDirectory
        let scoped = dir.startAccessingSecurityScopedResource()
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(dir) { folderError = "Finder 未能打开周报文件夹。" }
        } catch { folderError = error.localizedDescription }
    }
}
