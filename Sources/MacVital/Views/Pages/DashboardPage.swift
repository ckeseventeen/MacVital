import SwiftUI
import AppKit
import MacVitalKit

struct DashboardPage: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ScanViewModel.self) private var model
    @Environment(ScreenRecorder.self) private var recorder
    @Environment(LiveBroadcaster.self) private var live
    @Environment(ScreenPenController.self) private var pen
    @Environment(ScreenshotService.self) private var shots

    @State private var highlightedCategory: ScanCategory?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DashboardHeroCard(
                    disk: environment.diskSpace,
                    model: model,
                    quarantineBytes: environment.quarantineBytes,
                    onStartScan: startScan,
                    onReviewResults: {
                        model.categoryFilter = nil
                        environment.page = .junk
                    },
                    onStopScan: { model.cancelScan() }
                )

                DashboardSpaceSection(
                    model: model,
                    highlightedCategory: $highlightedCategory,
                    onSelectCategory: { category in
                        model.categoryFilter = category
                        environment.page = .junk
                    }
                )

                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                    GridRow {
                        DashboardNetworkCard(
                            monitor: environment.networkSpeeds,
                            showInMenuBar: environment.settings.showMenuBarSpeed,
                            onToggleMenuBar: toggleMenuBarSpeed
                        )
                        DashboardSafetyCard(
                            environment: environment
                        )
                    }
                }

                DashboardWorkbenchSection(
                    environment: environment,
                    model: model,
                    recorder: recorder,
                    live: live,
                    pen: pen,
                    shots: shots,
                    onQuickRegionCapture: startQuickRegionCapture
                )

                if !environment.recentHistory.isEmpty {
                    DashboardRecentActivityCard(
                        entries: environment.recentHistory,
                        onOpenHistory: { environment.openQuarantine(tab: .history) }
                    )
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .navigationSubtitle(statusLine)
        .task {
            environment.refreshDiskSpace()
            await environment.refreshRecentHistory()
        }
        .onAppear {
            environment.networkSpeeds.acquire(consumer: "dashboard")
        }
        .onDisappear {
            environment.networkSpeeds.release(consumer: "dashboard")
        }
    }

    private var statusLine: String {
        guard let disk = environment.diskSpace else { return "正在读取磁盘信息…" }
        let free = ByteFormat.string(disk.free)
        if model.isScanning {
            return "正在扫描 · \(Int((model.progressFraction * 100).rounded()))%"
        }
        if model.totalFoundBytes > 0 {
            return "\(disk.volumeName) · 可用 \(free) · 发现 \(ByteFormat.string(model.totalFoundBytes)) 可回收"
        }
        if disk.usedFraction > 0.9 {
            return "\(disk.volumeName) · 可用 \(free) · 磁盘紧张，建议立即扫描"
        }
        return "\(disk.volumeName) · 可用 \(free)"
    }

    private func startScan() {
        model.categoryFilter = nil
        environment.page = .junk
        Task { await model.startScan() }
    }

    private func toggleMenuBarSpeed() {
        let next = !environment.settings.showMenuBarSpeed
        environment.settings.showMenuBarSpeed = next
        environment.applyMenuBarSetting()
        environment.showToast(
            next ? "已在菜单栏显示实时网速" : "已隐藏菜单栏网速",
            systemImage: next ? "menubar.rectangle" : "eye.slash",
            tint: .accent
        )
    }

    private func startQuickRegionCapture() {
        let previousCapture = shots.latest?.url
        let mainWindow = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        Task {
            await shots.capture(mode: .region, hiding: mainWindow)
            let hasNewCapture = shots.latest?.url != previousCapture
            let hasError = shots.errorMessage != nil
            guard hasNewCapture || hasError else { return }
            environment.page = .screenshot
        }
    }
}

// MARK: - Hero card

