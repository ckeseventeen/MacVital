import SwiftUI
import MacVitalKit

/// The undo surface. Everything the app has removed is here until the
/// retention window closes, with the rule and the explanation that justified
/// each removal still attached — so "why is this gone?" is answerable a week
/// later, which is when the question actually gets asked.
struct QuarantineView: View {
    enum Tab: String, CaseIterable, Identifiable, Sendable {
        case items
        case history

        var id: String { rawValue }
        var title: String { self == .items ? "隔离中" : "操作历史" }
    }

    @Binding var isPresented: Bool
    @State private var model: QuarantineViewModel
    @State private var tab: Tab
    @State private var confirmPurgeAll = false
    /// The record a single "delete now" is waiting on. Permanent deletion is
    /// the one thing this sheet does that cannot be undone, and the row
    /// button used to do it on the first click while emptying the whole
    /// quarantine asked first — the same act, one confirmed and one not.
    @State private var pendingPurge: QuarantineRecord?
    @State private var confirmDiscardOrphans = false

    /// The environment is passed explicitly rather than read from
    /// `@EnvironmentObject`, because the view model has to be constructed with
    /// it at `init` time and environment objects are not available that early.
    init(isPresented: Binding<Bool>, environment: AppEnvironment, initialTab: Tab = .items) {
        _isPresented = isPresented
        _model = State(initialValue: QuarantineViewModel(environment: environment))
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .padding(.vertical, 8)
            Divider()

            if tab == .items {
                itemsContent
            } else {
                historyContent
            }

            Divider()
            footer
        }
        .frame(minWidth: 620, idealWidth: 720, minHeight: 420, idealHeight: 520)
        .task { await model.reload() }
        .alert(
            "操作失败",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog(
            "立即永久删除隔离区中的全部内容？",
            isPresented: $confirmPurgeAll,
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                Task { await model.purgeAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销，共 \(model.records.count) 项、\(ByteFormat.string(model.totalBytes))。")
        }
        .confirmationDialog(
            "永久删除「\(pendingPurge?.displayName ?? "")」？",
            isPresented: Binding(get: { pendingPurge != nil }, set: { if !$0 { pendingPurge = nil } }),
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                guard let record = pendingPurge else { return }
                pendingPurge = nil
                Task { await model.purge(record) }
            }
            Button("取消", role: .cancel) { pendingPurge = nil }
        } message: {
            Text("此操作不可撤销。不删的话它会在保留期满后自动清除（\(pendingPurge?.remainingDescription() ?? "即将清除")），期间随时可以还原。")
        }
        .confirmationDialog(
            "永久删除 \(model.orphans.count) 个无主容器？",
            isPresented: $confirmDiscardOrphans,
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                Task { await model.discardOrphans() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其中 \(model.orphansWithContent) 个装着文件，共 \(ByteFormat.string(model.orphanBytes))。"
                 + "它们没有记录，删了无法还原；不确定的话先「在访达中显示」看一眼。")
        }
    }

