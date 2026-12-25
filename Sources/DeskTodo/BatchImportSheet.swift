import SwiftUI
import TodoCore

struct BatchImportSheet: View {
    let save: ([ImportedTask]) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var input: String = ""
    @ViewState private var mode: Mode = .lines
    @ViewState private var candidates: [Candidate] = []
    @ViewState private var hasParsed: Bool = false
    @ViewState private var isParsing: Bool = false
    @ViewState private var parsingWithModel: Bool = false
    @ViewState private var parseError: String? = nil
    @ViewState private var selectedOwner: String? = nil
    @ViewState private var showingSettings: Bool = false
    @ViewState private var modelHost: String = ModelPreferences.baseURL
    @FocusState private var inputFocused: Bool

    private enum Mode: String, CaseIterable {
        case lines = "逐行导入"
        case smart = "智能解析"
    }

    var body: some View {
        let tasks = mode == .lines ? ImportedTask.parse(input) : visibleCandidates.compactMap(\.importedTask)

        VStack(alignment: .leading, spacing: 12) {
            Text("批量导入")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Picker("导入方式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isParsing)

            Text(mode == .lines ? "每行一条任务，支持普通文本和 Markdown 勾选清单。"
                 : "粘贴会议纪要或长文本，提取待办和文中写明的到期时间。")
                .font(.system(size: 12))
                .foregroundStyle(NotePalette.quiet)
            TextEditor(text: $input)
                .font(.system(size: 13))
                .focused($inputFocused)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: mode == .smart && hasParsed && !candidates.isEmpty ? 92 : 146)
                .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(NotePalette.line) }
                .accessibilityLabel("待导入的文本")
                .disabled(isParsing)
                .onChange(of: input) { _ in
                    hasParsed = false
                    candidates = []
                    selectedOwner = nil
                    parseError = nil
                }

            if mode == .smart {
                smartPreview
            } else {
                let completed = tasks.filter(\.isCompleted).count
                Text("待完成 \(tasks.count - completed) 条 · 已完成 \(completed) 条")
                    .font(.system(size: 12, weight: .medium))
                Text("创建时间按导入时刻记录，已勾选项也用该时刻作为完成时间。")
                    .font(.system(size: 11))
                    .foregroundStyle(NotePalette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("导入 \(tasks.count) 条") { save(tasks) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(tasks.isEmpty || isParsing)
            }
        }
        .padding(21)
        .frame(width: 398)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
        .onAppear {
            inputFocused = true
            refreshModelHost()
        }
    }

    private var visibleCandidates: [Candidate] {
        candidates.filter(matchesOwner)
    }

    private var availableOwners: [String] {
        Set(candidates.compactMap(\.owner)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var canParse: Bool {
        !isParsing && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var smartPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("本机提取") { extract(useModel: false) }.disabled(!canParse)
                Button("用模型解析") { extract(useModel: true) }.disabled(!canParse)
                Spacer(minLength: 0)
                Button("模型配置…") { showingSettings = true }
                    .disabled(isParsing)
                    .popover(isPresented: $showingSettings) {
                        ModelImportSettings {
                            refreshModelHost()
                            showingSettings = false
                        }
                    }
            }
            Text("用模型解析会将原文发送至 \(modelHost)。")
                .font(.system(size: 11))
                .foregroundStyle(NotePalette.quiet)

            if isParsing {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text(parsingWithModel ? "正在等待模型返回…" : "正在本机解析…")
                        .font(.system(size: 11))
                }
                .foregroundStyle(NotePalette.quiet)
            }
            if let parseError {
                Text(parseError).font(.system(size: 11)).foregroundStyle(.red)
            }
            if hasParsed {
                if candidates.isEmpty {
                    Text("暂无可导入的待办。")
                        .font(.system(size: 12))
                        .foregroundStyle(NotePalette.quiet)
                } else {
                    if !availableOwners.isEmpty {
                        Picker("负责人", selection: $selectedOwner) {
                            Text("全部负责人").tag(nil as String?)
                            ForEach(availableOwners, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .font(.system(size: 12))
                    }
                    Text("只写日期时按当天 23:59。导入前可修改。")
                        .font(.system(size: 11))
                        .foregroundStyle(NotePalette.quiet)
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach($candidates) { $candidate in
                                if matchesOwner(candidate) {
                                    CandidateRow(candidate: $candidate) {
                                        let id = candidate.id
                                        candidates.removeAll { $0.id == id }
                                        if let selectedOwner, !availableOwners.contains(selectedOwner) {
                                            self.selectedOwner = nil
                                        }
                                    }
                                    NoteRule()
                                }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(visibleCandidates.count) * 65, 175))
                    .disabled(isParsing)
                }
            }
        }
    }

    private func matchesOwner(_ candidate: Candidate) -> Bool {
        selectedOwner.map { candidate.owner == $0 } ?? true
    }

    private func refreshModelHost() {
        modelHost = (try? ModelPreferences.configuration().baseURL.host) ?? "配置的接口"
    }

    private func extract(useModel: Bool) {
        let source = input
        let now = Date.now
        let zone = TimeZone.current
        parseError = nil
        isParsing = true
        parsingWithModel = useModel
        Task {
            defer { isParsing = false }
            do {
                let result: [Candidate]
                if useModel {
                    let configuration = try ModelPreferences.configuration()
                    let key = try ModelPreferences.apiKey(for: configuration)
                    let rows = try await ModelImportClient(configuration: configuration)
                        .extract(source, apiKey: key, relativeTo: now, in: zone)
                    result = rows.map(Candidate.init)
                } else {
                    result = await Task.detached(priority: .userInitiated) {
                        if let table = ActionPlanParser.parse(source, relativeTo: now, in: zone) {
                            return table.map(Candidate.init)
                        }
                        return SmartTaskParser.parse(source, relativeTo: now, in: zone).map(Candidate.init)
                    }.value
                }
                selectedOwner = nil
                candidates = result
                hasParsed = true
            } catch {
                parseError = error.localizedDescription
            }
        }
    }
}

private struct Candidate: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var dueAt: Date?
    var isCompleted: Bool
    let system: String?
    let owner: String?
    let sourceDue: String?

