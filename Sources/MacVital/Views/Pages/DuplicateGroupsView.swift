import AppKit
import MacVitalKit
import QuickLook
import SwiftUI

/// Grouped view for duplicate files organized by SHA-256 content digest.
///
/// The elected keeper is displayed as a protected, non-selectable reference row
/// so users can visually compare what stays versus which copies will move to
/// quarantine.
struct DuplicateGroupsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ScanViewModel.self) private var model

    let findings: [Finding]
    @Binding var rowSelection: Set<Finding.ID>

    @State private var quickLookURL: URL?

    var body: some View {
        let groups = DuplicateGroup.build(from: findings)
        let allSelectableIDs = groups.reduce(into: Set<UUID>()) { result, group in
            result.formUnion(group.selectableIDs)
        }
        let allCopiesCount = groups.reduce(0) { $0 + $1.duplicates.count }
        let totalReclaimable = groups.reduce(Int64(0)) { $0 + $1.totalReclaimableBytes }
        let allSelected = !allSelectableIDs.isEmpty && allSelectableIDs.isSubset(of: model.selection)

        VStack(spacing: 0) {
            summaryStrip(
                groupCount: groups.count,
                copyCount: allCopiesCount,
                reclaimableBytes: totalReclaimable,
                allSelectableIDs: allSelectableIDs,
                allSelected: allSelected
            )
            Divider()

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(groups) { group in
                        groupCard(group)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .quickLookPreview($quickLookURL)
    }

    private func summaryStrip(
        groupCount: Int,
        copyCount: Int,
        reclaimableBytes: Int64,
        allSelectableIDs: Set<UUID>,
        allSelected: Bool
    ) -> some View {
        HStack(spacing: 12) {
            GlyphTile(systemImage: "doc.on.doc.fill", tint: ScanCategory.duplicateFiles.tint, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(groupCount) 组重复文件 · \(copyCount) 个可清理副本")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.label)
                Text("共可回收 \(ByteFormat.string(reclaimableBytes)) · 每组最老的「保留原件」已自动保护")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if !allSelectableIDs.isEmpty {
                Button(allSelected ? "取消全部副本" : "勾选全部副本") {
                    if allSelected {
                        model.deselect(ids: allSelectableIDs)
                    } else {
                        for finding in findings where allSelectableIDs.contains(finding.id) && !model.selection.contains(finding.id) {
                            model.toggle(finding)
                        }
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.well.opacity(0.42))
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let groupSelectable = group.selectableIDs
        let groupAllSelected = !groupSelectable.isEmpty && groupSelectable.isSubset(of: model.selection)
        let iconPath = group.keeperPath ?? group.duplicates.first?.item.path

        return Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if let iconPath {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: iconPath))
                            .resizable()
                            .frame(width: 28, height: 28)
                            .accessibilityHidden(true)
                    } else {
                        GlyphTile(systemImage: "doc.on.doc", tint: ScanCategory.duplicateFiles.tint, size: 28)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(group.keeperDisplayName)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.label)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(group.duplicates.count) 个副本 · 可回收 \(ByteFormat.string(group.totalReclaimableBytes))")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.junk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Theme.junk.opacity(0.12), in: Capsule())
                        }
                        if let digest = group.digest, !digest.isEmpty {
                            Text("SHA-256 \(String(digest.prefix(8)))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(Theme.tertiaryLabel)
                        }
                    }

                    Spacer(minLength: 8)

                    if !groupSelectable.isEmpty {
                        Button(groupAllSelected ? "取消本组" : "全选本组副本") {
                            if groupAllSelected {
                                model.deselect(ids: groupSelectable)
                            } else {
                                for finding in group.duplicates where groupSelectable.contains(finding.id) && !model.selection.contains(finding.id) {
                                    model.toggle(finding)
                                }
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }

                if let keeperPath = group.keeperPath {
                    keeperRow(path: keeperPath, displayName: group.keeperDisplayName)
                }

                VStack(spacing: 4) {
                    ForEach(group.duplicates) { finding in
                        duplicateRow(finding)
                    }
                }
            }
        }
    }

    private func keeperRow(path: String, displayName: String) -> some View {
        let url = URL(fileURLWithPath: path)
        return HStack(spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.callout)
                .foregroundStyle(Theme.success)
                .frame(width: 18)
                .accessibilityHidden(true)

            Text("保留原件")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.success)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.success.opacity(0.14), in: Capsule())

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(PathRedaction.abbreviate(path))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button {
                quickLookURL = url
            } label: {
                Image(systemName: "eye")
            }
            .buttonStyle(.plain)
            .help("快速查看保留原件")

            Button("访达") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .buttonStyle(.link)
            .controlSize(.small)
            .help("在访达中显示保留原件")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.success.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(Theme.success.opacity(0.22), lineWidth: 0.6)
        )
    }

    private func duplicateRow(_ finding: Finding) -> some View {
        let isChecked = model.selection.contains(finding.id)
        let isFocused = rowSelection.contains(finding.id)

        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { model.selection.contains(finding.id) },
                set: { _ in model.toggle(finding) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!finding.isSelectable)
            .help(finding.isSelectable ? "勾选以移入隔离区" : finding.decision.rationale)
            .accessibilityLabel("清理副本 \(finding.item.displayName)")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    if !finding.isSelectable {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(finding.item.displayName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(finding.item.abbreviatedPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Text(finding.item.lastModified?.formatted(date: .numeric, time: .omitted) ?? "—")
                .font(.caption)
                .foregroundStyle(Theme.tertiaryLabel)
                .monospacedDigit()

            Text(ByteFormat.string(finding.item.sizeBytes))
                .font(.callout.monospacedDigit())
                .foregroundStyle(isChecked ? Theme.junk : Theme.label)
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            isFocused ? Theme.accent.opacity(0.11) : Theme.well.opacity(0.35),
            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(isFocused ? Theme.accent.opacity(0.38) : Color.clear, lineWidth: 0.8)
        )
        .opacity(finding.isSelectable ? 1 : 0.6)
        .contentShape(Rectangle())
        .onTapGesture {
            rowSelection = [finding.id]
        }
        .contextMenu {
            if finding.isSelectable {
                Button(isChecked ? "取消勾选" : "勾选") {
                    model.toggle(finding)
                }
                Divider()
            }
            Button("快速查看") {
                quickLookURL = finding.item.url
            }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([finding.item.url])
            }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(finding.item.path, forType: .string)
                environment.showToast("已拷贝路径", systemImage: "doc.on.doc", tint: .accent)
            }
            Divider()
            Button("忽略此路径（以后不再扫描）") {
                model.ignore([finding])
            }
        }
    }
}
