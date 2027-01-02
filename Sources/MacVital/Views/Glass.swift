import SwiftUI

/// Surfaces, sorted by which layer of the window they belong to.
///
/// Apple's Liquid Glass guidance draws one line and this file follows it:
/// glass is for the **navigation layer** — controls that float above content,
/// like toolbars, sidebars and palettes — and **not for the content layer**.
/// Glass on content competes with the content for attention and, stacked, turns
/// to mud.
///
/// The first version of this app put glass on every card on the page. It was
/// wired correctly and the result still read as flat, because glass with
/// nothing interesting behind it is just a lighter rectangle — so a gradient
/// backdrop was added purely to give the cards something to refract. That was
/// solving the wrong problem. In a `NavigationSplitView` with a real toolbar,
/// the system already puts glass where it belongs; content gets ordinary,
/// calm surfaces, which is what every Apple app does.
extension View {

    /// A content card: grouped information or an action tile on a page.
    ///
    /// Uses an adaptive layered fill, directional rim highlight, and soft
    /// ambient shadow so cards float cleanly in both light and dark modes
    /// without stacking heavy blur materials.
    ///
    /// `tinted` washes the card in a soft directional hue — ideal for hover or
    /// status emphasis.
    func glassPanel(cornerRadius: CGFloat = Theme.Radius.card, tinted: Color? = nil) -> some View {
        modifier(GlassPanelModifier(cornerRadius: cornerRadius, tinted: tinted))
    }

    /// Elevated hero card with subtle dual-point ambient radial glows.
    func heroPanel(cornerRadius: CGFloat = 20, accent: Color = Theme.accent) -> some View {
        modifier(HeroPanelModifier(cornerRadius: cornerRadius, accent: accent))
    }

    /// Real Liquid Glass, for chrome that genuinely floats over other content:
    /// the screen pen palette sits above every app on screen, the screenshot
    /// editor's tool strip above the image being marked up, and transient toasts.
    ///
    /// Falls back to a material below macOS 26, which is what floating chrome
    /// looked like before the glass API existed.
    func floatingGlass(cornerRadius: CGFloat = Theme.Radius.card) -> some View {
        modifier(FloatingGlassModifier(cornerRadius: cornerRadius))
    }

    /// A recessed well inside a card: stat tiles, chips, inline fields.
    func well(cornerRadius: CGFloat = Theme.Radius.tile) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Theme.well, in: shape)
            .overlay(shape.strokeBorder(Theme.separator.opacity(0.38), lineWidth: 0.5))
    }
}

private struct FloatingGlassModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background {
                    if reduceTransparency {
                        shape.fill(Theme.surface)
                    } else {
                        shape.fill(.regularMaterial)
                    }
                }
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(Theme.strongSeparator, lineWidth: 1)
                    } else {
                        shape.strokeBorder(Theme.cardRimGradient, lineWidth: 0.75)
                    }
                }
                .shadow(color: Theme.elevatedShadow, radius: 14, x: 0, y: 6)
        }
    }
}

private struct GlassPanelModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tinted: Color?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(reduceTransparency ? Theme.surface : Theme.cardFill)
                    if let tinted {
                        shape.fill(
                            LinearGradient(
                                colors: [tinted.opacity(0.11), tinted.opacity(0.03)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Theme.strongSeparator, lineWidth: 1)
                } else {
                    shape.strokeBorder(Theme.cardRimGradient, lineWidth: 0.75)
                }
            }
            .shadow(color: Theme.cardShadow, radius: 10, x: 0, y: 3)
    }
}

private struct HeroPanelModifier: ViewModifier {
    let cornerRadius: CGFloat
    let accent: Color

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(reduceTransparency ? Theme.surface : Theme.cardFill)
                    GeometryReader { proxy in
                        let maxDim = max(proxy.size.width, proxy.size.height)
                        ZStack {
                            RadialGradient(
                                colors: [accent.opacity(0.16), Color.clear],
                                center: .topLeading,
                                startRadius: 8,
                                endRadius: maxDim * 0.75
                            )
                            RadialGradient(
                                colors: [accent.opacity(0.08), Color.clear],
                                center: .bottomTrailing,
                                startRadius: 10,
                                endRadius: maxDim * 0.65
                            )
                        }
                    }
                    .clipShape(shape)
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Theme.strongSeparator, lineWidth: 1)
                } else {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [accent.opacity(0.30), Theme.cardRimBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                }
            }
            .shadow(color: Theme.elevatedShadow, radius: 18, x: 0, y: 7)
    }
}

/// A card. Same name and shape as before so every call site picked up the new
/// surface without edits.
struct Card<Content: View>: View {
    var padding: CGFloat = Theme.Metric.cardPadding
    var cornerRadius: CGFloat = Theme.Radius.card
    var tint: Color?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .glassPanel(cornerRadius: cornerRadius, tinted: tint)
    }
}
