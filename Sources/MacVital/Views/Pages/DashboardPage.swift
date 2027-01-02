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
    @State private var isWindowMiniaturized = false
    @State private var hostWindowBox = WeakWindowBox()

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

                AdaptiveTwoColumnLayout(minColumnWidth: 320, spacing: 14) {
                    DashboardNetworkCard(
                        monitor: environment.networkSpeeds,
                        showInMenuBar: environment.settings.showMenuBarSpeed,
                        onToggleMenuBar: toggleMenuBarSpeed
                    )
                    DashboardSafetyCard(environment: environment)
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
        .background(
            HostWindowBinder(box: hostWindowBox) { window in
                isWindowMiniaturized = window?.isMiniaturized ?? false
                syncDashboardSpeedConsumer()
            }
        )
        .navigationSubtitle(statusLine)
        .task {
            environment.refreshDiskSpace()
            await environment.refreshRecentHistory()
        }
        .onAppear {
            isVisible = true
            isWindowMiniaturized = hostWindowBox.window?.isMiniaturized ?? false
            syncDashboardSpeedConsumer()
        }
        .onDisappear {
            isVisible = false
            environment.networkSpeeds.release(consumer: .dashboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            environment.networkSpeeds.release(consumer: .dashboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            syncDashboardSpeedConsumer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  let host = hostWindowBox.window,
                  window === host else { return }
            isWindowMiniaturized = true
            syncDashboardSpeedConsumer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  let host = hostWindowBox.window,
                  window === host else { return }
            isWindowMiniaturized = false
            syncDashboardSpeedConsumer()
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
        if !model.findings.isEmpty {
            return "\(disk.volumeName) · 可用 \(free) · 扫描到 \(model.findings.count) 项（已锁定）"
        }
        if model.phase == .results, !model.scanWarnings.isEmpty {
            return "\(disk.volumeName) · 可用 \(free) · 扫描未完整完成"
        }
        if disk.usedFraction > 0.9 {
            return "\(disk.volumeName) · 可用 \(free) · 磁盘紧张，建议立即扫描"
        }
        return "\(disk.volumeName) · 可用 \(free)"
    }

    private func syncDashboardSpeedConsumer() {
        let app: NSApplication? = NSApp
        if isVisible && !isWindowMiniaturized && app?.isHidden != true {
            environment.networkSpeeds.acquire(consumer: .dashboard)
        } else {
            environment.networkSpeeds.release(consumer: .dashboard)
        }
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
        let mainWindow = hostWindowBox.window ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        Task {
            await shots.capture(mode: .region, hiding: mainWindow)
            let hasNewCapture = shots.latest?.url != previousCapture
            let hasError = shots.errorMessage != nil
            guard hasNewCapture || hasError else { return }
            environment.page = .screenshot
        }
    }
}

private final class WeakWindowBox {
    weak var window: NSWindow?
}

/// Captures the exact host `NSWindow` for `DashboardPage` so window-level
/// notifications (e.g., miniaturizing Settings) are not confused with it.
private struct HostWindowBinder: NSViewRepresentable {
    let box: WeakWindowBox
    let onAttach: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> BinderView {
        let view = BinderView()
        view.box = box
        view.onAttach = onAttach
        return view
    }

    func updateNSView(_ nsView: BinderView, context: Context) {
        nsView.box = box
        nsView.onAttach = onAttach
        if nsView.window !== box.window {
            box.window = nsView.window
        }
    }

    final class BinderView: NSView {
        weak var box: WeakWindowBox?
        var onAttach: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box?.window = window
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onAttach?(self.window)
            }
        }
    }
}

/// Deterministic two-column equal-height layout that falls back to a single
/// vertical stack below `minColumnWidth * 2 + spacing`, preserving child view
/// identity regardless of dynamic text width.
private struct AdaptiveTwoColumnLayout: Layout {
    var minColumnWidth: CGFloat = 320
    var spacing: CGFloat = 14

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposal.width ?? (minColumnWidth * 2 + spacing)

        if subviews.count == 2, width >= minColumnWidth * 2 + spacing {
            let columnWidth = (width - spacing) / 2
            let first = subviews[0].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let second = subviews[1].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            return CGSize(width: width, height: max(first.height, second.height))
        }

        var totalHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            totalHeight += size.height
            if index < subviews.count - 1 {
                totalHeight += spacing
            }
        }
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else { return }

        if subviews.count == 2, bounds.width >= minColumnWidth * 2 + spacing {
            let columnWidth = (bounds.width - spacing) / 2
            let childProposal = ProposedViewSize(width: columnWidth, height: bounds.height)
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: childProposal)
            subviews[1].place(
                at: CGPoint(x: bounds.minX + columnWidth + spacing, y: bounds.minY),
                anchor: .topLeading,
                proposal: childProposal
            )
            return
        }

        var y = bounds.minY
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subview.place(
                at: CGPoint(x: bounds.minX, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: size.height)
            )
            y += size.height + spacing
        }
    }
}
