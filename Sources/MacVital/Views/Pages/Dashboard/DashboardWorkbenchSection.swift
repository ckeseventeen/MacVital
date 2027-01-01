import SwiftUI
import MacVitalKit

struct DashboardWorkbenchSection: View {
    let environment: AppEnvironment
    let model: ScanViewModel
    let recorder: ScreenRecorder
    let live: LiveBroadcaster
    let pen: ScreenPenController
    let shots: ScreenshotService
    let onQuickRegionCapture: () -> Void

    private var junkBadge: String? {
        if model.isScanning { return "扫描中" }
        guard model.selectableCount > 0 else { return nil }
        return model.totalFoundBytes > 0 ? ByteFormat.compact(model.totalFoundBytes) : "\(model.selectableCount) 项"
    }

    private var quarantineBadge: String? {
        let count = environment.quarantineRecords.count
        guard count > 0 else { return nil }
        return environment.quarantineBytes > 0 ? ByteFormat.compact(environment.quarantineBytes) : "\(count) 项"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "快捷工作台", systemImage: "square.grid.2x2.fill", tint: Theme.accent)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 205, maximum: 260), spacing: 14)],
                spacing: 14
            ) {
                WorkbenchCard(
                    title: AppPage.junk.title,
                    subtitle: AppPage.junk.tagline,
                    symbol: AppPage.junk.symbolName,
                    tint: AppPage.junk.accentColor,
                    badge: junkBadge,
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
                    subtitle: shots.latest != nil ? "已有最新截图，点击查看或标注" : AppPage.screenshot.tagline,
                    symbol: AppPage.screenshot.symbolName,
                    tint: AppPage.screenshot.accentColor,
                    badge: nil,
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
                    subtitle: pen.isActive ? "屏幕画笔绘制中，点击管理" : AppPage.annotate.tagline,
                    symbol: AppPage.annotate.symbolName,
                    tint: AppPage.annotate.accentColor,
                    badge: nil,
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
                    badge: quarantineBadge,
                    isLive: false,
                    action: { environment.openQuarantine(tab: .items) }
                )
            }
        }
    }
}

/// Uses a ZStack with sibling buttons so the whole card is keyboard/VoiceOver
/// accessible without nesting a quick-action Button inside another Button.
/// Hover lift and press scaling live on the outer ZStack so the quick-action
/// pill stays visually coupled with the card surface.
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

    @State private var isCardPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 8) {
                        GlyphTile(systemImage: symbol, tint: tint, size: 34, prominent: isLive)
                            .accessibilityHidden(true)
                        Spacer(minLength: 4)
                        if let quickActionTitle, quickAction != nil {
                            quickActionPillLabel(title: quickActionTitle)
                                .hidden()
                                .accessibilityHidden(true)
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
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(PressTrackingButtonStyle(isPressed: $isCardPressed))

            if let quickActionTitle, let quickAction {
                Button(action: quickAction) {
                    quickActionPillLabel(title: quickActionTitle)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(quickActionDisabled)
                .accessibilityLabel("\(title)\(quickActionTitle)")
                .frame(height: 34)
                .padding(14)
            }
        }
        .glassPanel(cornerRadius: 14, tinted: isLive ? tint : nil)
        .hoverLift(cornerRadius: 14, tint: tint)
        .scaleEffect(isCardPressed && !reduceMotion ? 0.975 : 1)
        .animation(
            reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.72),
            value: isCardPressed
        )
        .onDisappear { isCardPressed = false }
    }

    private func quickActionPillLabel(title: String) -> some View {
        HStack(spacing: 4) {
            if let quickActionSymbol {
                Image(systemName: quickActionSymbol)
                    .font(.caption2.weight(.semibold))
            }
            Text(title)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(isLive ? Color.white : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isLive ? tint : tint.opacity(0.14), in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                isLive ? Color.white.opacity(0.24) : tint.opacity(0.25),
                lineWidth: 0.6
            )
        )
    }
}

private struct PressTrackingButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressed = pressed
            }
    }
}
