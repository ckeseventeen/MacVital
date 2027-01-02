import SwiftUI
import AppKit
import MacVitalKit

/// App icon mark with a safe fallback for previews or pre-launch contexts.
struct BrandMarkView: View {
    var size: CGFloat = 30

    var body: some View {
        let app: NSApplication? = NSApp
        if let icon = app?.applicationIconImage {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .shadow(color: Theme.cardShadow, radius: 4, x: 0, y: 2)
                .accessibilityHidden(true)
        } else {
            let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: size, height: size)
                .background(Theme.brandGradient, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                .shadow(color: Theme.brandEnd.opacity(0.28), radius: 5, x: 0, y: 2)
                .accessibilityHidden(true)
        }
    }
}

/// Live activity dot with a gentle breathing halo that respects Reduce Motion.
struct PulsingStatusDot: View {
    let color: Color
    var size: CGFloat = 7

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(color.opacity(0.45))
                    .frame(width: size, height: size)
                    .scaleEffect(isPulsing ? 2.15 : 1.0)
                    .opacity(isPulsing ? 0.0 : 0.7)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2, height: size * 2)
        .onAppear { startAnimationIfNeeded() }
        .onDisappear { isPulsing = false }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                isPulsing = false
            } else {
                startAnimationIfNeeded()
            }
        }
        .accessibilityHidden(true)
    }

    private func startAnimationIfNeeded() {
        guard !reduceMotion, !isPulsing else { return }
        withAnimation(.easeOut(duration: 1.45).repeatForever(autoreverses: false)) {
            isPulsing = true
        }
    }
}

/// Multi-segment capsule bar with minimum visible widths and hover highlighting.
struct SegmentedStorageBar: View {
    struct Segment: Identifiable, Equatable {
        let id: String
        let label: String
        let bytes: Int64
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 10
    var totalOverride: Int64? = nil
    var highlightedID: String? = nil

    @State private var hoveredID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleSegments: [Segment] {
        segments.filter { $0.bytes > 0 }
    }

    private var denominator: Int64 {
        let sum = visibleSegments.reduce(Int64(0)) { $0 + $1.bytes }
        return max(totalOverride ?? sum, sum, 1)
    }

    var body: some View {
        let activeID = highlightedID ?? hoveredID
        GeometryReader { proxy in
            let spacing: CGFloat = 2
            let widths = Self.widths(
                values: visibleSegments.map(\.bytes),
                denominator: denominator,
                totalWidth: proxy.size.width,
                spacing: spacing,
                minWidth: 4
            )
            HStack(spacing: spacing) {
                ForEach(Array(visibleSegments.enumerated()), id: \.element.id) { index, segment in
                    let isHighlighted = activeID == segment.id
                    let isDimmed = activeID != nil && !isHighlighted
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [segment.color.opacity(0.88), segment.color],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: widths[index], height: height)
                        .opacity(isDimmed ? 0.34 : 1.0)
                        .overlay(
                            RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                                .strokeBorder(Color.white.opacity(isHighlighted ? 0.45 : 0.14), lineWidth: 0.6)
                        )
                        .onHover { hovering in
                            if hovering {
                                hoveredID = segment.id
                            } else if hoveredID == segment.id {
                                hoveredID = nil
                            }
                        }
                        .help("\(segment.label)：\(ByteFormat.string(segment.bytes))")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: height)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .clipShape(Capsule())
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.85), value: activeID)
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85), value: visibleSegments)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("空间分布")
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        visibleSegments
            .map { "\($0.label) \(ByteFormat.compact($0.bytes))" }
            .joined(separator: "，")
    }

    nonisolated static func widths(
        values: [Int64],
        denominator: Int64,
        totalWidth: CGFloat,
        spacing: CGFloat,
        minWidth: CGFloat
    ) -> [CGFloat] {
        StorageBarLayout.widths(
            values: values,
            denominator: denominator,
            totalWidth: totalWidth,
            spacing: spacing,
            minWidth: minWidth
        )
    }
}

/// Lightweight real-time sparkline built with SwiftUI Canvas.
struct SparklineSeries: Sendable {
    let values: [Double]
    let color: Color
    var fillOpacity: Double = 0.22
}

struct SparklineView: View {
    let series: [SparklineSeries]
    var minimumScale: Double = 1_024
    var gridLines: Int = 2
    var capacity: Int = 30

    var body: some View {
        let series = self.series
        let minimumScale = self.minimumScale
        let gridLines = self.gridLines
        let capacity = self.capacity
        Canvas { context, size in
            guard size.width > 12, size.height > 12 else { return }

            let insetTop: CGFloat = 6
            let insetBottom: CGFloat = 5
            let insetTrailing: CGFloat = 5
            let plotWidth = max(size.width - insetTrailing, 1)
            let plotHeight = max(size.height - insetTop - insetBottom, 1)

            // Faint horizontal guide lines.
            if gridLines > 0 {
                for index in 1...gridLines {
                    let y = insetTop + plotHeight * CGFloat(index) / CGFloat(gridLines + 1)
                    var guide = Path()
                    guide.move(to: CGPoint(x: 0, y: y))
                    guide.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(
                        guide,
                        with: .color(Color.primary.opacity(0.06)),
                        style: StrokeStyle(lineWidth: 0.75, dash: [3, 4])
                    )
                }
            }

            // Baseline.
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: size.height - insetBottom))
            baseline.addLine(to: CGPoint(x: size.width, y: size.height - insetBottom))
            context.stroke(baseline, with: .color(Color.primary.opacity(0.09)), lineWidth: 0.75)

