import SwiftUI
import MacVitalKit

struct DashboardNetworkCard: View {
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
                        .foregroundStyle(showInMenuBar ? Theme.accent : Theme.secondaryLabel)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            showInMenuBar ? Theme.accent.opacity(0.13) : Theme.well,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                showInMenuBar ? Theme.accent.opacity(0.25) : Theme.separator.opacity(0.4),
                                lineWidth: 0.6
                            )
                        )
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help("切换菜单栏实时网速显示")
                }

                LiveNetworkTelemetryBody(monitor: monitor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Isolates 1 Hz observation reads so the outer card, shadow, and header stay static.
private struct LiveNetworkTelemetryBody: View {
    let monitor: NetworkSpeedMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                minimumScale: 1_024,
                capacity: monitor.historyLimit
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

// MARK: - Safety card

struct DashboardSafetyCard: View {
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
                    columns: [GridItem(.adaptive(minimum: 138), spacing: 8)],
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
                            symbol: "record.circle",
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
                            tint: Theme.accent
                        )
                    }
                    .buttonStyle(.plain)
                    .help(environment.settings.advisorMode.detail)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var quarantineSummaryButton: some View {
        let count = environment.quarantineRecords.count
        let bytes = environment.quarantineBytes
        let hasItems = count > 0
        let tint: Color = isQuarantineCorrupted ? Theme.junk : (hasItems ? Theme.accent : Theme.success)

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
                            : (hasItems
                                ? (bytes > 0 ? "暂存 \(ByteFormat.string(bytes))" : "暂存 \(count) 项")
                                : "隔离区为空")
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(isQuarantineCorrupted ? Theme.junk : Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)

                    Text(
                        isQuarantineCorrupted
                            ? "已暂停写入与自动清扫，点击查看详情"
                            : (hasItems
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
