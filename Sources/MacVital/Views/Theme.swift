import SwiftUI
import AppKit

/// Design tokens, expressed in the system's own vocabulary.
///
/// This used to be the Tidy spec transcribed into fixed hex pairs — a hand
/// approximation of `labelColor`, `separatorColor`, `windowBackgroundColor` and
/// the rest. The approximations were close, and closeness was the problem: a
/// hex value does not know about Increase Contrast, Reduce Transparency,
/// vibrancy on a material, or the accent colour the user picked. The system
/// colours do, and they are what every Apple app is drawn with.
///
/// The names stay so the call sites did not have to change. What they resolve
/// to is the part that moved.
enum Theme {

    // MARK: - Brand

    /// The accent colour — buttons, selection, progress.
    ///
    /// The brand blue now lives in the `AccentColor` asset rather than here.
    /// That is the channel macOS gives an app for this: users on "Multicolor"
    /// see the brand, users who chose an accent in System Settings see theirs.
    /// A hardcoded hex ignored that choice in this app alone.
    static let accent = Color.accentColor
    /// Brand blue gradient echoing Tools/MakeAppIcon.swift.
    static let brandStart = Color(hex: 0x61A8FC)
    static let brandEnd = Color(hex: 0x2166D9)
    static let brandGradient = LinearGradient(
        colors: [brandStart, brandEnd],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Reclaimable space — the number the user is here to reduce.
    static let junk = Color.orange
    static let warningGradient = LinearGradient(
        colors: [Color(hex: 0xFFB340), Color(hex: 0xF57C00)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Free space, success.
    static let success = Color.green
    static let successGradient = LinearGradient(
        colors: [Color(hex: 0x34D399), Color(hex: 0x16A34A)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let indigoGradient = LinearGradient(
        colors: [Color(hex: 0x7C74F9), Color(hex: 0x4F46E5)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Live recording indicator red.
    static let liveRed = Color(hex: 0xFF3B30)
    /// Download telemetry cyan-blue.
    static let cyanTint = Color(hex: 0x0EA5E9)

    // MARK: - Surfaces

    /// Window background.
    static let canvas = Color(nsColor: .windowBackgroundColor)
    /// Content surfaces.
    static let surface = Color(nsColor: .controlBackgroundColor)
    /// Layered card fill: crisp white lift in Light Mode, cool charcoal float in Dark Mode.
    static let cardFill = Color.adaptive(
        light: Color.white.opacity(0.84),
        dark: Color(hex: 0x1F2229).opacity(0.76)
    )
    /// Specular rim along card borders.
    static let cardRimTop = Color.adaptive(
        light: Color.white.opacity(0.95),
        dark: Color.white.opacity(0.14)
    )
    static let cardRimBottom = Color.adaptive(
        light: Color.black.opacity(0.08),
        dark: Color.white.opacity(0.05)
    )
    static let cardRimGradient = LinearGradient(
        colors: [cardRimTop, cardRimBottom],
        startPoint: .top,
        endPoint: .bottom
    )
    static let cardShadow = Color.adaptive(
        light: Color.black.opacity(0.055),
        dark: Color.black.opacity(0.32)
    )
    static let elevatedShadow = Color.adaptive(
        light: Color.black.opacity(0.09),
        dark: Color.black.opacity(0.45)
    )
    /// A recessed fill inside a surface — stat tiles, chips, icon tiles.
    ///
    /// A system fill rather than a flat colour: it is translucent, so it reads
    /// correctly on whatever it sits on, and it strengthens under Increase
    /// Contrast. The dark-mode separation problem the old hex pair needed a
    /// hand-tuned step for is what the fill colours are designed around.
    static let well = Color(nsColor: .tertiarySystemFill)

    // MARK: - Text

    static let label = Color(nsColor: .labelColor)
    static let secondaryLabel = Color(nsColor: .secondaryLabelColor)
    static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)

    // MARK: - Lines

    static let separator = Color(nsColor: .separatorColor)
    static let strongSeparator = Color(nsColor: .gridColor)

    // MARK: - Geometry

    /// Glass wants larger radii than flat cards — a tight corner makes the
    /// refraction read as a hard edge instead of a lens.
    enum Radius {
        static let card: CGFloat = 16
        static let tile: CGFloat = 11
        static let chip: CGFloat = 8
        static let control: CGFloat = 9
    }

    // Type is not a token here any more. Text uses the system's semantic
    // styles — `.body`, `.callout`, `.headline` — which track the user's
    // text size and the platform's own ramp, instead of a hand-shifted copy
    // of it.

    /// Spacing scale. Everything got a step wider than the first pass: the
    /// complaint was that the UI felt cramped, and the fix for cramped is
    /// whitespace, not smaller type.
    enum Metric {
        static let pagePaddingH: CGFloat = 36
        static let pagePaddingV: CGFloat = 32
        /// Between major blocks on a page.
        static let sectionSpacing: CGFloat = 30
        /// Between cards in a grid.
        static let gridSpacing: CGFloat = 14
        static let cardPadding: CGFloat = 20
    }

}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// Resolves per appearance at draw time, so a single token works in both
    /// modes without threading `@Environment(\.colorScheme)` through every view.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(isDark ? dark : light)
        })
    }
}

// MARK: - Reusable pieces

/// The ring used for storage and for the junk total. Value is 0...1.
struct ProgressRing<Center: View>: View {
    let value: Double
    var lineWidth: CGFloat = 9
    var tint: Color = Theme.accent
    var gradient: LinearGradient? = nil
    var showsGlow: Bool = true
    @ViewBuilder var center: Center

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clamped: Double { min(max(value, 0), 1) }

    private var activeStyle: AnyShapeStyle {
        if let gradient {
            return AnyShapeStyle(gradient)
        }
        return AnyShapeStyle(tint)
    }

    var body: some View {
        let strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            if showsGlow, clamped > 0.01 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(tint.opacity(0.32), style: strokeStyle)
                    .rotationEffect(.degrees(-90))
                    .blur(radius: 6)
            }
            Circle()
                .trim(from: 0, to: max(clamped, 0.004))
                .stroke(activeStyle, style: strokeStyle)
                .rotationEffect(.degrees(-90))
                .animation(
                    reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.85),
                    value: clamped
                )
            center
        }
    }
}

/// Small square glyph tile — the spec puts one in front of every list row and
/// quick action.
struct GlyphTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 32
    var prominent: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: systemImage)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : tint)
            .frame(width: size, height: size)
            .background {
                if prominent {
                    shape.fill(
                        LinearGradient(
                            colors: [tint.opacity(0.86), tint],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(
                        LinearGradient(
                            colors: [tint.opacity(0.20), tint.opacity(0.09)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    prominent ? Color.white.opacity(0.28) : tint.opacity(0.22),
                    lineWidth: 0.75
                )
            )
            .shadow(color: prominent ? tint.opacity(0.28) : Color.clear, radius: 5, x: 0, y: 2)
    }
}

/// Reusable label for card groups. The icon gives dense pages a stable visual
/// landmark without turning every section into another oversized heading.
struct SectionTitle: View {
    let title: String
    let systemImage: String
    var tint: Color = Theme.accent

    var body: some View {
        HStack(spacing: 8) {
            GlyphTile(systemImage: systemImage, tint: tint, size: 22)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(Theme.label)
        }
    }
}
