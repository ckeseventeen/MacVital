import SwiftUI
import MacVitalKit

/// The scan flow: scan from the toolbar, review in a table, act from the bar at
/// the bottom.
///
/// The page used to carry its own title block, a summary card built around a
/// large ring, and the scan button inside the content. A Mac window already
/// has a place for each of those — the title and subtitle in the toolbar, the
/// commands on the toolbar, the summary next to the action it summarises — so
/// they moved there, and the table got the space back.
struct JunkCleanerPage: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ScanViewModel.self) private var model

    @State private var searchText = ""
    @State private var sortOrder = [KeyPathComparator(\Finding.item.sizeBytes, order: .reverse)]
    @State private var rowSelection = Set<Finding.ID>()
    @State private var confirmingSelectAll = false
    @State private var confirmingFilteredCleanup = false
    @State private var showingSkipped = false
    @Environment(\.undoManager) private var undoManager
    /// Closed until asked for, as in Finder and Mail: open, it takes a third
    /// of a default-sized window to say "select something", and the table
    /// already carries what most rows need in its 说明 column and tooltips.
    @SceneStorage("junk.showInspector") private var showInspector = false
    @SceneStorage("junk.groupDuplicates") private var groupDuplicates = true

    private struct FilterKey: Equatable {
        let findingsRevision: Int
        let isScanning: Bool
        let categoryFilter: ScanCategory?
        let trimmedQuery: String
        let sortOrder: [KeyPathComparator<Finding>]
    }

    private struct SelectionSummary {
        let visibleCount: Int
        let visibleBytes: Int64
        let hiddenCount: Int
        let hiddenBytes: Int64
        let totalCount: Int
        let totalBytes: Int64
        let totalPrivilegedCount: Int
        let visiblePrivilegedCount: Int
    }

    @State private var cachedFilterKey: FilterKey?
    @State private var cachedVisibleRows: [Finding] = []
    @State private var cachedVisibleIDs: Set<Finding.ID> = []

    var body: some View {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespaces)
        let filterKey = FilterKey(
            findingsRevision: model.findingsRevision,
            isScanning: model.isScanning,
            categoryFilter: model.categoryFilter,
            trimmedQuery: trimmedQuery,
            sortOrder: sortOrder
        )
        let hasValidCache = cachedFilterKey == filterKey
        let visibleRows = hasValidCache
            ? cachedVisibleRows
            : ((model.isScanning || model.findings.isEmpty) ? [] : computeDisplayedFindings(query: trimmedQuery))
        let visibleIDs = hasValidCache ? cachedVisibleIDs : Set(visibleRows.map(\.id))
        let summary = computeSelectionSummary(visibleIDs: visibleIDs)
        let hasActiveFilter = model.categoryFilter != nil || !trimmedQuery.isEmpty

        content(
            rows: visibleRows,
            visibleIDs: visibleIDs,
            summary: summary,
            trimmedQuery: trimmedQuery,
            hasActiveFilter: hasActiveFilter
        )
        .overlay(alignment: .top) { ToastOverlay() }
        .permissionBannerInset()
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索名称、类别或路径")
        .inspector(isPresented: inspectorBinding) {
            inspector
                .inspectorColumnWidth(min: 240, ideal: 280, max: 420)
        }
        .onChange(of: rowSelection) { _, ids in
            model.selectedFindingID = ids.count == 1 ? ids.first : nil
        }
        .onChange(of: filterKey, initial: true) { oldValue, newValue in
            let rows = (newValue.isScanning || model.findings.isEmpty)
                ? []
                : computeDisplayedFindings(query: newValue.trimmedQuery)
            let ids = Set(rows.map(\.id))
            cachedFilterKey = newValue
            cachedVisibleRows = rows
            cachedVisibleIDs = ids
            pruneRowSelection(validIDs: ids)
            if oldValue.categoryFilter != newValue.categoryFilter
                || oldValue.trimmedQuery != newValue.trimmedQuery {
                model.dismissLastSummary()
            }
        }
        .confirmationDialog(
            "全选所有可清理项目？",
            isPresented: $confirmingSelectAll,
            titleVisibility: .visible
        ) {
            Button("全选 \(model.selectableCount) 项") { model.selectEverySelectable() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会同时勾选 \(explicitCategoryNames)。请确认这些文件确实可以清理；被安全规则锁定的项目不会被选中。")
        }
        .confirmationDialog(
            filteredCleanupDialogTitle(trimmedQuery: trimmedQuery),
            isPresented: $confirmingFilteredCleanup,
            titleVisibility: .visible
        ) {
            if summary.visibleCount > 0 {
                Button("仅移入\(scopedCleanupLabel(trimmedQuery: trimmedQuery))的 \(summary.visibleCount) 项（\(ByteFormat.string(summary.visibleBytes))）") {
                    Task { await model.performCleanup(onlyIDs: visibleIDs) }
                }
            }
            Button("移入全部已选 \(summary.totalCount) 项（\(ByteFormat.string(summary.totalBytes))）") {
                Task { await model.performCleanup() }
            }
            Button("显示全部项目") {
                model.categoryFilter = nil
                searchText = ""
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(filteredCleanupDialogMessage(summary: summary))
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(
        rows: [Finding],
        visibleIDs: Set<Finding.ID>,
        summary: SelectionSummary,
        trimmedQuery: String,
        hasActiveFilter: Bool
    ) -> some View {
        if model.isScanning {
            scanningState
        } else if model.findings.isEmpty {
            if let cleanupSummary = model.lastSummary {
                // Everything on the list went. The result and the way back
                // stay on screen instead of an empty "nothing found".
                ContentUnavailableView {
                    Label("已移入隔离区 \(ByteFormat.string(cleanupSummary.quarantinedBytes))", systemImage: "checkmark.circle")
                } description: {
                    Text("\(cleanupSummary.removedCount) 项，\(environment.settings.retentionDays) 天后自动删除，届时才真正释放空间。")
                } actions: {
                    undoButton
                    Button("重新扫描") { Task { await model.startScan() } }
                }
            } else if model.phase == .results {
                if !model.scanWarnings.isEmpty {
                    let title = model.scanWarnings.contains { $0.contains("权限") }
                        ? "部分目录因权限受限未扫描"
                        : "扫描未完整完成"
                    ContentUnavailableView {
                        Label(title, systemImage: "exclamationmark.triangle.fill")
                    } description: {
                        Text(model.scanWarnings.joined(separator: "\n"))
                    } actions: {
                        Button("重新扫描") { Task { await model.startScan() } }
                    }
                } else {
                    ContentUnavailableView {
                        Label("没有发现可清理的内容", systemImage: "checkmark.seal")
                    } description: {
                        Text("这次扫描的范围里没有找到符合清理规则的项目。")
                    } actions: {
                        Button("重新扫描") { Task { await model.startScan() } }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("还没有扫描过", systemImage: "sparkle.magnifyingglass")
                } description: {
                    Text("扫描只读取文件信息，不会改动任何东西。")
                } actions: {
                    Button("开始扫描") { Task { await model.startScan() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        } else {
            VStack(spacing: 0) {
                if !model.scanWarnings.isEmpty {
                    warnings
                    Divider()
                }
                categoryFilterStrip
                Divider()
                if rows.isEmpty {
                    if let activeFilter = model.categoryFilter, !trimmedQuery.isEmpty {
                        ContentUnavailableView {
                            Label("「\(activeFilter.title)」下未找到「\(trimmedQuery)」", systemImage: "magnifyingglass")
                        } description: {
                            Text("当前类别筛选下没有匹配项目，可以切换到全部类别或清空搜索条件。")
                        } actions: {
                            Button("在全部类别中搜索") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    model.categoryFilter = nil
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("清空搜索") {
                                searchText = ""
                            }
                        }
                    } else if let activeFilter = model.categoryFilter, trimmedQuery.isEmpty {
                        ContentUnavailableView {
                            Label("「\(activeFilter.title)」下暂无项目", systemImage: activeFilter.symbolName)
                        } description: {
                            Text("该类别下的项目可能已移入隔离区，或未在本次扫描中命中。")
                        } actions: {
                            Button("显示全部类别") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    model.categoryFilter = nil
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                } else if model.categoryFilter == .duplicateFiles && groupDuplicates {
                    DuplicateGroupsView(
                        findings: rows,
                        rowSelection: $rowSelection
                    )
                } else {
                    FindingsTable(
                        findings: rows,
                        sortOrder: $sortOrder,
                        rowSelection: $rowSelection
                    )
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar(
                    visibleIDs: visibleIDs,
                    summary: summary,
                    trimmedQuery: trimmedQuery,
                    hasActiveFilter: hasActiveFilter
                )
            }
        }
    }

    private var categoryFilterStrip: some View {
        let barSegments = model.proportionSegments
        let presentCategories = model.categorySummaries

        return VStack(alignment: .leading, spacing: 8) {
            if !barSegments.isEmpty {
                CategoryProportionBar(
                    segments: barSegments,
                    height: 6,
                    highlightedCategory: model.categoryFilter
                )
            }
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryFilterChip(
                            title: "全部",
                            detail: "\(model.findings.count)",
                            tint: Theme.accent,
                            isActive: model.categoryFilter == nil
                        ) {
                            model.categoryFilter = nil
                        }
                        ForEach(presentCategories) { entry in
                            let detail = entry.selectableBytes > 0
                                ? ByteFormat.compact(entry.selectableBytes)
                                : "\(entry.totalCount) 项"
                            categoryFilterChip(
                                title: entry.category.title,
                                detail: detail,
                                tint: entry.category.tint,
                                isActive: model.categoryFilter == entry.category
                            ) {
                                model.categoryFilter = model.categoryFilter == entry.category ? nil : entry.category
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }

                if model.categoryFilter == .duplicateFiles {
                    Picker("", selection: $groupDuplicates) {
                        Text("分组").tag(true)
                        Text("表格").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 108)
                    .controlSize(.small)
                    .help("在重复文件分组视图和明细表格之间切换")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func categoryFilterChip(
        title: String,
        detail: String,
        tint: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                action()
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isActive ? Color.white.opacity(0.92) : tint)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.caption.weight(isActive ? .semibold : .medium))
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isActive ? Color.white.opacity(0.86) : Color.secondary)
            }
            .foregroundStyle(isActive ? Color.white : Theme.label)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                if isActive {
                    Capsule().fill(tint)
                } else {
                    Capsule().fill(Theme.well)
                }
            }
            .overlay(
                Capsule().strokeBorder(isActive ? Color.white.opacity(0.18) : Theme.separator.opacity(0.6), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private var scanningState: some View {
        VStack(spacing: 14) {
            ProgressView(value: model.progressFraction) {
                Text("正在扫描")
                    .font(.headline)
            } currentValueLabel: {
                Text(model.progressText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 360)
            Button("停止") { model.cancelScan() }
                .keyboardShortcut(.cancelAction)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var warnings: some View {
        Label {
            Text("部分扫描未完成，结果不完整：\n" + model.scanWarnings.joined(separator: "\n"))
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.callout)
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Filtering

    /// Category filter, then search, then the table's sort order — so sorting
    /// never has to look at rows that will not be shown.
    private func computeDisplayedFindings(query: String) -> [Finding] {
        let byCategory = model.categoryFilter.map { category in
            model.findings.filter { $0.item.category == category }
        } ?? model.findings
        let visible = query.isEmpty ? byCategory : byCategory.filter { finding in
            finding.item.displayName.localizedStandardContains(query)
                || finding.item.path.localizedStandardContains(query)
                || finding.item.category.title.localizedStandardContains(query)
                || (finding.item.ownerHint?.label?.localizedStandardContains(query) ?? false)
                || (finding.assessment?.attribution?.localizedStandardContains(query) ?? false)
        }
        return visible.sorted(using: sortOrder)
    }

    private func computeSelectionSummary(visibleIDs: Set<Finding.ID>) -> SelectionSummary {
        var visibleCount = 0
        var visibleBytes: Int64 = 0
        var hiddenCount = 0
        var hiddenBytes: Int64 = 0
        var totalPrivilegedCount = 0
        var visiblePrivilegedCount = 0

        for finding in model.findings where model.selection.contains(finding.id) {
            let isPrivileged = finding.decision.admission == .allowWithPrivilege
            if isPrivileged {
                totalPrivilegedCount += 1
            }
            if visibleIDs.contains(finding.id) {
                visibleCount += 1
                visibleBytes += finding.item.sizeBytes
                if isPrivileged {
                    visiblePrivilegedCount += 1
                }
            } else {
                hiddenCount += 1
                hiddenBytes += finding.item.sizeBytes
            }
        }

        return SelectionSummary(
            visibleCount: visibleCount,
            visibleBytes: visibleBytes,
            hiddenCount: hiddenCount,
            hiddenBytes: hiddenBytes,
            totalCount: visibleCount + hiddenCount,
            totalBytes: visibleBytes + hiddenBytes,
            totalPrivilegedCount: totalPrivilegedCount,
            visiblePrivilegedCount: visiblePrivilegedCount
        )
    }

    private func pruneRowSelection(validIDs: Set<Finding.ID>) {
        let pruned = rowSelection.intersection(validIDs)
        if pruned != rowSelection {
            rowSelection = pruned
        }
        if let selectedID = model.selectedFindingID, !validIDs.contains(selectedID) {
            model.selectedFindingID = pruned.count == 1 ? pruned.first : nil
        }
    }

    private func filteredCleanupDialogTitle(trimmedQuery: String) -> String {
        if let category = model.categoryFilter, !trimmedQuery.isEmpty {
            return "当前已筛选「\(category.title)」并搜索「\(trimmedQuery)」"
        }
        if let category = model.categoryFilter {
            return "当前仅显示「\(category.title)」"
        }
        return "当前正在搜索「\(trimmedQuery)」"
    }

    private func scopedCleanupLabel(trimmedQuery: String) -> String {
        if model.categoryFilter != nil && !trimmedQuery.isEmpty {
            return "当前筛选"
        }
        if let category = model.categoryFilter {
            return "「\(category.title)」"
        }
        return "当前搜索结果"
    }

    private func filteredCleanupDialogMessage(summary: SelectionSummary) -> String {
        if summary.visibleCount > 0 {
            return "除了当前显示的 \(summary.visibleCount) 项外，还有 \(summary.hiddenCount) 项未显示的已勾选项目（\(ByteFormat.string(summary.hiddenBytes))）。为避免误清理隐藏项目，请选择本次要移入隔离区的范围。"
        }
        return "当前筛选视图下未勾选任何项目，但未显示的其他项目中仍有 \(summary.hiddenCount) 项处于勾选状态（\(ByteFormat.string(summary.hiddenBytes))）。为避免误清理，请确认范围或显示全部项目。"
    }

    // MARK: - Inspector

    /// The inspector only means something once there are results to inspect.
    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { showInspector && !model.findings.isEmpty },
            set: { showInspector = $0 }
        )
    }

    @ViewBuilder
    private var inspector: some View {
        if rowSelection.count > 1 {
            ContentUnavailableView {
                Label("已选择 \(rowSelection.count) 项", systemImage: "square.stack.3d.up")
            } description: {
                Text("共 \(ByteFormat.string(bytes(of: rowSelection)))。右键可以一起勾选或在访达中显示。")
            }
        } else {
            ItemDetailPane(finding: model.selectedFinding) {
                // Whatever was holding it is gone; re-derive the verdicts so
                // the row unlocks instead of staying stale until a full rescan.
                await model.revalidate()
            }
        }
    }

    private func bytes(of ids: Set<Finding.ID>) -> Int64 {
        model.findings.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.item.sizeBytes }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            scanButton
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showInspector.toggle()
            } label: {
                Label("检查器", systemImage: "sidebar.trailing")
            }
            .help("显示或隐藏检查器")
            .disabled(model.findings.isEmpty)
        }
    }

    /// A split button: the body scans, the arrow chooses what to scan. The
    /// scope used to be a separate menu next to the button; it is a setting
    /// *of* the scan, so it belongs on it — Mail's Get Mail and Xcode's Run do
    /// the same.
    @ViewBuilder
    private var scanButton: some View {
        if model.isScanning {
            Button {
                model.cancelScan()
            } label: {
                Label("停止扫描", systemImage: "stop.fill")
            }
            .help("停止扫描（⌘.）")
        } else {
            Menu {
                Section("扫描范围") {
                    ForEach(ScanCategory.sweepCategories) { category in
                        Toggle(category.title, isOn: scopeBinding(for: category))
                    }
                }
            } label: {
                Label(model.findings.isEmpty ? "扫描" : "重新扫描", systemImage: "arrow.clockwise")
            } primaryAction: {
                Task { await model.startScan() }
            }
            .disabled(model.isCleaning)
            .help("扫描（⌘R）。点箭头选择这次扫描哪些类别")
        }
    }

    private func scopeBinding(for category: ScanCategory) -> Binding<Bool> {
        Binding(
            get: { model.enabledCategories.contains(category) },
            set: { isOn in
                if isOn {
                    model.enabledCategories.insert(category)
                } else if model.enabledCategories.count > 1 {
                    // Never let the set empty out: a scan with no categories
                    // finds nothing and looks like a bug.
                    model.enabledCategories.remove(category)
                }
            }
        )
    }

    private var subtitle: String {
        if model.isScanning { return "正在扫描…" }
        guard !model.findings.isEmpty else {
            return model.phase == .results ? "没有发现可清理的内容" : "尚未扫描"
        }
        var parts = ["\(model.findings.count) 项", "\(ByteFormat.string(model.totalFoundBytes)) 可回收"]
        if model.deniedCount > 0 { parts.append("\(model.deniedCount) 项已锁定") }
        parts.append("用时 \(String(format: "%.1f", model.lastScanDuration)) 秒")
        return parts.joined(separator: " · ")
    }

    // MARK: - Action bar

    /// The summary sits next to the action it summarises, at the bottom edge,
    /// like Photos' import bar — and after a cleanup, the result and its undo
    /// take the same place until dismissed or the selection changes.
    private func actionBar(
        visibleIDs: Set<Finding.ID>,
        summary: SelectionSummary,
        trimmedQuery: String,
        hasActiveFilter: Bool
    ) -> some View {
        let hasHiddenSelection = hasActiveFilter && summary.hiddenCount > 0

        return HStack(spacing: 14) {
            if model.isCleaning {
                JunkCleanupProgressView(model: model)
            } else if let cleanupSummary = model.lastSummary {
                cleanupResult(cleanupSummary)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    if hasHiddenSelection {
                        Text("当前视图已选 \(summary.visibleCount) 项（\(ByteFormat.string(summary.visibleBytes))）")
                            .font(.headline)
                            .monospacedDigit()
                    } else {
                        Text("已选 \(ByteFormat.string(summary.totalBytes))")
                            .font(.headline)
                            .monospacedDigit()
                    }
                    Text(selectionCaption(summary: summary, hasHiddenSelection: hasHiddenSelection))
                        .font(.caption)
                        .foregroundStyle(hasHiddenSelection ? Theme.junk : .secondary)
                }
            }

            Spacer()

            selectionMenu(
                visibleIDs: visibleIDs,
                summary: summary,
                trimmedQuery: trimmedQuery,
                hasActiveFilter: hasActiveFilter
            )

            Button("移入隔离区") {
                if hasHiddenSelection {
                    confirmingFilteredCleanup = true
                } else {
                    Task { await model.performCleanup() }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            // Deliberately no keyboard shortcut. With the confirmation step
            // gone, a shortcut would be the whole gate between a keystroke and
            // moving files: during testing eight folders went into the
            // quarantine from an input nobody meant for this button, most
            // likely a ⌘⏎ — the "send" key in chat windows — arriving while
            // this window had focus. ⌘⌫ is no better: it is also "delete to
            // line start" in the search field. Undo stays on ⌘Z.
            .disabled(model.selection.isEmpty || model.isCleaning || model.isUndoing)
            .help("\(environment.settings.retentionDays) 天内可随时还原，⌘Z 撤销")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func cleanupResult(_ summary: ScanViewModel.CleanupSummary) -> some View {
        let allSkipped = summary.removedCount == 0 && !summary.skipped.isEmpty
        let nothingRemoved = summary.removedCount == 0
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if allSkipped {
                    Label("未能移入隔离区（\(summary.skipped.count) 项被跳过）", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .monospacedDigit()
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Theme.junk)
                    Text("项目因受保护、占用或缺少权限被跳过")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if nothingRemoved {
                    Label("本次未移入任何项目", systemImage: "info.circle")
                        .font(.headline)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.secondary)
                    Text("未发生文件移动")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("已移入隔离区 \(ByteFormat.string(summary.quarantinedBytes))", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .monospacedDigit()
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Theme.success)
                    Text(
                        "\(summary.removedCount) 项 · \(environment.settings.retentionDays) 天后自动删除，届时才释放空间"
                            + (model.selection.isEmpty ? "" : " · 另有 \(model.selection.count) 项已选")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            if !nothingRemoved {
                undoButton
            }
            if !summary.skipped.isEmpty {
                Button("\(summary.skipped.count) 项被跳过") { showingSkipped = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showingSkipped, arrowEdge: .top) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(summary.skipped, id: \.self) { line in
                                    Text(line)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(14)
                        }
                        .frame(width: 380)
                        .frame(maxHeight: 320)
                    }
            }
            if nothingRemoved || !model.selection.isEmpty {
                Button("关闭") { model.dismissLastSummary() }
                    .buttonStyle(.link)
            }
        }
    }

    private var undoButton: some View {
        Button(model.isUndoing ? "正在还原…" : "撤销") {
            // Taken here rather than through ⌘Z, so the menu item registered
            // for it would undo nothing.
            undoManager?.removeAllActions(withTarget: model)
            Task { await model.undoLastCleanup() }
        }
        .disabled(model.lastCleanup == nil || model.isUndoing)
        .help("把刚才移入隔离区的文件放回原处（⌘Z）")
    }

    /// What pressing the button will do, including hidden filtered selections
    /// and rows needing the privileged helper when it is not installed.
    private func selectionCaption(
        summary: SelectionSummary,
        hasHiddenSelection: Bool
    ) -> String {
        if hasHiddenSelection {
            let privilegedHint = (summary.visiblePrivilegedCount > 0 && environment.helperStatus != .enabled)
                ? "（当前视图有 \(summary.visiblePrivilegedCount) 项需特权助手）"
                : ""
            return "当前视图外另有 \(summary.hiddenCount) 项已选（\(ByteFormat.string(summary.hiddenBytes))）\(privilegedHint) · 点击将先确认范围"
        }
        if summary.totalPrivilegedCount > 0, environment.helperStatus != .enabled {
            return "\(summary.totalCount) 项 · 其中 \(summary.totalPrivilegedCount) 项需要特权助手，当前会跳过"
        }
        return "\(summary.totalCount) 项 · 移入隔离区后 \(environment.settings.retentionDays) 天释放空间"
    }

    private func selectionMenu(
        visibleIDs: Set<Finding.ID>,
        summary: SelectionSummary,
        trimmedQuery: String,
        hasActiveFilter: Bool
    ) -> some View {
        Menu("选择") {
            if let activeCategory = model.categoryFilter {
                let categoryHasSelection = trimmedQuery.isEmpty
                    ? summary.visibleCount > 0
                    : (!model.selection.isEmpty && model.findings.contains {
                        $0.item.category == activeCategory && model.selection.contains($0.id)
                    })
                Button("全选「\(activeCategory.title)」") {
                    model.selectCategory(activeCategory)
                }
                .disabled(model.count(in: activeCategory) == 0)
                Button("取消勾选「\(activeCategory.title)」") {
                    model.deselectCategory(activeCategory)
                }
                .disabled(!categoryHasSelection)
                if trimmedQuery.isEmpty && summary.hiddenCount > 0 {
                    Button("仅保留本类勾选") {
                        model.keepOnlySelection(in: activeCategory)
                    }
                }
                Divider()
            }
            if !trimmedQuery.isEmpty {
                Button("取消勾选当前显示") {
                    model.deselect(ids: visibleIDs)
                }
                .disabled(summary.visibleCount == 0)
                if summary.hiddenCount > 0 {
                    Button("仅保留当前显示勾选") {
                        model.keepOnlySelection(in: visibleIDs)
                    }
                }
                Divider()
            }
            Button(hasActiveFilter ? "全局全选" : "全选") {
                if model.categoriesNeedingExplicitSelection.isEmpty {
                    model.selectAll()
                } else {
                    confirmingSelectAll = true
                }
            }
            Button(hasActiveFilter ? "全局全不选" : "全不选") {
                model.deselectAll()
            }
            .disabled(model.selection.isEmpty)
            Divider()
            Button(hasActiveFilter ? "恢复全局推荐" : "恢复推荐选择") {
                model.resetToRecommended()
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.isCleaning || model.findings.isEmpty)
        .help(selectAllHelp)
    }

    /// Says out loud what a global 全选 will not touch without asking.
    private var selectAllHelp: String {
        let skipped = model.categoriesNeedingExplicitSelection
        guard !skipped.isEmpty else { return "勾选当前范围内所有可清理的项目" }
        return "全选会先请你确认，因为包含 \(skipped.map(\.title).joined(separator: "、"))"
    }

    private var explicitCategoryNames: String {
        model.categoriesNeedingExplicitSelection.map(\.title).joined(separator: "、")
    }
}

/// Isolates per-item `cleanupProgress` observation so the table and filter bar
/// stay static while files are moving into quarantine.
private struct JunkCleanupProgressView: View {
    let model: ScanViewModel

    var body: some View {
        HStack(spacing: 14) {
            ProgressView(
                value: Double(model.cleanupProgress.done),
                total: Double(max(model.cleanupProgress.total, 1))
            )
            .frame(width: 140)
            Text("正在移入隔离区 \(model.cleanupProgress.done)/\(model.cleanupProgress.total)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
