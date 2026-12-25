import AppKit
import Carbon
import SwiftUI
import TodoCore

@main
struct DeskTodoApp: App {
    @StateObject private var model = TaskModel()
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hotKey: GlobalHotKey?

    var body: some Scene {
        Window("ToDo", id: "desk-todo") {
            DeskView(model: model)
                .frame(minWidth: 340, minHeight: 460)
                .onAppear {
                    if hotKey == nil {
                        hotKey = GlobalHotKey {
                            DispatchQueue.main.async { toggleMainWindow() }
                        }
                    }
                }
        }
        .defaultSize(width: 428, height: 660)

        MenuBarExtra {
            MenuBarMenu(model: model, clipboard: model.clipboard, showMainWindow: showMainWindow)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "checklist")
                if !model.snapshot.pending.isEmpty {
                    Text("\(model.snapshot.pending.count)")
                        .monospacedDigit()
                }
            }
        }
    }

    private func showMainWindow() {
        openWindow(id: "desk-todo")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func toggleMainWindow() {
        if NSApp.isActive, let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }) {
            window.orderOut(nil)
            NSApp.hide(nil)
        } else {
            showMainWindow()
        }
    }
}

private struct MenuBarMenu: View {
    @ObservedObject var model: TaskModel
    @ObservedObject var clipboard: ClipboardController
    let showMainWindow: () -> Void

    var body: some View {
        Button("显示 ToDo（⌃⌥T）", action: showMainWindow)
        Divider()
        if model.snapshot.pending.isEmpty {
            Text("暂无待办")
        } else {
            ForEach(model.snapshot.pending.prefix(5)) { task in
                Button("○ " + task.title) { model.toggle(task) }
            }
            if model.snapshot.pending.count > 5 {
                Text("还有 \(model.snapshot.pending.count - 5) 条待办…")
            }
        }
        Divider()
        Menu("最近剪贴板") {
            let recentTexts = clipboard.entries.filter { $0.kind == .text }.prefix(6)
            if recentTexts.isEmpty {
                Text("暂无文本记录")
            } else {
                ForEach(recentTexts) { entry in
                    let preview = (entry.text ?? "")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    Button(String(preview.prefix(40)) + (preview.count > 40 ? "…" : "")) {
                        clipboard.copy(entry)
                    }
                }
            }
        }
        if model.syncDirectory != nil {
            Button("立即同步") { model.syncNow() }
        }
        Button("退出 ToDo") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private final class GlobalHotKey {
    private static var handler: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(onPress: @escaping () -> Void) {
        Self.handler = onPress
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            GlobalHotKey.handler?()
            return noErr
        }, 1, &eventSpec, nil, &eventHandlerRef)
        let hotKeyID = EventHotKeyID(signature: OSType(0x4454_444F), id: 1) // 'DTDO'
        // Control + Option + T (kVK_ANSI_T = 17)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey),
                            hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }
}

struct UndoBanner: Identifiable {
    let id = UUID()
    let message: String
    let undo: () -> Void
}

@MainActor
final class TaskModel: ObservableObject {
    @Published private(set) var snapshot = TaskSnapshot.empty
    @Published private(set) var ready = false
    @Published var error: String?
    @Published private(set) var syncDirectory: URL?
    @Published private(set) var syncRunning = false
    @Published private(set) var lastSync: Date?
    @Published var syncError: String?
    @Published var undoBanner: UndoBanner?
    @Published private(set) var copiedTaskID: UUID?
    let reminders = ReminderController()
    let clipboard = ClipboardController()

    private let deviceID: UUID
    private var store: TodoStore?
    private var databaseURL: URL?
    private var syncAgain = false
    private var lastTrashCleanup = Date.distantPast
    private var undoClearTask: Task<Void, Never>?
    private var copiedTaskClearTask: Task<Void, Never>?
    private static let importedFocusKey = "importedWeeklyFocusKeys"
    private static let importedInboxKey = "importedAgentInboxIDs"

