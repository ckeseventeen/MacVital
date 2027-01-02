import SwiftUI
import MacVitalKit

struct DashboardHeroCard: View {
    let disk: DiskSpace.Snapshot?
    let model: ScanViewModel
    let quarantineBytes: Int64
    let onStartScan: () -> Void
    let onReviewResults: () -> Void
    let onStopScan: () -> Void

    private var almostFull: Bool { (disk?.usedFraction ?? 0) > 0.9 }
    private var hasFindings: Bool { model.selectableCount > 0 }
    private var hasLockedOnlyFindings: Bool { !hasFindings && !model.findings.isEmpty }
    private var hasScanWarnings: Bool { !hasFindings && model.phase == .results && !model.scanWarnings.isEmpty }
    private var needsAttentionFromScan: Bool { hasLockedOnlyFindings || hasScanWarnings }
    private var clampedProgress: Double { min(max(model.progressFraction, 0), 1) }

    private var accent: Color {
        if model.isScanning { return Theme.accent }
        if almostFull || hasFindings || needsAttentionFromScan { return Theme.junk }
        return Theme.accent
    }

    private var ringGradient: LinearGradient {
        if model.isScanning { return Theme.brandGradient }
        if almostFull || hasFindings || needsAttentionFromScan { return Theme.warningGradient }
        return Theme.brandGradient
    }

    private var ringValue: Double {
        if model.isScanning { return min(max(model.progressFraction, 0.02), 1) }
        return disk?.usedFraction ?? 0
    }

    private var statusBadge: (text: String, systemImage: String, tint: Color) {
        if model.isScanning {
            return ("正在扫描", "sparkle.magnifyingglass", Theme.accent)
        }
        if almostFull {
            return ("磁盘紧张", "exclamationmark.triangle.fill", Theme.junk)
        }
        if hasFindings {
            return ("发现可回收空间", "sparkles", Theme.junk)
        }
        if hasLockedOnlyFindings {
            return ("发现已锁定项目", "lock.fill", Theme.junk)
        }
        if hasScanWarnings {
            return ("扫描未完整完成", "exclamationmark.triangle.fill", Theme.junk)
        }
        return ("存储健康", "checkmark.shield.fill", Theme.success)
    }

    private var headline: String {
        if model.isScanning {
            return "正在安全扫描你的 Mac"
        }
        if hasFindings {
            if model.totalFoundBytes > 0 {
                return "发现 \(ByteFormat.string(model.totalFoundBytes)) 可回收空间"
            }
            return "发现 \(model.selectableCount) 项可清理项目"
        }
        if hasLockedOnlyFindings {
            return "发现 \(model.findings.count) 项（当前均已锁定）"
        }
        if hasScanWarnings {
            return "扫描未完整完成"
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
            return "上次扫描耗时 \(String(format: "%.1f", model.lastScanDuration)) 秒，共 \(model.findings.count) 项（可清理 \(model.selectableCount) 项）；清理先移入隔离区，可随时还原。"
        }
        if hasLockedOnlyFindings {
            return "上次扫描耗时 \(String(format: "%.1f", model.lastScanDuration)) 秒，命中项目均受规则保护、正在使用或缺少权限。"
        }
        if hasScanWarnings {
            return model.scanWarnings.first ?? "部分目录未能扫描，可前往垃圾清理页查看详情或授权后重试。"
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
                        ProgressView(value: clampedProgress)
                            .progressViewStyle(.linear)
                            .tint(Theme.accent)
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
                        } else if needsAttentionFromScan {
                            Button(action: onReviewResults) {
                                Label("查看扫描结果", systemImage: "arrow.right.circle.fill")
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

    // MARK: - Subviews

    private var ring: some View {
        ProgressRing(
            value: ringValue,
            lineWidth: 11,
            tint: accent,
            gradient: ringGradient
        ) {
            VStack(spacing: 2) {
                if model.isScanning {
                    Text("\(Int((clampedProgress * 100).rounded()))%")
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
                ? "已完成 \(Int((clampedProgress * 100).rounded()))%"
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
        let breakdown = disk.breakdown(reclaimable: model.totalFoundBytes, quarantined: quarantineBytes)
        let systemTint = almostFull ? Theme.junk : Theme.accent
        let segments: [SegmentedStorageBar.Segment] = [
            .init(id: "system", label: "系统与应用", bytes: breakdown.systemUsed, color: systemTint),
            .init(id: "reclaimable", label: "可回收", bytes: breakdown.reclaimable, color: .orange),
            .init(id: "quarantine", label: "隔离区", bytes: breakdown.quarantined, color: .indigo),
            .init(id: "free", label: "可用空间", bytes: breakdown.free, color: Theme.success.opacity(0.55)),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            SegmentedStorageBar(segments: segments, height: 10, totalOverride: disk.total)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    legendItems(breakdown: breakdown, systemTint: systemTint)
                    Spacer(minLength: 0)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .leading),
                    ],
                    alignment: .leading,
                    spacing: 6
                ) {
                    legendItems(breakdown: breakdown, systemTint: systemTint)
                }
            }
        }
    }

    @ViewBuilder
    private func legendItems(breakdown: DiskSpace.Snapshot.Breakdown, systemTint: Color) -> some View {
        legendDot(label: "系统与应用", bytes: breakdown.systemUsed, color: systemTint)
        if breakdown.reclaimable > 0 {
            legendDot(label: "可回收", bytes: breakdown.reclaimable, color: .orange)
        }
        if breakdown.quarantined > 0 {
            legendDot(label: "隔离区", bytes: breakdown.quarantined, color: .indigo)
        }
        legendDot(label: "可用", bytes: breakdown.free, color: Theme.success)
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
