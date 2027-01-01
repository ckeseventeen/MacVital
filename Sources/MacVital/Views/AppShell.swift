import SwiftUI
import MacVitalKit

/// The top-level destinations in PureMark.
enum AppPage: String, CaseIterable, Identifiable {
    case dashboard
    case junk
    case uninstall
    case startup
    case screenshot
    case record
    case annotate
    case whiteboard

    var id: String { rawValue }

    /// Pages whose results depend on Full Disk Access — the only ones that
    /// show the banner asking for it. Screenshots and the whiteboard never
    /// read ~/Library, and nagging there was noise.
    var needsFullDiskAccess: Bool {
        switch self {
        case .dashboard, .junk, .uninstall, .startup: return true
        case .screenshot, .record, .annotate, .whiteboard: return false
        }
    }

    var title: String {
        switch self {
        case .dashboard: return "总览"
        case .junk: return "垃圾清理"
        case .uninstall: return "卸载应用"
        case .startup: return "开机启动项"
        case .screenshot: return "截图"
        case .record: return "录屏与直播"
        case .annotate: return "屏幕画笔"
        case .whiteboard: return "白板"
        }
    }

    var symbolName: String {
        switch self {
        case .dashboard: return "gauge"
        case .junk: return "sparkles"
        case .uninstall: return "app.badge.checkmark"
        case .startup: return "power"
        case .screenshot: return "camera.viewfinder"
        case .record: return "record.circle"
        case .annotate: return "pencil.and.outline"
        case .whiteboard: return "rectangle.on.rectangle"
        }
    }

    var accentColor: Color {
        switch self {
        case .dashboard: return Theme.accent
        case .junk: return .orange
        case .uninstall: return .red
        case .startup: return .indigo
        case .screenshot: return .cyan
        case .record: return Theme.liveRed
        case .annotate: return .orange
        case .whiteboard: return .teal
        }
    }

    var tagline: String {
        switch self {
        case .dashboard: return "空间健康与快捷工作台"
        case .junk: return "按规则安全回收可重建文件"
        case .uninstall: return "连同散落残留一并清理"
        case .startup: return "管理 plist 启动项与失效项"
        case .screenshot: return "选区、全屏、窗口截图与标注"
        case .record: return "H.264 录屏与局域网直播"
        case .annotate: return "在任意窗口上方直接绘制"
        case .whiteboard: return "多块画板演示与导出"
        }
    }
}