    init() {
        let defaults = UserDefaults.standard
        deviceID = defaults.string(forKey: "syncDeviceID").flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(deviceID.uuidString, forKey: "syncDeviceID")

        if let bookmark = defaults.data(forKey: "syncFolderBookmark") {
            var isStale = false
            if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withSecurityScope],
                                       relativeTo: nil, bookmarkDataIsStale: &isStale) {
                syncDirectory = resolved
                if isStale {
                    let hasScope = resolved.startAccessingSecurityScopedResource()
                    defer { if hasScope { resolved.stopAccessingSecurityScopedResource() } }
                    if let refreshed = try? resolved.bookmarkData(options: .withSecurityScope) {
                        defaults.set(refreshed, forKey: "syncFolderBookmark")
                    }
                }
            }
        }
        if syncDirectory == nil, let path = defaults.string(forKey: "syncFolderPath") {
            syncDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        connect()
    }

    func connect() {
        do {
            let url: URL
            if let path = ProcessInfo.processInfo.environment["DESK_TODO_DATABASE"] {
                url = URL(fileURLWithPath: path)
            } else {
                url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
                    .appendingPathComponent("DeskTodo", isDirectory: true)
                    .appendingPathComponent("tasks.sqlite3")
            }
            let store = try TodoStore(url: url)
            // A remote restore must be merged before automatic expiry can remove trash.
            if syncDirectory == nil { try store.purgeExpiredTrash() }
            snapshot = try store.snapshot()
            self.store = store
            databaseURL = url
            ready = true
            lastTrashCleanup = .now
            clipboard.connect(near: url)
            syncLatestWeeklyFocus()
            importAgentInboxIfNeeded()
            reminders.reconcile(tasks: snapshot.pending)
            reminders.refreshAuthorization()
            syncNow()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func add(_ title: String, dueAt: Date?, notes: String? = nil, recurrence: RecurrenceRule? = nil) -> Bool {
        change { try $0.add(title, dueAt: dueAt, notes: notes, recurrence: recurrence) }
    }

    func importTasks(_ tasks: [ImportedTask]) -> Bool {
        change { try $0.importTasks(tasks) }
    }

    func edit(_ task: TodoTask, title: String, dueAt: Date?, notes: String? = nil, recurrence: RecurrenceRule? = nil) -> Bool {
        change { try $0.edit(task, title: title, dueAt: dueAt, notes: notes, recurrence: recurrence) }
    }

    func delete(_ task: TodoTask) {
        if change({ try $0.moveToTrash(task.id) }) {
            presentUndo("已移入回收站：\(task.title)") { [weak self] in
                self?.change { try $0.restore(task.id) }
            }
        }
    }

    func restore(_ entry: TrashedTask) {
        change { try $0.restore(entry.id) }
    }

    func permanentlyDelete(_ entry: TrashedTask) {
        change { try $0.deleteFromTrash(entry.id, expectedDeletedAt: entry.deletedAt) }
    }

    func maintain() {
        guard ready, let store else { return }
        let now = Date.now
        if syncDirectory == nil && now.timeIntervalSince(lastTrashCleanup) >= 60 {
            do {
                try store.purgeExpiredTrash(at: now)
                let updated = try store.snapshot()
                if updated != snapshot { snapshot = updated }
                lastTrashCleanup = now
            } catch {
                self.error = error.localizedDescription
            }
        }
        syncLatestWeeklyFocus()
        importAgentInboxIfNeeded()
        reminders.reconcile(tasks: snapshot.pending, now: now)
        syncNow()
    }

    func copyTask(_ task: TodoTask) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(task.copyText, forType: .string) else { return }
        copiedTaskID = task.id
        copiedTaskClearTask?.cancel()
        copiedTaskClearTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled && copiedTaskID == task.id { copiedTaskID = nil }
        }
    }

    func syncLatestWeeklyFocus() {
        guard ready else { return }
        let reporting = ReportingCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)
        let lastWeek = reporting.lastCompletedWeek(containing: .now)
        let dir = WeeklyReportDirectory.activeURL
        let scoped = dir.startAccessingSecurityScopedResource()
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        guard let report = try? WeeklyReportStore(directory: dir).report(forDisplayedWeek: lastWeek) else { return }
        syncWeeklyFocusIfNeeded(from: report)
    }

    func importAgentInboxIfNeeded() {
        guard ready, let store, let databaseURL else { return }
        let inboxStore = AgentInboxStore(fileURL: AgentInboxStore.defaultURL(near: databaseURL))
        guard let items = try? inboxStore.readPending(), !items.isEmpty else { return }

        let defaults = UserDefaults.standard
        var imported = defaults.stringArray(forKey: Self.importedInboxKey) ?? []
        var importedSet = Set(imported)
        var pendingTitles = Set(snapshot.pending.map(\.title))
        var toAdd: [AgentInboxItem] = []

        for item in items {
            let title = item.taskTitle
            guard !title.isEmpty, !importedSet.contains(item.id) else { continue }
            importedSet.insert(item.id)
            imported.append(item.id)
            if !pendingTitles.contains(title) {
                pendingTitles.insert(title)
                toAdd.append(item)
            }
        }

        var addedIDs: [UUID] = []
        if !toAdd.isEmpty {
            do {
                for item in toAdd {
                    let id = try store.add(item.taskTitle, dueAt: item.dueAt, notes: item.taskNotes)
                    addedIDs.append(id)
                }
                snapshot = try store.snapshot()
                reminders.reconcile(tasks: snapshot.pending)
                syncNow()
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        try? inboxStore.clear()
        defaults.set(Array(imported.suffix(500)), forKey: Self.importedInboxKey)
        if !addedIDs.isEmpty {
            presentUndo("已自动导入 \(addedIDs.count) 条建议待办") { [weak self] in
                guard let self else { return }
                self.change { store in
                    for id in addedIDs { try store.moveToTrash(id) }
                }
            }
        }
    }

    func syncWeeklyFocusIfNeeded(from report: WeeklyReport) {
        guard ready, let store, !report.weeklyFocus.isEmpty else { return }
        let defaults = UserDefaults.standard
        var imported = defaults.stringArray(forKey: Self.importedFocusKey) ?? []
        var importedSet = Set(imported)
        var pendingTitles = Set(snapshot.pending.map(\.title))
        var toAdd: [WeeklyFocusItem] = []

        for item in report.weeklyFocus {
            let key = item.dedupKey(weekStart: report.weekStart)
            guard !importedSet.contains(key) else { continue }
            importedSet.insert(key)
            imported.append(key)
            if !pendingTitles.contains(item.taskTitle) {
                pendingTitles.insert(item.taskTitle)
                toAdd.append(item)
            }
        }
        guard !toAdd.isEmpty || imported.count != (defaults.stringArray(forKey: Self.importedFocusKey)?.count ?? 0) else {
            return
        }

        var addedIDs: [UUID] = []
        if !toAdd.isEmpty {
            do {
                for item in toAdd {
                    let id = try store.add(item.taskTitle, dueAt: item.dueAt,
                                           notes: item.taskNotes(weekStart: report.weekStart))
                    addedIDs.append(id)
                }
                snapshot = try store.snapshot()
                reminders.reconcile(tasks: snapshot.pending)
                syncNow()
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        defaults.set(Array(imported.suffix(200)), forKey: Self.importedFocusKey)
        if !addedIDs.isEmpty {
            presentUndo("已从周报自动加入 \(addedIDs.count) 条本周工作重点") { [weak self] in
                guard let self else { return }
                self.change { store in
                    for id in addedIDs { try store.moveToTrash(id) }
                }
            }
        }
    }

    func addWeeklyFocusItem(_ item: WeeklyFocusItem, weekStart: String) {
        var createdID: UUID?
        let title = item.taskTitle
        let notes = item.taskNotes(weekStart: weekStart)
        if change({ createdID = try $0.add(title, dueAt: item.dueAt, notes: notes) }), let id = createdID {
            let defaults = UserDefaults.standard
            var imported = defaults.stringArray(forKey: Self.importedFocusKey) ?? []
            let key = item.dedupKey(weekStart: weekStart)
            if !imported.contains(key) {
                imported.append(key)
                defaults.set(Array(imported.suffix(200)), forKey: Self.importedFocusKey)
            }
            presentUndo("已加入待办：\(title)") { [weak self] in
                self?.change { try $0.moveToTrash(id) }
            }
        }
    }

    func toggle(_ task: TodoTask) {
        let completing = task.completedAt == nil
        let previousDueAt = task.dueAt
        if change({ try $0.setCompleted(task.id, completing) }), completing {
            if let rule = task.recurrence {
                presentUndo("已完成「\(task.title)」，已排入下一\(rule.label)") { [weak self] in
                    self?.change { try $0.revertLastRecurringCompletion(task.id, restoringDueAt: previousDueAt) }
                }
            } else {
                presentUndo("已完成：\(task.title)") { [weak self] in
                    self?.change { try $0.setCompleted(task.id, false) }
                }
            }
        }
    }

    func addFromClipboard(_ title: String) {
        var createdID: UUID?
        if change({ createdID = try $0.add(title) }), let id = createdID {
            presentUndo("已添加到待办：\(title)") { [weak self] in
                self?.change { try $0.moveToTrash(id) }
            }
        }
    }

    func performUndo() {
        guard let banner = undoBanner else { return }
        undoClearTask?.cancel()
        undoBanner = nil
        banner.undo()
    }

    private func presentUndo(_ message: String, undo: @escaping () -> Void) {
        let banner = UndoBanner(message: message, undo: undo)
        undoBanner = banner
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && undoBanner?.id == banner.id { undoBanner = nil }
        }
    }

    func move(_ source: UUID, onto target: UUID) {
        let ids = snapshot.pending.map(\.id)
        guard let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: target), from != to else { return }
        change { try $0.move(source, relativeTo: target, after: from < to) }
    }

    func enableSync(in directory: URL) {
        let defaults = UserDefaults.standard
        let hasScope = directory.startAccessingSecurityScopedResource()
        defer { if hasScope { directory.stopAccessingSecurityScopedResource() } }
        let bookmark = hasScope ? try? directory.bookmarkData(options: .withSecurityScope) : nil
        defaults.set(bookmark, forKey: "syncFolderBookmark")
        defaults.set(directory.path, forKey: "syncFolderPath")
        syncDirectory = directory
        syncError = nil
        lastSync = nil
        syncNow()
    }

    func disableSync() {
        UserDefaults.standard.removeObject(forKey: "syncFolderBookmark")
        UserDefaults.standard.removeObject(forKey: "syncFolderPath")
        syncDirectory = nil
        syncError = nil
        lastSync = nil
    }

    func syncNow() {
        guard let directory = syncDirectory, let databaseURL, ready else { return }
        if syncRunning {
            syncAgain = true
            return
        }
        syncRunning = true
        let exchange = FolderSync(directory: directory, deviceID: deviceID)
        Task {
            let problem = await Task.detached(priority: .utility) { () -> String? in
                let hasScope = directory.startAccessingSecurityScopedResource()
                defer { if hasScope { directory.stopAccessingSecurityScopedResource() } }
                do {
                    let backgroundStore = try TodoStore(url: databaseURL)
                    try exchange.exchange(with: backgroundStore, pruneExpiredTrashAt: .now)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            syncRunning = false
            if syncDirectory == directory {
                syncError = problem
                if problem == nil { lastSync = .now }
            }
            refreshAfterSync()
            if syncAgain {
                syncAgain = false
                syncNow()
            }
        }
    }

    private func refreshAfterSync() {
        do {
            if let updated = try store?.snapshot(), updated != snapshot {
                snapshot = updated
            }
            reminders.reconcile(tasks: snapshot.pending)
        } catch {
            syncError = error.localizedDescription
        }
    }

    @discardableResult
    private func change(_ update: (TodoStore) throws -> Void) -> Bool {
        guard let store else { return false }
        do {
            try update(store)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        do {
            snapshot = try store.snapshot()
            reminders.reconcile(tasks: snapshot.pending)
        } catch {
            ready = false
            self.error = error.localizedDescription
        }
        syncNow()
        return true
    }
}

struct WindowLevel: NSViewRepresentable {
    let pinned: Bool

    final class Anchor: NSView {
        var pinned = false {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window else { return }
            window.level = pinned ? .floating : .normal
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.pinned = pinned
    }
}