    init(_ item: ActionPlanItem) {
        self.init(item.task, system: item.system, owner: item.owner, sourceDue: item.sourceDue)
    }

    init(_ task: ImportedTask) {
        self.init(task, system: nil, owner: nil, sourceDue: nil)
    }

    private init(_ task: ImportedTask, system: String?, owner: String?, sourceDue: String?) {
        title = task.title
        dueAt = task.dueAt
        isCompleted = task.isCompleted
        self.system = system
        self.owner = owner
        self.sourceDue = sourceDue
    }

    var importedTask: ImportedTask? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return ImportedTask(title: title, isCompleted: isCompleted, dueAt: dueAt)
    }
}

private struct CandidateRow: View {
    @Binding var candidate: Candidate
    let remove: () -> Void
    @ViewState private var editingDue: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                TextField("任务标题", text: $candidate.title)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Text(dueLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(NotePalette.quiet)
                let details = [
                    candidate.system,
                    candidate.owner,
                    candidate.sourceDue.map { "原文 \($0)" }
                ].compactMap { $0 }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details)
                        .font(.system(size: 10))
                        .foregroundStyle(NotePalette.quiet)
                        .lineLimit(1)
                }
            }
            Button {
                editingDue = true
            } label: {
                Image(systemName: "calendar").frame(width: 20, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑到期时间")
            .help("编辑到期时间")
            .popover(isPresented: $editingDue) {
                VStack(alignment: .leading, spacing: 10) {
                    TaskDuePicker(dueAt: $candidate.dueAt)
                    Button("完成") { editingDue = false }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(14)
                .frame(width: 270)
            }
            Button(action: remove) {
                Image(systemName: "xmark").frame(width: 20, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("从导入列表移除")
            .help("从导入列表移除")
        }
    }

    private var dueLabel: String {
        guard let date = candidate.dueAt else { return "未指定到期时间" }
        let stamp = "到期 \(date.formatted(NoteDate.stamp))"
        return date < .now ? stamp + " · 已过期" : stamp
    }

}