    @ViewBuilder
    private var itemsContent: some View {
        if case .manifestCorrupted(let reason, let backupPath) = model.health {
            corruptedState(reason: reason, backupPath: backupPath)
        } else {
            if !model.orphans.isEmpty {
                orphanBanner
                Divider()
            }
            if model.records.isEmpty {
                emptyState
            } else {
                list
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("隔离区")
                    .font(.title3.weight(.semibold))
                if model.isManifestCorrupted {
                    Text("清单损坏 · 已暂停写入以保护既有隔离文件")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("\(model.records.count) 项 · \(ByteFormat.string(model.totalBytes))，到期后自动清除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("完成") { isPresented = false }
                .keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    private func corruptedState(reason: String, backupPath: String?) -> some View {
        ContentUnavailableView {
            Label("隔离区清单损坏", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } description: {
            VStack(spacing: 6) {
                Text("已停止写入与自动清扫，避免覆盖或丢弃既有隔离文件。")
                Text("原因：\(reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let backupPath {
                    Text("备份位置：\(PathRedaction.abbreviate(backupPath))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } actions: {
            Button("在访达中查看") { model.revealQuarantineFolder() }
            Button("重新检查") { Task { await model.reloadManifest() } }
                .buttonStyle(.borderedProminent)
        }
    }

    /// Orphans are not records, so they cannot be listed among them — none has
    /// an original path to go back to. One banner and one button is the whole
    /// interaction.
    private var orphanBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.folder")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("发现 \(model.orphans.count) 个无主容器（\(ByteFormat.string(model.orphanBytes))）")
                    .font(.callout.weight(.medium))
                Text(model.orphansWithContent > 0
                     ? "其中 \(model.orphansWithContent) 个装着文件。它们没有对应的记录，既不会出现在上面的列表里，也不会到期自动清除 —— 只能在这里删掉。"
                     : "都是空目录，早期版本搬运失败时留下的。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("在访达中显示") { model.revealOrphans() }
                .controlSize(.small)
            Button(model.isReaping ? "清理中…" : "清理…") {
                // Empty folders carry nothing to lose; only ask when there is
                // something inside.
                if model.orphansWithContent > 0 {
                    confirmDiscardOrphans = true
                } else {
                    Task { await model.discardOrphans() }
                }
            }
            .disabled(model.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("隔离区是空的", systemImage: "tray")
        } description: {
            Text("清理和卸载移走的文件会先放在这里，到期前随时可以还原。")
        }
    }

    private var list: some View {
        List(model.records) { record in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: record.category.symbolName)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(record.displayName)
                        .font(.callout.weight(.medium))
                    Text(record.abbreviatedOriginalPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text(record.aiSummary ?? record.rationale)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(ByteFormat.string(record.sizeBytes))
                        .font(.callout.monospacedDigit())
                    Text(record.remainingDescription())
                        .font(.caption2)
                        .foregroundStyle(record.daysRemaining <= 1 ? .orange : .secondary)
                }

                // A row that needs root on a build that can never reach root
                // gets an explanation and a way out, not two buttons that fail
                // identically every time they are pressed.
                if let blocker = model.blocker(for: record) {
                    VStack(alignment: .trailing, spacing: 4) {
                        Label(blocker.label, systemImage: blocker.symbolName)
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Button("在访达中显示") { model.revealInFinder(record) }
                            .controlSize(.small)
                    }
                    .help(blocker.help)
                } else {
                    HStack(spacing: 6) {
                        Button("还原") { Task { await model.restore(record) } }
                            .controlSize(.small)
                            .disabled(model.isBusy)
                        Menu {
                            Button("在访达中显示") { model.revealInFinder(record) }
                            Divider()
                            Button("立即删除…", role: .destructive) { pendingPurge = record }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(model.isBusy)
                        .accessibilityLabel("更多操作")
                    }
                }
            }
            .padding(.vertical, 4)
            .contextMenu {
                if model.blocker(for: record) == nil {
                    Button("还原") { Task { await model.restore(record) } }
                        .disabled(model.isBusy)
                }
                Button("在访达中显示") { model.revealInFinder(record) }
                if model.blocker(for: record) == nil {
                    Divider()
                    Button("立即删除…", role: .destructive) { pendingPurge = record }
                        .disabled(model.isBusy)
                }
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private var historyContent: some View {
        if model.historyEntries.isEmpty {
            ContentUnavailableView {
                Label("暂无操作历史", systemImage: "clock")
            } description: {
                Text("清理、卸载、停用启动项、还原和永久删除都会在这里保留脱敏记录。")
            }
        } else {
            List(model.historyEntries) { entry in
                DisclosureGroup {
                    if entry.items.isEmpty {
                        Text("无明细")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(entry.items.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("[\(item.outcome)] \(item.displayName)")
                                    .font(.caption.weight(.medium))
                                Text(item.redactedPath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                if let detail = item.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.kind.title)
                                .font(.callout.weight(.medium))
                            Text(RelativeDateFormat.string(entry.timestamp))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("成功 \(entry.succeededCount)"
                             + (entry.skippedCount > 0 ? " · 跳过/失败 \(entry.skippedCount)" : ""))
                            .font(.caption)
                            .foregroundStyle(entry.skippedCount > 0 ? .orange : .secondary)
                        Text(ByteFormat.string(entry.bytes))
                            .font(.callout.monospacedDigit())
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private var footer: some View {
        HStack {
            if tab == .items {
                Text("还原会把文件放回原位置；若原位置已有同名文件，操作会中止而不是覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空隔离区…", role: .destructive) { confirmPurgeAll = true }
                    .disabled(model.isManifestCorrupted || model.records.isEmpty || model.isBusy)
            } else {
                Text(model.statusMessage ?? "导出日志默认脱敏，不包含真实用户名。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("拷贝脱敏日志") { Task { await model.copyHistoryLog() } }
                    .disabled(model.historyEntries.isEmpty)
            }
        }
        .padding(12)
    }
}