private struct DashboardHeroCard: View {
    let disk: DiskSpace.Snapshot?
    let model: ScanViewModel
    let quarantineBytes: Int64
    let onStartScan: () -> Void
    let onReviewResults: () -> Void
    let onStopScan: () -> Void

    private var almostFull: Bool { (disk?.usedFraction ?? 0) > 0.9 }
    private var hasFindings: Bool { model.totalFoundBytes > 0 }

    private var accent: Color {
        if model.isScanning { return Theme.brandEnd }
        if almostFull || hasFindings { return Theme.junk }
        return Theme.brandEnd
    }

    private var ringGradient: LinearGradient {
        if model.isScanning { return Theme.brandGradient }
        if almostFull { return Theme.warningGradient }
        if hasFindings { return Theme.warningGradient }
        return Theme.brandGradient
    }

    private var ringValue: Double {
        if model.isScanning { return min(max(model.progressFraction, 0.02), 1) }
        return disk?.usedFraction ?? 0
    }

    private var statusBadge: (text: String, systemImage: String, tint: Color) {
        if model.isScanning {
            return ("正在扫描", "sparkle.magnifyingglass", Theme.brandEnd)
        }
        if almostFull {
            return ("磁盘紧张", "exclamationmark.triangle.fill", Theme.junk)
        }
        if hasFindings {
            return ("发现可回收空间", "sparkles", Theme.junk)
        }
        return ("存储健康", "checkmark.shield.fill", Theme.success)
    }

    private var headline: String {
        if model.isScanning {
            return "正在安全扫描你的 Mac"
        }
        if hasFindings {
            return "发现 \(ByteFormat.string(model.totalFoundBytes)) 可回收空间"
        }
        if let disk {
            if almostFull {
                return "剩余空间仅 \(ByteFormat.string(disk.free))"
            }
            return "可用空间 \(ByteFormat.string(disk.free))"
        }
        return "正在读取磁盘空间…"
    }

    private var detailText: String {
        if model.isScanning {
            return model.progressText.isEmpty ? "正在检查可重建的缓存与构建产物…" : model.progressText
        }
        if hasFindings {
            return "上次扫描耗时 \(String(format: "%.1f", model.lastScanDuration)) 秒，共 \(model.findings.count) 项；清理先移入隔离区，可随时还原。"
        }
        if let disk {
            if almostFull {
                return "\(disk.volumeName) 已使用 \(Int((disk.usedFraction * 100).rounded()))%，建议扫描可重建缓存与开发者残留。"
            }
            return "\(disk.volumeName) · 总容量 \(ByteFormat.string(disk.total)) · 仅扫描白名单规则，默认拒绝误删。"
        }
        return "正在准备存储概览与安全状态。"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            ring
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    statusPill
                    Text(headline)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(Theme.label)
                        .contentTransition(.numericText())
                        .lineLimit(2)
                    Text(detailText)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }

