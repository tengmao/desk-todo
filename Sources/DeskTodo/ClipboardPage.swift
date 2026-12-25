import AppKit
import SwiftUI
import TodoCore

struct ClipboardPage: View {
    @ObservedObject var controller: ClipboardController
    let createTask: (String) -> Void

    @ViewState private var query = ""
    @ViewState private var filter: Filter = .all
    @ViewState private var confirmingClear = false
    @ViewState private var previewingImage: ClipboardEntry?

    private enum Filter: String, CaseIterable {
        case all = "全部"
        case pinned = "已置顶"
        case images = "图片"
    }

    var body: some View {
        let visible = filteredEntries
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, 21)
                .padding(.top, 12)
                .padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if controller.entries.isEmpty {
                        emptyView(icon: "doc.on.clipboard",
                                  title: controller.enabled ? "还没有剪贴板记录" : "剪贴板监听已暂停",
                                  subtitle: controller.enabled
                                    ? "复制文字或图片后会自动记录在这里，仅保存在本机。"
                                    : "打开上方「监听」开关即可开始记录复制的内容。")
                    } else if visible.isEmpty {
                        emptyView(icon: "magnifyingglass",
                                  title: "没有匹配的剪贴板记录",
                                  subtitle: "试试其他关键词或切换筛选条件。")
                    } else {
                        ForEach(visible) { entry in
                            ClipboardRow(entry: entry,
                                         copied: controller.copiedID == entry.id,
                                         thumbnail: controller.thumbnail(for: entry),
                                         pixelSize: controller.pixelSize(for: entry),
                                         copy: { controller.copy(entry) },
                                         togglePin: { controller.togglePin(entry) },
                                         addToTodo: entry.kind == .text ? {
                                             if let text = entry.text { createTask(firstTaskLine(from: text)) }
                                         } : nil,
                                         previewImage: entry.kind == .image ? { previewingImage = entry } : nil,
                                         delete: { controller.delete(entry) })
                        }
                    }
                }
                .padding(.horizontal, 21)
                .padding(.bottom, 22)
            }
        }
        .sheet(item: $previewingImage) { entry in
            VStack(spacing: 12) {
                HStack {
                    Text(entry.sourceApp ?? "剪贴板图片")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button(controller.copiedID == entry.id ? "已复制" : "复制图片") {
                        controller.copy(entry)
                    }
                    Button("关闭") { previewingImage = nil }
                }
                if let img = controller.fullImage(for: entry) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text("无法加载图片").foregroundStyle(NotePalette.quiet)
                }
            }
            .padding(16)
            .frame(width: 560, height: 420)
            .background(NotePalette.paper)
            .foregroundStyle(NotePalette.ink)
        }
        .alert("清空未置顶的剪贴板记录？", isPresented: $confirmingClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { controller.clearUnpinned() }
        } message: {
            Text("已置顶的内容会保留，其余记录和缓存图片将被永久移除。")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotePalette.quiet)
                    TextField("搜索剪贴板或来源应用…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .accessibilityLabel("搜索剪贴板")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(NotePalette.quiet)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(NotePalette.line) }

                Button {
                    controller.enabled.toggle()
                } label: {
                    Label(controller.enabled ? "监听中" : "已暂停",
                          systemImage: controller.enabled ? "record.circle" : "pause.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 32)
                        .background(controller.enabled ? NotePalette.surface : NotePalette.line,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(controller.enabled ? NotePalette.green : NotePalette.quiet)
                }
                .buttonStyle(.plain)
                .help(controller.enabled ? "点击暂停记录剪贴板" : "点击恢复记录剪贴板")
            }

            HStack(spacing: 6) {
                ForEach(Filter.allCases, id: \.self) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 11, weight: filter == item ? .semibold : .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(filter == item ? NotePalette.green : NotePalette.surface,
                                        in: Capsule())
                            .foregroundStyle(filter == item ? NotePalette.onAccent : NotePalette.quiet)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(filteredEntries.count) 条")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(NotePalette.quiet)
                if controller.entries.contains(where: { !$0.pinned }) {
                    Button("清空") { confirmingClear = true }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(NotePalette.overdue)
                        .help("清空未置顶的剪贴板记录")
                }
            }
        }
    }

    private var filteredEntries: [ClipboardEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return controller.entries.filter { entry in
            switch filter {
            case .all: break
            case .pinned: if !entry.pinned { return false }
            case .images: if entry.kind != .image { return false }
            }
            guard !needle.isEmpty else { return true }
            if let text = entry.text, text.localizedCaseInsensitiveContains(needle) { return true }
            if let app = entry.sourceApp, app.localizedCaseInsensitiveContains(needle) { return true }
            return false
        }
    }

    private func firstTaskLine(from text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let singleLine = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? cleaned
        return String(singleLine.prefix(200))
    }

    private func emptyView(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(NotePalette.green)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(NotePalette.quiet)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

private struct ClipboardRow: View {
    let entry: ClipboardEntry
    let copied: Bool
    let thumbnail: NSImage?
    let pixelSize: (Int, Int)?
    let copy: () -> Void
    let togglePin: () -> Void
    let addToTodo: (() -> Void)?
    let previewImage: (() -> Void)?
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: copy) {
                Group {
                    if entry.kind == .image {
                        HStack(spacing: 10) {
                            if let thumbnail {
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 160, maxHeight: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                Label("图片不可用", systemImage: "photo")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(NotePalette.quiet)
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        Text(entry.text ?? "")
                            .font(.system(size: 13))
                            .foregroundStyle(NotePalette.ink)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击重新复制到剪贴板")

            HStack(spacing: 8) {
                if entry.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(NotePalette.green)
                }
                if let app = entry.sourceApp, !app.isEmpty {
                    Text(app)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(NotePalette.quiet)
                }
                Text(entry.updatedAt.formatted(NoteDate.stamp))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(NotePalette.quiet)
                if let text = entry.text {
                    Text("\(text.count) 字")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(NotePalette.quiet)
                } else if let (width, height) = pixelSize {
                    Text("\(width)×\(height)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(NotePalette.quiet)
                }
                Spacer(minLength: 4)
                if let previewImage {
                    Button(action: previewImage) {
                        Image(systemName: "eye")
                            .font(.system(size: 11.5))
                            .foregroundStyle(NotePalette.quiet)
                    }
                    .buttonStyle(.borderless)
                    .help("查看大图")
                    .accessibilityLabel("查看大图")
                }
                Button(action: copy) {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copied ? NotePalette.green : NotePalette.quiet)
                }
                .buttonStyle(.borderless)
                if let addToTodo {
                    Button(action: addToTodo) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(NotePalette.quiet)
                    }
                    .buttonStyle(.borderless)
                    .help("转为待办任务")
                    .accessibilityLabel("转为待办任务")
                }
                Button(action: togglePin) {
                    Image(systemName: entry.pinned ? "pin.slash" : "pin")
                        .font(.system(size: 11.5))
                        .foregroundStyle(entry.pinned ? NotePalette.green : NotePalette.quiet)
                }
                .buttonStyle(.borderless)
                .help(entry.pinned ? "取消置顶" : "置顶保留")
                .accessibilityLabel(entry.pinned ? "取消置顶" : "置顶")
                Button(action: delete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotePalette.quiet)
                }
                .buttonStyle(.borderless)
                .help("删除此条记录")
                .accessibilityLabel("删除剪贴板记录")
            }
        }
        .padding(11)
        .background(NotePalette.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(entry.pinned ? NotePalette.green.opacity(0.45) : NotePalette.line)
        }
    }
}
