import AppKit
import SwiftUI
import TodoCore
import UserNotifications

enum ReminderAuthorization: Equatable {
    case checking, notDetermined, authorized, provisional, denied, unavailable

    var permitsScheduling: Bool { self == .authorized || self == .provisional }
}

@MainActor
final class ReminderController: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var enabled: Bool
    @Published private(set) var mode: TaskReminderMode
    @Published private(set) var remindPreviousDay: Bool
    @Published private(set) var remindOnDueDay: Bool
    @Published private(set) var status: ReminderAuthorization = .checking
    @Published private(set) var authorizationMessage = "正在检查系统通知权限…"
    @Published private(set) var requestingAuthorization = false
    @Published private(set) var scheduledCount = 0
    @Published private(set) var lastError: String?

    private let defaults = UserDefaults.standard
    private let center: UNUserNotificationCenter?
    private var cachedTasks: [TodoTask] = []
    private var desired: [TaskReminder] = []
    private var revision = 0
    private var appliedRevision = -1
    private var authorizationRevision = 0
    private var schedulerTask: Task<Void, Never>?
    private var retryNeeded = false
    private static let preferencePrefix = "localReminders."

    override init() {
        let defaults = UserDefaults.standard
        let prefix = Self.preferencePrefix
        enabled = defaults.bool(forKey: prefix + "enabled")
        mode = defaults.string(forKey: prefix + "mode").flatMap(TaskReminderMode.init(rawValue:)) ?? .individual
        remindPreviousDay = defaults.object(forKey: prefix + "previousDay") as? Bool ?? true
        remindOnDueDay = defaults.object(forKey: prefix + "dueDay") as? Bool ?? true
        // current() can raise an Objective-C exception for an unbundled SwiftPM executable.
        // Only a real .app with an identifier can participate in macOS notifications.
        if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            center = UNUserNotificationCenter.current()
        } else {
            center = nil
        }
        super.init()
        center?.delegate = self
        refreshAuthorization()
    }

    func reconcile(tasks: [TodoTask], now: Date = .now) {
        let changed = tasks != cachedTasks
        cachedTasks = tasks
        replan(now: now, force: changed)
    }

    func refreshAuthorization() {
        guard let center else {
            status = .unavailable
            authorizationMessage = "请从已安装的 ToDo.app 打开；命令行运行不支持系统通知。"
            return
        }
        authorizationRevision += 1
        let token = authorizationRevision
        Task {
            let settings = await center.notificationSettings()
            guard token == authorizationRevision else { return }
            apply(settings)
            replan(force: true)
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.preferencePrefix + "enabled")
        lastError = nil
        replan(force: true)
        guard value, let center, !requestingAuthorization else { return }
        requestingAuthorization = true
        // This is the only permission-request path, called by the user's enable control.
        Task {
            defer { requestingAuthorization = false }
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined, enabled {
                do {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                } catch {
                    lastError = "无法申请通知权限：\(error.localizedDescription)"
                }
            }
            refreshAuthorization()
        }
    }

    func setMode(_ value: TaskReminderMode) {
        mode = value
        defaults.set(value.rawValue, forKey: Self.preferencePrefix + "mode")
        replan(force: true)
    }

    func setPreviousDay(_ value: Bool) {
        remindPreviousDay = value
        defaults.set(value, forKey: Self.preferencePrefix + "previousDay")
        replan(force: true)
    }

    func setOnDueDay(_ value: Bool) {
        remindOnDueDay = value
        defaults.set(value, forKey: Self.preferencePrefix + "dueDay")
        replan(force: true)
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") else { return }
        if !NSWorkspace.shared.open(url) {
            lastError = "请打开「系统设置 → 通知 → ToDo」调整权限。"
        }
    }

    private func apply(_ settings: UNNotificationSettings) {
        switch settings.authorizationStatus {
        case .notDetermined:
            status = .notDetermined
            authorizationMessage = "尚未申请系统权限；主动允许后才会发送通知。"
        case .denied:
            status = .denied
            authorizationMessage = "系统已禁止通知，请在「系统设置 → 通知 → ToDo」中允许。"
        case .authorized:
            status = .authorized
            authorizationMessage = settings.alertSetting == .enabled
                ? "系统已允许通知。横幅与声音仍受专注模式和系统设置影响。"
                : "系统已允许通知，但横幅已关闭；可在系统设置中调整。"
        case .provisional:
            status = .provisional
            authorizationMessage = "当前为静默通知权限；请在系统设置中启用横幅和声音。"
        @unknown default:
            status = .denied
            authorizationMessage = "当前系统权限无法发送通知，请检查系统通知设置。"
        }
    }

    private func replan(now: Date = .now, force: Bool = false) {
        guard center != nil else { return }
        let next = enabled && status.permitsScheduling ? TaskReminderPlanner.plan(
            tasks: cachedTasks, now: now, calendar: .autoupdatingCurrent,
            options: TaskReminderOptions(mode: mode, remindPreviousDay: remindPreviousDay,
                                         remindOnDueDay: remindOnDueDay)) : []
        guard force || retryNeeded || next != desired || appliedRevision < 0 else { return }
        desired = next
        revision += 1
        guard schedulerTask == nil else { return }
        schedulerTask = Task { await drainSchedule() }
    }

    /// A single worker owns all notification mutations. Newer snapshots invalidate work
    /// after every suspension, including an in-flight add, so old tasks cannot win a race.
    private func drainSchedule() async {
        defer { schedulerTask = nil }
        guard let center else { return }
        while appliedRevision != revision {
            let token = revision
            let target = desired
            let pending = await center.pendingNotificationRequests()
            guard token == revision else { continue }
            let delivered = await center.deliveredNotifications()
            guard token == revision else { continue }
            let wanted = Set(target.map(\.id))
            let managed = pending.filter { $0.identifier.hasPrefix(TaskReminderPlanner.identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: managed.map(\.identifier).filter { !wanted.contains($0) })

            let taskSignatures = TaskReminderPlanner.taskSignatures(for: cachedTasks)
            let obsoleteDelivered = delivered.compactMap { notification -> String? in
                let request = notification.request
                guard request.identifier.hasPrefix(TaskReminderPlanner.identifierPrefix) else { return nil }
                let scheduled = request.content.userInfo["taskSignatures"] as? [String: String] ?? [:]
                return !enabled || !status.permitsScheduling || scheduled.isEmpty
                    || scheduled.contains(where: { taskSignatures[$0.key] != $0.value })
                    ? request.identifier : nil
            }
            center.removeDeliveredNotifications(withIdentifiers: obsoleteDelivered)

            let existing = Dictionary(uniqueKeysWithValues: managed.map { ($0.identifier, $0) })
            var failed = false
            var count = 0
            for reminder in target {
                guard token == revision else { break }
                guard reminder.fireDate > Date() else { continue }
                let request = notificationRequest(reminder, taskSignatures: taskSignatures)
                if let current = existing[reminder.id], matches(current, request) {
                    count += 1
                    continue
                }
                // If replacing fails, an obsolete title/date must not remain queued.
                if existing[reminder.id] != nil {
                    center.removePendingNotificationRequests(withIdentifiers: [reminder.id])
                }
                do {
                    try await center.add(request)
                    if token != revision {
                        center.removePendingNotificationRequests(withIdentifiers: [reminder.id])
                        break
                    }
                    count += 1
                } catch {
                    guard token == revision else { break }
                    failed = true
                    lastError = "部分提醒未能安排，将自动重试：\(error.localizedDescription)"
                }
            }
            guard token == revision else { continue }
            retryNeeded = failed
            if !failed { lastError = nil }
            scheduledCount = count
            appliedRevision = token
        }
    }

    private func notificationRequest(_ reminder: TaskReminder, taskSignatures: [String: String]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        let included = Set(reminder.taskIDs.map(\.uuidString))
        content.userInfo = ["taskSignatures": taskSignatures.filter { included.contains($0.key) }]
        // Pin to an absolute instant. A timezone change is replanned on the next refresh.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fireDate)
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
    }

    private func matches(_ first: UNNotificationRequest, _ second: UNNotificationRequest) -> Bool {
        guard let a = first.trigger as? UNCalendarNotificationTrigger,
              let b = second.trigger as? UNCalendarNotificationTrigger else { return false }
        return first.content.title == second.content.title && first.content.body == second.content.body
            && (first.content.userInfo["taskSignatures"] as? [String: String])
                == (second.content.userInfo["taskSignatures"] as? [String: String])
            && a.dateComponents == b.dateComponents && !a.repeats
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
