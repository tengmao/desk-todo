import SwiftUI
import TodoCore

struct TaskList: View {
    @ObservedObject var model: TaskModel
    @Binding var showTimestamps: Bool
    @Binding var draft: String
    @Binding var draftDueAt: Date?
    @ViewState private var editing: TodoTask? = nil
    @ViewState private var deleting: TodoTask? = nil
    @ViewState private var choosingDraftDue: Bool = false
    @ViewState private var showingImport: Bool = false
    @ViewState private var searchQuery: String = ""
    @FocusState private var composing: Bool
    @ViewState private var rowFrames: [UUID: CGRect] = [:]
    @GestureState private var drag: DragLocation?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                composer
                Button { showingImport = true } label: {
                    Label("批量导入", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 41)
                        .background(NotePalette.surface, in: RoundedRectangle(cornerRadius: 8))
                }
                    .buttonStyle(.plain)
                    .fixedSize()
            }
            .padding(.horizontal, 21)
            .padding(.top, 12)
            .padding(.bottom, 8)
            if !model.snapshot.pending.isEmpty || !model.snapshot.completed.isEmpty {
                searchBar
                    .padding(.horizontal, 21)
                    .padding(.bottom, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        pendingSection(now: context.date)
                    }
                    completedSection
                }
                .padding(.horizontal, 21)
                .padding(.bottom, 22)
            }
            .coordinateSpace(name: "task-list")
            .onPreferenceChange(PendingRowFrames.self) { rowFrames = $0 }
        }
        .sheet(isPresented: $showingImport) {
            BatchImportSheet { tasks in
                if model.importTasks(tasks) { showingImport = false }
            }
        }
        .sheet(item: $editing) { task in
            TaskEditSheet(task: task) { title, dueAt, notes, recurrence in
                if model.edit(task, title: title, dueAt: dueAt, notes: notes, recurrence: recurrence) {
                    editing = nil
                }
            }
        }
        .alert("移入回收站？", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { task in
            Button("取消", role: .cancel) {}
            Button("移入回收站", role: .destructive) { model.delete(task) }
        } message: { task in
            Text("「\(task.title)」会保留 30 天，可从回收站恢复任务和完成历史。")
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NotePalette.quiet)
                .accessibilityHidden(true)
            TextField("添加一条待办…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($composing)
                .onSubmit(add)
                .accessibilityIdentifier("new-task")
            Button {
                choosingDraftDue = true
            } label: {
                Image(systemName: "calendar")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 27, height: 28)
                    .foregroundStyle(draftDueAt == nil ? NotePalette.quiet : NotePalette.green)
                    .background(draftDueAt == nil ? .clear : NotePalette.line,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置新任务到期时间")
            .accessibilityValue(draftDueAt?.formatted(NoteDate.stamp) ?? "未设置")
            .help(draftDueAt?.formatted(NoteDate.stamp) ?? "设置到期时间")
            .popover(isPresented: $choosingDraftDue) {
                VStack(alignment: .leading, spacing: 12) {
                    TaskDuePicker(dueAt: $draftDueAt)
                    Button("完成") { choosingDraftDue = false }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(16)
                .frame(width: 275)
            }

            Button(action: add) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(isDraftBlank ? NotePalette.quiet : NotePalette.onAccent)
                    .background(isDraftBlank ? NotePalette.line : NotePalette.green,
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(isDraftBlank)
            .accessibilityLabel("添加任务")
            .help("添加任务")
        }
        .padding(.horizontal, 10)
        .frame(height: 43)
        .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(NotePalette.line) }
    }

    private var isDraftBlank: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        guard !isDraftBlank, model.add(draft, dueAt: draftDueAt) else { return }
        draft = ""
        draftDueAt = nil
        composing = true
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(NotePalette.quiet)
            TextField("搜索待办或备注…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .accessibilityLabel("搜索任务")
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(NotePalette.quiet)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(NotePalette.surface, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(NotePalette.line) }
    }

    private var normalizedSearch: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesSearch(_ task: TodoTask) -> Bool {
        let query = normalizedSearch
        guard !query.isEmpty else { return true }
        return task.title.localizedCaseInsensitiveContains(query) ||
            (task.notes?.localizedCaseInsensitiveContains(query) ?? false)
    }

    private func pendingSection(now: Date) -> some View {
        let filtered = model.snapshot.pending.filter(matchesSearch)
        let allowDrag = normalizedSearch.isEmpty
        let deadlineCounts = Dictionary(grouping: filtered, by: \.dueAt).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel(title: "待完成", count: filtered.count)
                Spacer()
                Toggle("显示时间", isOn: $showTimestamps)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(NotePalette.quiet)
                    .help("显示任务的创建时间与完成时间")
            }
            .padding(.bottom, 7)
            if filtered.isEmpty {
                Text(normalizedSearch.isEmpty ? "暂无待办" : "没有匹配的待办")
                    .font(.system(size: 13))
                    .foregroundStyle(NotePalette.quiet)
                    .padding(.vertical, 14)
            }
            ForEach(TaskDateGroup.sections(tasks: filtered, now: now)) { section in
                HStack(spacing: 7) {
                    if section.group == .overdue {
                        Image(systemName: "exclamationmark.circle")
                    }
                    Text(section.group.rawValue)
                        .accessibilityAddTraits(.isHeader)
                    Text(section.tasks.count.formatted())
                        .monospacedDigit()
                        .opacity(0.75)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(section.group == .overdue ? NotePalette.overdue : NotePalette.quiet)
                .padding(.top, 11)
                .padding(.bottom, 5)
                .accessibilityElement(children: .combine)

                ForEach(section.tasks) { task in
                    let canDrag = allowDrag && deadlineCounts[task.dueAt, default: 0] > 1
                    TaskRow(task: task, showTimestamps: showTimestamps, copied: model.copiedTaskID == task.id,
                            drag: canDrag ? dragGesture(for: task.id) : nil,
                            toggle: { model.toggle(task) }, copy: { model.copyTask(task) },
                            edit: { edit(task) }, now: now)
                        .background(dropTarget == task.id ? NotePalette.line : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: PendingRowFrames.self,
                                                       value: [task.id: proxy.frame(in: .named("task-list"))])
                            }
                        }
                        .contextMenu {
                            Button("复制任务内容") { model.copyTask(task) }
                            Button("编辑任务") { edit(task) }
                            if allowDrag, let adjacent = adjacentTask(to: task, offset: -1) {
                                Button("上移") { model.move(task.id, onto: adjacent.id) }
                            }
                            if allowDrag, let adjacent = adjacentTask(to: task, offset: 1) {
                                Button("下移") { model.move(task.id, onto: adjacent.id) }
                            }
                            Divider()
                            Button("移入回收站", role: .destructive) { deleting = task }
                        }
                    NoteRule()
                }
            }
        }
    }

    private var completedSection: some View {
        let filtered = model.snapshot.completed.filter(matchesSearch)
        return VStack(alignment: .leading, spacing: 0) {
            SectionLabel(title: "已完成", count: filtered.count)
                .padding(.top, 18)
                .padding(.bottom, 7)
            if filtered.isEmpty {
                Text(normalizedSearch.isEmpty ? "暂无已完成任务" : "没有匹配的已完成任务")
                    .font(.system(size: 13))
                    .foregroundStyle(NotePalette.quiet)
                    .padding(.vertical, 14)
            }
            ForEach(filtered) { task in
                TaskRow(task: task, showTimestamps: showTimestamps, copied: model.copiedTaskID == task.id,
                        drag: nil, toggle: { model.toggle(task) }, copy: { model.copyTask(task) },
                        edit: { edit(task) })
                    .contextMenu {
                        Button("复制任务内容") { model.copyTask(task) }
                        Button("编辑任务") { edit(task) }
                        Divider()
                        Button("移入回收站", role: .destructive) { deleting = task }
                    }
                NoteRule()
            }
        }
    }

    private var dropTarget: UUID? {
        drag.flatMap(target)
    }

    private func target(_ drag: DragLocation) -> UUID? {
        let tasks = model.snapshot.pending
        guard let source = tasks.first(where: { $0.id == drag.source }) else { return nil }
        return tasks.first { task in
            task.id != source.id && task.dueAt == source.dueAt && rowFrames[task.id]?.contains(drag.point) == true
        }?.id
    }

    private func dragGesture(for id: UUID) -> AnyGesture<DragGesture.Value> {
        AnyGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("task-list"))
            .updating($drag) { value, state, _ in
                state = DragLocation(source: id, point: value.location)
            }
            .onEnded { value in
                if let destination = target(DragLocation(source: id, point: value.location)) {
                    model.move(id, onto: destination)
                }
            })
    }

    private func adjacentTask(to task: TodoTask, offset: Int) -> TodoTask? {
        let tasks = model.snapshot.pending
        guard let index = tasks.firstIndex(where: { $0.id == task.id }),
              tasks.indices.contains(index + offset),
              tasks[index + offset].dueAt == task.dueAt else { return nil }
        return tasks[index + offset]
    }

    private func edit(_ task: TodoTask) {
        editing = task
    }
}

