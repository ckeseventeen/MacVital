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
    @State private var isVisible = false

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

                ViewThatFits(in: .horizontal) {
                    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                        GridRow {
                            DashboardNetworkCard(
                                monitor: environment.networkSpeeds,
                                showInMenuBar: environment.settings.showMenuBarSpeed,
                                onToggleMenuBar: toggleMenuBarSpeed
                            )
                            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                            DashboardSafetyCard(environment: environment)
                                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }

                    VStack(spacing: 14) {
                        DashboardNetworkCard(
                            monitor: environment.networkSpeeds,
                            showInMenuBar: environment.settings.showMenuBarSpeed,
                            onToggleMenuBar: toggleMenuBarSpeed
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        DashboardSafetyCard(environment: environment)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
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
            isVisible = true
            let app: NSApplication? = NSApp
            if app?.isHidden != true {
                environment.networkSpeeds.acquire(consumer: .dashboard)
            }
        }
        .onDisappear {
            isVisible = false
            environment.networkSpeeds.release(consumer: .dashboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            environment.networkSpeeds.release(consumer: .dashboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            if isVisible {
                environment.networkSpeeds.acquire(consumer: .dashboard)
            }
        }
    }

    // MARK: - Derived copy & actions

    private var statusLine: String {
        guard let disk = environment.diskSpace else { return "正在读取磁盘信息…" }
        let free = ByteFormat.string(disk.free)
        if model.isScanning {
            let progress = min(max(model.progressFraction, 0), 1)
            return "正在扫描 · \(Int((progress * 100).rounded()))%"
        }
        if model.selectableCount > 0 {
            if model.totalFoundBytes > 0 {
                return "\(disk.volumeName) · 可用 \(free) · 发现 \(ByteFormat.string(model.totalFoundBytes)) 可回收"
            }
            return "\(disk.volumeName) · 可用 \(free) · 发现 \(model.selectableCount) 项可清理"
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
        environment.applyMenuBarSpeedSetting()
        environment.showToast(
            next ? "已在菜单栏显示实时网速" : "已隐藏菜单栏网速",
            systemImage: next ? "menubar.rectangle" : "eye.slash",
            tint: .accent
        )
    }

    @MainActor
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