/// The window: a native sidebar and a detail column.
///
/// This was a hand-built `HStack` that had replaced `NavigationSplitView`, for
/// three stated reasons. Each has a native answer, and the hand-built version
/// was paying for not using them:
///
/// * **"It owns its own sidebar chrome."** That is the point of it. The
///   sidebar material, the selection highlight, ⌃⌘S to collapse, arrow-key
///   navigation and VoiceOver's sidebar rotor all come with it. The custom
///   version reimplemented the look and none of the behaviour.
/// * **"Its width is user-draggable."** `navigationSplitViewColumnWidth`
///   bounds it.
/// * **"It has no place for a pinned storage readout."** `safeAreaInset` on
///   the sidebar list — how Music and Mail pin their own footers.
struct AppShell: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ScanViewModel.self) private var model
    @Environment(ScreenRecorder.self) private var recorder
    @Environment(LiveBroadcaster.self) private var live
    @Environment(ScreenPenController.self) private var pen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The page this window was last showing, restored at launch the way
    /// Finder and System Settings come back to where you left them.
    @SceneStorage("selectedPage") private var savedPage: AppPage = .dashboard

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 212, ideal: 234, max: 290)
        } detail: {
            detail
        }
        .onAppear { environment.page = savedPage }
        .onChange(of: environment.page) { _, page in savedPage = page }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: selection) {
            row(.dashboard)
            Section("维护") {
                row(.junk)
                row(.uninstall)
                row(.startup)
            }
            Section("捕获") {
                row(.screenshot)
                row(.record)
            }
            Section("创作") {
                row(.annotate)
                row(.whiteboard)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarBrandHeader(statusBadge: headerStatusBadge)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Divider()
                    .opacity(0.55)
                    .padding(.horizontal, 12)
                SidebarQuarantineButton()
                StorageFooter()
            }
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
    }

    private var headerStatusBadge: (title: String, color: Color)? {
        if recorder.state.isRecording {
            return ("录制中", Theme.liveRed)
        }
        if live.isBroadcasting {
            return ("直播中", .indigo)
        }
        if pen.isActive {
            return ("画笔", .orange)
        }
        if model.isScanning {
            return ("扫描中", Theme.accent)
        }
        return nil
    }

    /// `List` selection is optional; the app always has a page. Clicking empty
    /// space in a sidebar deselects, which would otherwise blank the window.
    private var selection: Binding<AppPage?> {
        Binding(
            get: { environment.page },
            set: { if let page = $0 { environment.page = page } }
        )
    }

    private func row(_ page: AppPage) -> some View {
        let isSelected = environment.page == page
        return HStack(spacing: 9) {
            SidebarIcon(
                systemImage: page.symbolName,
                tint: page.accentColor,
                isSelected: isSelected
            )
            Text(page.title)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 4)
            trailingBadge(for: page)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .tag(page)
    }

    @ViewBuilder
    private func trailingBadge(for page: AppPage) -> some View {
        switch page {
        case .junk:
            if model.isScanning {
                SidebarLivePill(text: "扫描中", color: Theme.accent)
            } else if model.totalFoundBytes > 0 {
                SidebarCountPill(text: ByteFormat.compact(model.totalFoundBytes), tint: Theme.junk)
            } else if model.selectableCount > 0 {
                SidebarCountPill(text: "\(model.selectableCount) 项", tint: Theme.junk)
            } else if !model.findings.isEmpty {
                SidebarCountPill(text: "\(model.findings.count) 锁定", tint: .secondary)
            }
        case .record:
            if recorder.state.isRecording {
                SidebarLivePill(text: "REC", color: Theme.liveRed)
            } else if live.isBroadcasting {
                SidebarLivePill(text: "LIVE", color: .indigo)
            }
        case .annotate:
            if pen.isActive {
                SidebarLivePill(text: "绘制中", color: .orange)
            }
        case .whiteboard:
            let count = environment.whiteboard.boards.count
            if count > 1 {
                SidebarCountPill(text: "\(count)", tint: .secondary, weight: .medium)
            }
        default:
            EmptyView()
        }
    }

    // MARK: - Detail

    private var detail: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { toastOverlay }
            // Only where the permission changes what the page can see. The
            // junk page carries an inspector and places the banner in its own
            // content column — see `permissionBannerInset`.
            .permissionBannerInset(
                isEnabled: environment.page.needsFullDiskAccess && environment.page != .junk
            )
            .navigationTitle(environment.page.title)
    }

    private var toastOverlay: some View {
        let topOffset: CGFloat = (environment.page == .junk && environment.permissions.fullDiskAccess != .granted)
            ? 62
            : 12
        return ZStack(alignment: .top) {
            if let toast = environment.toast {
                ToastPill(message: toast)
                    .id(toast.id)
                    .padding(.top, topOffset)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .animation(
            reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
            value: environment.toast?.id
        )
    }

    @ViewBuilder
    private var page: some View {
        switch environment.page {
        case .dashboard:
            DashboardPage()
        case .junk:
            JunkCleanerPage()
        case .uninstall:
            UninstallPage(environment: environment)
        case .startup:
            StartupPage(environment: environment)
        case .screenshot:
            ScreenshotPage()
        case .record:
            RecordPage()
        case .annotate:
            AnnotatePage()
        case .whiteboard:
            WhiteboardPage(model: environment.whiteboard)
        }
    }
}

// MARK: - Sidebar pieces

private struct SidebarBrandHeader: View {
    let statusBadge: (title: String, color: Color)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrandMarkView(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("PureMark")
                        .font(.system(.headline, design: .rounded).weight(.semibold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                    Text("净迹")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let badge = statusBadge {
                    SidebarLivePill(text: badge.title, color: badge.color)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)

            Divider()
                .opacity(0.55)
                .padding(.horizontal, 12)
        }
    }
}

private struct SidebarIcon: View {
    let systemImage: String
    let tint: Color
    let isSelected: Bool

    @Environment(\.backgroundProminence) private var backgroundProminence

    private var isProminent: Bool { backgroundProminence == .increased }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Image(systemName: systemImage)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(isSelected ? Color.white : tint)
            .frame(width: 22, height: 22)
            .background {
                if isSelected {
                    shape.fill(
                        LinearGradient(
                            colors: [tint.opacity(0.88), tint],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(tint.opacity(0.14))
                }
            }
            .overlay(
                shape.strokeBorder(
                    isSelected
                        ? (isProminent ? Color.white.opacity(0.38) : tint.opacity(0.24))
                        : tint.opacity(0.20),
                    lineWidth: isSelected ? 0.8 : 0.6
                )
            )
            .accessibilityHidden(true)
    }
}

private struct SidebarCountPill: View {
    let text: String
    let tint: Color
    var weight: Font.Weight = .semibold

    @Environment(\.backgroundProminence) private var backgroundProminence

    private var isProminent: Bool { backgroundProminence == .increased }

    var body: some View {
        Text(text)
            .font(.caption2.weight(weight))
            .monospacedDigit()
            .foregroundStyle(isProminent ? Color.white : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                isProminent ? Color.white.opacity(0.22) : tint.opacity(0.14),
                in: Capsule()
            )
    }
}

private struct SidebarLivePill: View {
    let text: String
    let color: Color

    @Environment(\.backgroundProminence) private var backgroundProminence

    private var isProminent: Bool { backgroundProminence == .increased }

    var body: some View {
        let foreground: Color = isProminent ? .white : color
        HStack(spacing: 3) {
            PulsingStatusDot(color: foreground, size: 5)
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
        }
        .padding(.leading, 3)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .background(isProminent ? Color.white.opacity(0.22) : color.opacity(0.14), in: Capsule())
    }
}

private struct SidebarQuarantineButton: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var isHovering = false

    private var isCorrupted: Bool {
        if case .manifestCorrupted = environment.quarantineHealth { return true }
        return false
    }

    private var count: Int { environment.quarantineRecords.count }
    private var bytes: Int64 { environment.quarantineBytes }
    private var hasItems: Bool { count > 0 }

    private var iconTint: Color {
        if isCorrupted { return Theme.junk }
        return hasItems ? Theme.accent : .secondary
    }

    private var statusText: String {
        if isCorrupted { return "清单异常" }
        if hasItems {
            return bytes > 0 ? "\(count) 项 · \(ByteFormat.compact(bytes))" : "\(count) 项"
        }
        return "空"
    }

    var body: some View {
        Button {
            environment.openQuarantine(tab: .items)
        } label: {
            HStack(spacing: 9) {
                GlyphTile(
                    systemImage: isCorrupted ? "exclamationmark.triangle.fill" : "archivebox.fill",
                    tint: iconTint,
                    size: 24
                )
                Text("隔离区")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(statusText)
                    .font(.caption2.weight(isCorrupted || hasItems ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isCorrupted ? Theme.junk : (hasItems ? Theme.secondaryLabel : Theme.tertiaryLabel))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isHovering ? Color.primary.opacity(0.06) : Theme.well.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isCorrupted ? Theme.junk.opacity(0.35) : Theme.separator.opacity(0.35),
                        lineWidth: 0.6
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { isHovering = $0 }
        .padding(.horizontal, 12)
        .help("打开隔离区（⇧⌘K）")
        .accessibilityElement(children: .combine)
    }
}

/// Free space, pinned under the sidebar list.
private struct StorageFooter: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ScanViewModel.self) private var model
    @State private var isHovering = false

    var body: some View {
        Button {
            environment.page = .dashboard
            environment.refreshDiskSpace()
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                if let disk = environment.diskSpace {
                    let breakdown = disk.breakdown(
                        reclaimable: model.totalFoundBytes,
                        quarantined: environment.quarantineBytes
                    )
                    let almostFull = disk.usedFraction > 0.9

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "internaldrive")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(almostFull ? Theme.junk : .secondary)
                            .accessibilityHidden(true)
                        Text(disk.volumeName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("\(ByteFormat.compact(disk.free)) 可用")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(almostFull ? Theme.junk : Theme.success)
                    }

                    SegmentedStorageBar(
                        segments: [
                            .init(id: "other", label: "系统与应用", bytes: breakdown.systemUsed, color: almostFull ? Theme.junk : Theme.accent),
                            .init(id: "reclaimable", label: "可回收", bytes: breakdown.reclaimable, color: .orange),
                            .init(id: "quarantine", label: "隔离区", bytes: breakdown.quarantined, color: .indigo),
                        ],
                        height: 6,
                        totalOverride: disk.total
                    )
                    .accessibilityLabel("存储空间")
                    .accessibilityValue("已用 \(Int((disk.usedFraction * 100).rounded()))%")

                    Text("已用 \(Int((disk.usedFraction * 100).rounded()))% · \(ByteFormat.compact(disk.used)) / \(ByteFormat.compact(disk.total))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("正在读取磁盘…")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering ? Color.primary.opacity(0.06) : Theme.well.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.35), lineWidth: 0.6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 12)
        .help("查看总览与空间分布")
    }
}
