import SwiftUI
import MacVitalKit

struct DashboardRecentActivityCard: View {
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
