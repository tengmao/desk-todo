import SwiftUI
import TodoCore

struct TrashSheet: View {
    @ObservedObject var model: TaskModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var deleting: TrashedTask?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionLabel(title: "回收站", count: model.snapshot.trash.count)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text("任务保留 30 天，之后自动清理。恢复时会保留原来的到期时间、完成状态和历史记录。")
                .font(.system(size: 12))
                .foregroundStyle(NotePalette.quiet)
                .fixedSize(horizontal: false, vertical: true)
            NoteRule()
            if model.snapshot.trash.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 27, weight: .light))
                    Text("回收站是空的")
                        .font(.system(size: 14))
                }
                .foregroundStyle(NotePalette.quiet)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        ForEach(model.snapshot.trash) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.task.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("移入于 \(entry.deletedAt.formatted(NoteDate.stamp))")
                                Text("自动清理于 \(entry.deletedAt.addingTimeInterval(30 * 24 * 3600).formatted(NoteDate.stamp))")
                                HStack {
                                    Label(entry.task.completedAt == nil ? "待完成" : "已完成",
                                          systemImage: entry.task.completedAt == nil ? "circle" : "checkmark.circle")
                                        .foregroundStyle(NotePalette.quiet)
                                    Spacer()
                                    Button("恢复") { model.restore(entry) }
                                        .accessibilityLabel("恢复：\(entry.task.title)")
                                    Button("彻底删除", role: .destructive) { deleting = entry }
                                        .accessibilityLabel("彻底删除：\(entry.task.title)")
                                }
                                .padding(.top, 3)
                            }
                            .font(.system(size: 11))
                            NoteRule()
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 410, height: 430)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
        .alert("彻底删除这条任务？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("取消", role: .cancel) {}
            Button("彻底删除", role: .destructive) { model.permanentlyDelete(entry) }
        } message: { entry in
            Text("「\(entry.task.title)」和完成历史将永久移除，无法恢复。此操作也会同步到其他 Mac。")
        }
        .alert("任务数据库", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("好", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }
}
