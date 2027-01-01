import SwiftUI
import MacVitalKit

struct DashboardSpaceSection: View {
    let model: ScanViewModel
    @Binding var highlightedCategory: ScanCategory?
    let onSelectCategory: (ScanCategory) -> Void

    private var segments: [ScanViewModel.CategorySummary] {
        model.selectableCategorySegments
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

    // MARK: - Distribution

    private var distributionContent: some View {
        let total = max(model.totalFoundBytes, 1)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "可回收空间分布", systemImage: "chart.bar.fill", tint: Theme.junk)
                Spacer()
                Text("点击类别直达筛选列表")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if !model.proportionSegments.isEmpty {
                CategoryProportionBar(
                    segments: model.proportionSegments,
                    height: 11,
                    highlightedCategory: highlightedCategory
                )
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 10)],
                spacing: 10
            ) {
                ForEach(segments) { segment in
                    let hasBytes = segment.selectableBytes > 0 && model.totalFoundBytes > 0
                    let share = hasBytes ? Double(segment.selectableBytes) / Double(total) : 0
                    let roundedPercent = Int((share * 100).rounded())
                    let percentText = roundedPercent == 0 ? "<1%" : "\(roundedPercent)%"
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
                                Text(
                                    hasBytes
                                        ? "\(segment.selectableCount) 项 · \(percentText)"
                                        : "无体积占用"
                                )
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text(
                                segment.selectableBytes > 0
                                    ? ByteFormat.compact(segment.selectableBytes)
                                    : "\(segment.selectableCount) 项"
                            )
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

    // MARK: - Scope

    private var scopeContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "扫描范围", systemImage: "checklist", tint: Theme.accent)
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