private struct DragLocation {
    let source: UUID
    let point: CGPoint
}

private struct PendingRowFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct TaskRow: View {
    let task: TodoTask
    let showTimestamps: Bool
    let copied: Bool
    let drag: AnyGesture<DragGesture.Value>?
    let toggle: () -> Void
    let copy: () -> Void
    let edit: () -> Void
    var now: Date = .now

    var body: some View {
        let done = task.completedAt != nil
        HStack(alignment: .top, spacing: 10) {
            Button(action: toggle) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(done ? NotePalette.green : .clear)
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(NotePalette.green.opacity(done ? 0 : 0.55), lineWidth: 1.2)
                    if done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(NotePalette.onAccent)
                    }
                }
                .frame(width: 18, height: 18)
                .padding(4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "恢复待办：\(task.title)" : "完成：\(task.title)")
            .help(done ? "恢复待办" : "标记完成")

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(.system(size: 15, weight: .medium))
                    .strikethrough(done)
                    .foregroundStyle(done ? NotePalette.quiet : NotePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let notes = task.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 12))
                        .foregroundStyle(NotePalette.quiet)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if task.dueAt != nil || task.recurrence != nil {
                    HStack(spacing: 10) {
                        if let dueAt = task.dueAt {
                            let overdue = !done && dueAt <= now
                            Label("\(overdue ? "已逾期" : "到期") \(dueAt.formatted(NoteDate.stamp))",
                                  systemImage: overdue ? "exclamationmark.circle" : "calendar")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(overdue ? NotePalette.overdue : NotePalette.green)
                        }
                        if let rule = task.recurrence {
                            Label(rule.label, systemImage: "repeat")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(NotePalette.quiet)
                        }
                    }
                }

                if showTimestamps {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("创建于 \(task.createdAt.formatted(NoteDate.stamp))")
                        if let completedAt = task.completedAt {
                            Text("完成于 \(completedAt.formatted(NoteDate.stamp))")
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotePalette.quiet)
                }
            }
            .padding(.top, 3)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12.5))
                    .foregroundStyle(copied ? NotePalette.green : NotePalette.quiet)
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(copied ? "已复制" : "复制任务标题和备注")
            .accessibilityLabel(copied ? "已复制：\(task.title)" : "复制：\(task.title)")

            Button(action: edit) {
                Image(systemName: "pencil")
                    .font(.system(size: 13))
                    .foregroundStyle(NotePalette.quiet)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("编辑任务")
            .accessibilityLabel("编辑：\(task.title)")

            if let drag {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13))
                    .foregroundStyle(NotePalette.quiet)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .gesture(drag)
                    .help("拖动调整待办顺序")
                    .accessibilityLabel("拖动调整顺序")
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct SectionLabel: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(count.formatted())
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(NotePalette.quiet)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(NotePalette.surface, in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }
}

struct NoteRule: View {
    var body: some View {
        Rectangle().fill(NotePalette.line).frame(height: 1)
            .accessibilityHidden(true)
    }
}