            var maxValue: Double = 0
            var maxCount = 0
            for item in series {
                if item.values.count > maxCount {
                    maxCount = item.values.count
                }
                for value in item.values where value.isFinite && value > maxValue {
                    maxValue = value
                }
            }
            let baseScale = minimumScale.isFinite ? max(minimumScale, 1) : 1
            let peak = max(maxValue, baseScale) * 1.15
            let totalSlots = max(capacity, maxCount, 2)
            let stepX = plotWidth / CGFloat(totalSlots - 1)

            for item in series {
                let values = item.values
                guard !values.isEmpty else { continue }

                let points: [CGPoint] = {
                    if values.count == 1 {
                        let safe = values[0].isFinite ? max(values[0], 0) : 0
                        let clamped = min(safe / peak, 1)
                        let y = size.height - insetBottom - plotHeight * CGFloat(clamped)
                        return [CGPoint(x: max(plotWidth - stepX, 0), y: y), CGPoint(x: plotWidth, y: y)]
                    }
                    let startIndex = totalSlots - values.count
                    return values.enumerated().map { index, value in
                        let safe = value.isFinite ? max(value, 0) : 0
                        let clamped = min(safe / peak, 1)
                        let y = size.height - insetBottom - plotHeight * CGFloat(clamped)
                        return CGPoint(x: CGFloat(startIndex + index) * stepX, y: y)
                    }
                }()

                let linePath = Self.smoothPath(through: points)

                var fillPath = linePath
                fillPath.addLine(to: CGPoint(x: points.last?.x ?? plotWidth, y: size.height - insetBottom))
                fillPath.addLine(to: CGPoint(x: points.first?.x ?? 0, y: size.height - insetBottom))
                fillPath.closeSubpath()

                let gradient = Gradient(colors: [
                    item.color.opacity(item.fillOpacity),
                    item.color.opacity(0.0),
                ])
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: insetTop),
                        endPoint: CGPoint(x: 0, y: size.height - insetBottom)
                    )
                )

                context.stroke(
                    linePath,
                    with: .color(item.color),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )

                if let last = points.last {
                    let halo = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
                    context.fill(Path(ellipseIn: halo), with: .color(item.color.opacity(0.24)))
                    let dot = CGRect(x: last.x - 2.3, y: last.y - 2.3, width: 4.6, height: 4.6)
                    context.fill(Path(ellipseIn: dot), with: .color(item.color))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private nonisolated static func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let mid = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.addQuadCurve(to: mid, control: current)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}

/// Subtle tactile scale feedback for interactive cards and action buttons.
struct PressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.72),
                value: configuration.isPressed
            )
    }
}

/// Hover rim glow and delicate lift for interactive macOS surface cards.
struct HoverLiftModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay(
                shape.strokeBorder(isHovering ? tint.opacity(0.45) : Color.clear, lineWidth: 1.2)
            )
            .shadow(
                color: isHovering ? tint.opacity(0.14) : Color.clear,
                radius: isHovering ? 12 : 0,
                x: 0,
                y: isHovering ? 4 : 0
            )
            .scaleEffect(isHovering && !reduceMotion ? 1.008 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8),
                value: isHovering
            )
            .onHover { isHovering = $0 }
    }
}

extension View {
    func hoverLift(cornerRadius: CGFloat = Theme.Radius.card, tint: Color = Theme.accent) -> some View {
        modifier(HoverLiftModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Transient floating pill toast displayed near the top edge of the detail pane.
struct ToastPill: View {
    let message: AppEnvironment.ToastMessage

    private var tintColor: Color {
        switch message.tint {
        case .accent: return Theme.accent
        case .success: return Theme.success
        case .warning: return Theme.junk
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: message.systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(tintColor)
                .accessibilityHidden(true)
            Text(message.text)
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .floatingGlass(cornerRadius: 999)
        .accessibilityElement(children: .combine)
        .onAppear {
            let app: NSApplication? = NSApp
            guard let app else { return }
            NSAccessibility.post(
                element: app.mainWindow ?? app.keyWindow ?? app,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message.text,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ]
            )
        }
    }
}

/// Self-contained overlay that isolates `environment.toast` observation so
/// showing or dismissing a toast does not invalidate the surrounding shell.
struct ToastOverlay: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let toast = environment.toast {
                ToastPill(message: toast)
                    .id(toast.id)
                    .padding(.top, 12)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .animation(
            reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
            value: environment.toast?.id
        )
    }
}
