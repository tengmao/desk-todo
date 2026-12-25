import SwiftUI
import TodoCore

struct TaskEditSheet: View {
    let save: (String, Date?, String?, RecurrenceRule?) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var title: String
    @ViewState private var dueAt: Date?
    @ViewState private var notes: String
    @ViewState private var recurrence: RecurrenceRule?
    @FocusState private var titleFocused: Bool

    init(task: TodoTask, save: @escaping (String, Date?, String?, RecurrenceRule?) -> Void) {
        self.save = save
        _title = ViewState(wrappedValue: task.title)
        _dueAt = ViewState(wrappedValue: task.dueAt)
        _notes = ViewState(wrappedValue: task.notes ?? "")
        _recurrence = ViewState(wrappedValue: task.recurrence)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑任务")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            TextField("任务内容", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
            VStack(alignment: .leading, spacing: 4) {
                Text("备注（可选）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(NotePalette.quiet)
                TextEditor(text: $notes)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(height: 68)
                    .padding(6)
                    .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(NotePalette.line) }
                    .accessibilityLabel("任务备注")
            }
            TaskDuePicker(dueAt: $dueAt)
            HStack {
                Text("重复周期")
                    .font(.system(size: 12.5))
                Spacer()
                Picker("重复周期", selection: $recurrence) {
                    Text("不重复").tag(RecurrenceRule?.none)
                    ForEach(RecurrenceRule.allCases, id: \.self) { rule in
                        Text(rule.label).tag(RecurrenceRule?.some(rule))
                    }
                }
                .labelsHidden()
                .frame(width: 110)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save(title, dueAt, notes, recurrence) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 370)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
        .onAppear { titleFocused = true }
    }
}

struct TaskDuePicker: View {
    @Binding var dueAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("设置到期时间", isOn: Binding(
                get: { dueAt != nil },
                set: { enabled in
                    let minute = (Date.now.timeIntervalSince1970 / 60).rounded(.down)
                    dueAt = enabled ? Date(timeIntervalSince1970: (minute + 60) * 60) : nil
                }
            ))
            .toggleStyle(.checkbox)
            if dueAt != nil {
                DatePicker("到期日期和时间", selection: Binding(
                    get: { dueAt ?? .now },
                    set: { dueAt = $0 }
                ), displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .environment(\.locale, NoteDate.locale)
                .accessibilityLabel("到期日期和时间")
            }
        }
    }
}