                if model.isScanning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: min(max(model.progressFraction, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(Theme.brandEnd)
                        HStack(spacing: 10) {
                            Button("查看进度", action: onReviewResults)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                            Button("停止扫描", action: onStopScan)
                                .controlSize(.large)
                        }
                        .padding(.top, 2)
                    }
                } else {
                    if let disk {
                        storageBreakdown(disk: disk)
                    }
                    HStack(spacing: 10) {
                        if hasFindings {
                            Button(action: onReviewResults) {
                                Label("查看可清理项目", systemImage: "arrow.right.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.junk)
                            .controlSize(.large)

                            Button(action: onStartScan) {
                                Label("重新扫描", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.large)
                            .disabled(model.isCleaning)
                        } else {
                            Button(action: onStartScan) {
                                Label("智能扫描", systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(model.isCleaning)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        .heroPanel(cornerRadius: 20, accent: accent)
    }

    private var ring: some View {
        ProgressRing(
            value: ringValue,
            lineWidth: 11,
            tint: accent,
            gradient: ringGradient
        ) {
            VStack(spacing: 2) {
                if model.isScanning {
                    Text("\(Int((model.progressFraction * 100).rounded()))%")
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("已完成")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let disk {
                    Text("\(Int((disk.usedFraction * 100).rounded()))%")
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("已用 \(ByteFormat.compact(disk.used))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .frame(width: 148, height: 148)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isScanning ? "扫描进度" : "存储空间")
        .accessibilityValue(
            model.isScanning
                ? "已完成 \(Int((model.progressFraction * 100).rounded()))%"
                : (disk.map { "已用 \(ByteFormat.string($0.used))，共 \(ByteFormat.string($0.total))" } ?? "正在读取")
        )
    }

    private var statusPill: some View {
        let badge = statusBadge
        return HStack(spacing: 5) {
            if model.isScanning {
                PulsingStatusDot(color: badge.tint, size: 5)
            } else {
                Image(systemName: badge.systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(badge.text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(badge.tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(badge.tint.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(badge.tint.opacity(0.24), lineWidth: 0.6))
    }

    private func storageBreakdown(disk: DiskSpace.Snapshot) -> some View {
        let reclaimable = min(max(model.totalFoundBytes, 0), disk.used)
        let quarantined = min(max(quarantineBytes, 0), max(disk.used - reclaimable, 0))
        let otherUsed = max(disk.used - reclaimable - quarantined, 0)
        let segments: [SegmentedStorageBar.Segment] = [
            .init(id: "system", label: "系统与应用", bytes: otherUsed, color: almostFull ? Theme.junk : Theme.brandEnd),
            .init(id: "reclaimable", label: "可回收", bytes: reclaimable, color: .orange),
            .init(id: "quarantine", label: "隔离区", bytes: quarantined, color: .indigo),
            .init(id: "free", label: "可用空间", bytes: disk.free, color: Theme.success.opacity(0.55)),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            SegmentedStorageBar(segments: segments, height: 10, totalOverride: disk.total)
            HStack(spacing: 14) {
                legendDot(label: "系统与应用", bytes: otherUsed, color: almostFull ? Theme.junk : Theme.brandEnd)
                if reclaimable > 0 {
                    legendDot(label: "可回收", bytes: reclaimable, color: .orange)
                }
                if quarantined > 0 {
                    legendDot(label: "隔离区", bytes: quarantined, color: .indigo)
                }
                legendDot(label: "可用", bytes: disk.free, color: Theme.success)
                Spacer(minLength: 0)
            }
        }
    }

    private func legendDot(label: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ByteFormat.compact(bytes))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.label)
        }
        .lineLimit(1)
    }
}

// MARK: - Space distribution or scan scope

private struct DashboardSpaceSection: View {
    let model: ScanViewModel
    @Binding var highlightedCategory: ScanCategory?
    let onSelectCategory: (ScanCategory) -> Void

    private var segments: [(category: ScanCategory, bytes: Int64, count: Int)] {
        model.categorySegments
    }

    var body: some View {
        Card {
            if !segments.isEmpty {
                distributionContent
            } else {
                scopeContent
            }
        }
    }

    private var distributionContent: some View {
        let barSegments = segments.map { (category: $0.category, bytes: $0.bytes) }
        let total = max(segments.reduce(Int64(0)) { $0 + $1.bytes }, 1)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "可回收空间分布", systemImage: "chart.bar.fill", tint: Theme.junk)
                Spacer()
                Text("点击类别直达筛选列表")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            CategoryProportionBar(
                segments: barSegments,
                height: 11,
                highlightedCategory: highlightedCategory
            )

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 10)],
                spacing: 10
            ) {
                ForEach(segments, id: \.category) { segment in
                    let share = Double(segment.bytes) / Double(total)
                    Button {
                        onSelectCategory(segment.category)
                    } label: {
                        HStack(spacing: 10) {
                            CategoryIcon(category: segment.category, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(segment.category.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(Theme.label)
                                    .lineLimit(1)
                                Text("\(segment.count) 项 · \(Int((share * 100).rounded()))%")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text(ByteFormat.compact(segment.bytes))
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(segment.category.tint)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .well(cornerRadius: 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .hoverLift(cornerRadius: 11, tint: segment.category.tint)
                    .onHover { hovering in
                        if hovering {
                            highlightedCategory = segment.category
                        } else if highlightedCategory == segment.category {
                            highlightedCategory = nil
                        }
                    }
                }
            }
        }
    }

    private var scopeContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "扫描范围", systemImage: "checklist", tint: Theme.brandEnd)
                Spacer()
                Text("已启用 \(model.enabledCategories.count) / \(ScanCategory.sweepCategories.count) 项")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 185, maximum: 260), spacing: 10)],
                spacing: 10
            ) {
                ForEach(ScanCategory.sweepCategories) { category in
                    let isEnabled = model.enabledCategories.contains(category)
                    Button {
                        toggleScope(category)
                    } label: {
                        HStack(spacing: 10) {
                            CategoryIcon(category: category, size: 30, isEnabled: isEnabled)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(isEnabled ? Theme.label : Theme.secondaryLabel)
                                    .lineLimit(1)
                                Text(category.requiresExplicitSelection ? "需逐项确认" : "支持安全推荐")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                                .font(.callout)
                                .foregroundStyle(isEnabled ? category.tint : Theme.tertiaryLabel)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(
                            isEnabled ? category.tint.opacity(0.08) : Theme.well,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(
                                    isEnabled ? category.tint.opacity(0.28) : Theme.separator.opacity(0.38),
                                    lineWidth: 0.7
                                )
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help(category.blurb)
                }
            }
        }
    }

    private func toggleScope(_ category: ScanCategory) {
        if model.enabledCategories.contains(category) {
            guard model.enabledCategories.count > 1 else { return }
            model.enabledCategories.remove(category)
        } else {
            model.enabledCategories.insert(category)
        }
    }
}

// MARK: - Telemetry & safety row

private struct DashboardNetworkCard: View {
    let monitor: NetworkSpeedMonitor
    let showInMenuBar: Bool
    let onToggleMenuBar: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    SectionTitle(title: "实时网络", systemImage: "waveform.path.ecg", tint: Theme.cyanTint)
                    Spacer(minLength: 8)
                    Button(action: onToggleMenuBar) {
                        HStack(spacing: 4) {
                            Image(systemName: showInMenuBar ? "menubar.rectangle" : "plus.circle")
                                .font(.caption2.weight(.semibold))
                            Text(showInMenuBar ? "菜单栏已显示" : "显示在菜单栏")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(showInMenuBar ? Theme.brandEnd : Theme.secondaryLabel)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            showInMenuBar ? Theme.brandEnd.opacity(0.13) : Theme.well,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                showInMenuBar ? Theme.brandEnd.opacity(0.25) : Theme.separator.opacity(0.4),
                                lineWidth: 0.6
                            )
                        )
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help("切换菜单栏实时网速显示")
                }

                HStack(spacing: 18) {
                    speedStat(
                        title: "下载",
                        symbol: "arrow.down",
                        rate: monitor.downloadRate,
                        color: Theme.cyanTint
                    )
                    Divider().frame(height: 30).opacity(0.6)
                    speedStat(
                        title: "上传",
                        symbol: "arrow.up",
                        rate: monitor.uploadRate,
                        color: Theme.success
                    )
                    Spacer(minLength: 0)
                }

                SparklineView(
                    series: [
                        SparklineSeries(values: monitor.downloadHistory, color: Theme.cyanTint, fillOpacity: 0.24),
                        SparklineSeries(values: monitor.uploadHistory, color: Theme.success, fillOpacity: 0.16),
                    ],
                    minimumScale: 1_024
                )
                .frame(height: 82)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .well(cornerRadius: 11)

                HStack {
                    Text("峰值 ↓ \(SpeedFormat.string(monitor.peakDownloadRate))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("峰值 ↑ \(SpeedFormat.string(monitor.peakUploadRate))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func speedStat(title: String, symbol: String, rate: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(SpeedFormat.string(rate))
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.label)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

private struct DashboardSafetyCard: View {
    let environment: AppEnvironment

    private var isQuarantineCorrupted: Bool {
        if case .manifestCorrupted = environment.quarantineHealth { return true }
        return false
    }

    private var earliestExpiry: String? {
        environment.quarantineRecords
            .min(by: { $0.purgeAfter < $1.purgeAfter })?
            .remainingDescription()
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    SectionTitle(title: "安全与隔离区", systemImage: "shield.lefthalf.filled", tint: Theme.success)
                    Spacer(minLength: 8)
                    SettingsLink {
                        Label("设置", systemImage: "gearshape")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.well, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.separator.opacity(0.4), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .help("打开应用设置（⌘,）")
                }

                quarantineSummaryButton

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    Button {
                        environment.permissions.openSystemSettings()
                    } label: {
                        readinessChip(
                            title: "完整磁盘访问",
                            status: permissionLabel(environment.permissions.fullDiskAccess),
                            symbol: "externaldrive.badge.checkmark",
                            tint: permissionTint(environment.permissions.fullDiskAccess)
                        )
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help("打开系统设置 → 完整磁盘访问权限")

                    Button {
                        environment.permissions.openScreenRecordingSettings()
                    } label: {
                        readinessChip(
                            title: "屏幕录制",
                            status: permissionLabel(environment.permissions.screenRecording, unknown: "待检测"),
                            symbol: "rectangle.inset.filled.badge.record",
                            tint: permissionTint(environment.permissions.screenRecording)
                        )
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help("打开系统设置 → 屏幕录制")

                    SettingsLink {
                        readinessChip(
                            title: "特权助手",
                            status: helperShortStatus(environment.helperStatus),
                            symbol: "key.fill",
                            tint: helperTint(environment.helperStatus)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(environment.helperStatus.summary)

                    SettingsLink {
                        readinessChip(
                            title: "AI 判定",
                            status: environment.settings.advisorMode.title,
                            symbol: "sparkles",
                            tint: Theme.brandEnd
                        )
                    }
                    .buttonStyle(.plain)
                    .help(environment.settings.advisorMode.detail)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var quarantineSummaryButton: some View {
        let count = environment.quarantineRecords.count
        let bytes = environment.quarantineBytes
        let tint: Color = isQuarantineCorrupted ? Theme.junk : (bytes > 0 ? Theme.brandEnd : Theme.success)

        return Button {
            environment.openQuarantine(tab: .items)
        } label: {
            HStack(spacing: 12) {
                GlyphTile(
                    systemImage: isQuarantineCorrupted ? "exclamationmark.triangle.fill" : "archivebox.fill",
                    tint: tint,
                    size: 34
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        isQuarantineCorrupted
                            ? "隔离区清单异常"
                            : (bytes > 0 ? "暂存 \(ByteFormat.string(bytes))" : "隔离区为空")
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(isQuarantineCorrupted ? Theme.junk : Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)

                    Text(
                        isQuarantineCorrupted
                            ? "已暂停写入与自动清扫，点击查看详情"
                            : (bytes > 0
                                ? "\(count) 项 · \(earliestExpiry ?? "等待到期清除")"
                                : "删除后保留 \(environment.settings.retentionDays) 天，可随时还原")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.opacity(0.24), lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .hoverLift(cornerRadius: 12, tint: tint)
        .help("打开隔离区（⇧⌘K）")
    }

    private func readinessChip(title: String, status: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(status)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .well(cornerRadius: 10)
        .contentShape(Rectangle())
    }

    private func permissionLabel(_ state: PermissionsCoordinator.State, unknown: String = "未确认") -> String {
        switch state {
        case .granted: return "已授权"
        case .denied: return "未授权"
        case .unknown: return unknown
        }
    }

    private func permissionTint(_ state: PermissionsCoordinator.State) -> Color {
        switch state {
        case .granted: return Theme.success
        case .denied: return Theme.junk
        case .unknown: return .secondary
        }
    }

    private func helperShortStatus(_ status: HelperStatus) -> String {
        switch status {
        case .enabled: return "已就绪"
        case .requiresApproval: return "待允许"
        case .notRegistered: return "未安装"
        case .notFound: return "未找到"
        case .unsupported: return "签名受限"
        }
    }

    private func helperTint(_ status: HelperStatus) -> Color {
        switch status {
        case .enabled: return Theme.success
        case .requiresApproval: return Theme.junk
        case .notRegistered, .notFound, .unsupported: return .secondary
        }
    }
}

// MARK: - Workbench grid

private struct DashboardWorkbenchSection: View {
    let environment: AppEnvironment
    let model: ScanViewModel
    let recorder: ScreenRecorder
    let live: LiveBroadcaster
    let pen: ScreenPenController
    let shots: ScreenshotService
    let onQuickRegionCapture: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "快捷工作台", systemImage: "square.grid.2x2.fill", tint: Theme.brandEnd)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 205, maximum: 260), spacing: 14)],
                spacing: 14
            ) {
                WorkbenchCard(
                    title: AppPage.junk.title,
                    subtitle: AppPage.junk.tagline,
                    symbol: AppPage.junk.symbolName,
                    tint: AppPage.junk.accentColor,
                    badge: model.isScanning ? "扫描中" : (model.totalFoundBytes > 0 ? ByteFormat.compact(model.totalFoundBytes) : nil),
                    isLive: model.isScanning,
                    action: { environment.page = .junk }
                )

                WorkbenchCard(
                    title: AppPage.uninstall.title,
                    subtitle: AppPage.uninstall.tagline,
                    symbol: AppPage.uninstall.symbolName,
                    tint: AppPage.uninstall.accentColor,
                    badge: nil,
                    isLive: false,
                    action: { environment.page = .uninstall }
                )

                WorkbenchCard(
                    title: AppPage.startup.title,
                    subtitle: AppPage.startup.tagline,
                    symbol: AppPage.startup.symbolName,
                    tint: AppPage.startup.accentColor,
                    badge: nil,
                    isLive: false,
                    action: { environment.page = .startup }
                )

                WorkbenchCard(
                    title: AppPage.screenshot.title,
                    subtitle: AppPage.screenshot.tagline,
                    symbol: AppPage.screenshot.symbolName,
                    tint: AppPage.screenshot.accentColor,
                    badge: shots.latest != nil ? "有新图" : nil,
                    isLive: shots.isCapturing,
                    action: { environment.page = .screenshot },
                    quickActionTitle: "选区",
                    quickActionSymbol: "crop",
                    quickAction: onQuickRegionCapture,
                    quickActionDisabled: shots.isCapturing
                )

                WorkbenchCard(
                    title: AppPage.record.title,
                    subtitle: AppPage.record.tagline,
                    symbol: AppPage.record.symbolName,
                    tint: AppPage.record.accentColor,
                    badge: recorder.state.isRecording ? "REC" : (live.isBroadcasting ? "LIVE" : nil),
                    isLive: recorder.state.isRecording || live.isBroadcasting,
                    action: { environment.page = .record }
                )

                WorkbenchCard(
                    title: AppPage.annotate.title,
                    subtitle: AppPage.annotate.tagline,
                    symbol: AppPage.annotate.symbolName,
                    tint: AppPage.annotate.accentColor,
                    badge: pen.isActive ? "绘制中" : nil,
                    isLive: pen.isActive,
                    action: { environment.page = .annotate },
                    quickActionTitle: pen.isActive ? "退出" : "开启",
                    quickActionSymbol: pen.isActive ? "stop.fill" : "pencil.tip",
                    quickAction: { pen.toggle() }
                )

                WorkbenchCard(
                    title: AppPage.whiteboard.title,
                    subtitle: AppPage.whiteboard.tagline,
                    symbol: AppPage.whiteboard.symbolName,
                    tint: AppPage.whiteboard.accentColor,
                    badge: "\(environment.whiteboard.boards.count) 块",
                    isLive: false,
                    action: { environment.page = .whiteboard }
                )

                WorkbenchCard(
                    title: "隔离区与历史",
                    subtitle: "查看暂存文件、还原或导出脱敏日志",
                    symbol: "archivebox.fill",
                    tint: .indigo,
                    badge: environment.quarantineBytes > 0 ? ByteFormat.compact(environment.quarantineBytes) : nil,
                    isLive: false,
                    action: { environment.openQuarantine(tab: .items) }
                )
            }
        }
    }
}

private struct WorkbenchCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let badge: String?
    let isLive: Bool
    let action: () -> Void
    var quickActionTitle: String? = nil
    var quickActionSymbol: String? = nil
    var quickAction: (() -> Void)? = nil
    var quickActionDisabled: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                GlyphTile(systemImage: symbol, tint: tint, size: 34, prominent: isLive)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                if let quickActionTitle, let quickAction {
                    Button(action: quickAction) {
                        HStack(spacing: 4) {
                            if let quickActionSymbol {
                                Image(systemName: quickActionSymbol)
                                    .font(.caption2.weight(.semibold))
                            }
                            Text(quickActionTitle)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(isLive ? Color.white : tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isLive ? tint : tint.opacity(0.14), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(isLive ? Color.white.opacity(0.24) : tint.opacity(0.25), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(quickActionDisabled)
                } else if let badge {
                    HStack(spacing: 3) {
                        if isLive {
                            PulsingStatusDot(color: tint, size: 4.5)
                        }
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.12), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(cornerRadius: 14, tinted: isLive ? tint : nil)
        .hoverLift(cornerRadius: 14, tint: tint)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: action)
    }
}

// MARK: - Recent activity

private struct DashboardRecentActivityCard: View {
    let entries: [OperationHistoryEntry]
    let onOpenHistory: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    SectionTitle(title: "最近操作记录", systemImage: "clock.arrow.circlepath", tint: .indigo)
                    Spacer()
                    Button("查看全部", action: onOpenHistory)
                        .buttonStyle(.link)
                        .font(.callout)
                }

                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        HStack(spacing: 12) {
                            GlyphTile(
                                systemImage: symbol(for: entry.kind),
                                tint: tint(for: entry.kind),
                                size: 28
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.kind.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(Theme.label)
                                Text(RelativeDateFormat.string(entry.timestamp))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(
                                "成功 \(entry.succeededCount)"
                                    + (entry.skippedCount > 0 ? " · 跳过/失败 \(entry.skippedCount)" : "")
                            )
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(entry.skippedCount > 0 ? Theme.junk : Theme.secondaryLabel)
                            Text(ByteFormat.string(entry.bytes))
                                .font(.callout.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.label)
                                .frame(minWidth: 74, alignment: .trailing)
                        }
                        .padding(.vertical, 8)
                        if index < entries.count - 1 {
                            Divider().opacity(0.45)
                        }
                    }
                }
            }
        }
    }

    private func symbol(for kind: OperationHistoryKind) -> String {
        switch kind {
        case .cleanup: return "sparkles"
        case .uninstall: return "trash.square"
        case .startupDisable: return "power"
        case .restore: return "arrow.uturn.backward"
        case .purge: return "xmark.bin"
        case .discardOrphans: return "questionmark.folder"
        }
    }

    private func tint(for kind: OperationHistoryKind) -> Color {
        switch kind {
        case .cleanup: return .orange
        case .uninstall: return .red
        case .startupDisable: return .indigo
        case .restore: return Theme.success
        case .purge, .discardOrphans: return Theme.liveRed
        }
    }
}
