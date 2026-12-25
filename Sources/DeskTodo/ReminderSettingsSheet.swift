import SwiftUI
import TodoCore

struct ReminderSettingsSheet: View {
    @ObservedObject var controller: ReminderController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("到期提醒", systemImage: "bell.badge")
                    .font(.system(size: 19, weight: .semibold))
                Spacer()
                Text("仅此 Mac").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("开启本机通知", isOn: Binding(get: { controller.enabled }, set: controller.setEnabled))
                .disabled(controller.status == .unavailable || controller.requestingAuthorization)
            Text(controller.authorizationMessage)
                .font(.caption).foregroundStyle(controller.status == .denied ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if controller.enabled && controller.status == .notDetermined {
                Button("申请通知权限") { controller.setEnabled(true) }
                    .disabled(controller.requestingAuthorization)
            }
            if controller.status != .unavailable {
                Button("打开系统通知设置", action: controller.openSystemSettings).font(.caption)
            }
            Divider()
            Picker("提醒方式", selection: Binding(get: { controller.mode }, set: controller.setMode)) {
                Text("逐项提醒").tag(TaskReminderMode.individual)
                Text("每天一次汇总").tag(TaskReminderMode.dailyDigest)
            }
            .pickerStyle(.segmented)
            if controller.mode == .individual {
                Toggle("到期前一天 09:00", isOn: Binding(get: { controller.remindPreviousDay }, set: controller.setPreviousDay))
                Toggle("到期时提醒", isOn: Binding(get: { controller.remindOnDueDay }, set: controller.setOnDueDay))
                Text("按任务的到期时间提醒。只填写日期的任务默认 23:59，可在编辑任务时调整；已错过的提醒不会补发。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("每天 09:00 汇总逾期、今天及明天到期的未完成任务。没有相关任务时不打扰。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("每次仅安排下一次汇总；再次打开应用后续排。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("\(controller.scheduledCount) 条提醒已安排 · 最多保留最近 60 条")
                .font(.caption).foregroundStyle(.secondary)
            Text("已安排的提醒在退出应用后仍可发送。应用打开时会根据完成、删除、日期修改及同步结果更新；退出后其他设备的修改不会更新本机通知，汇总内容以最近一次打开时为准。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = controller.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
        .task { controller.refreshAuthorization() }
    }
}
