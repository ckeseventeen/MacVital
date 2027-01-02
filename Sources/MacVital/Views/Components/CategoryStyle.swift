import SwiftUI
import MacVitalKit

/// Per-category colour, defined once and used everywhere a category appears —
/// welcome cards, sidebar, result sections, the proportion bar.
///
/// This lives in the app rather than in `MacVitalKit` on purpose: the kit is
/// the safety-critical core and has no business importing SwiftUI. A colour is
/// presentation, and nothing in the rule engine should ever be able to depend
/// on one.
extension ScanCategory {
    /// System palette colours rather than hand-mixed RGB. The comments on the
    /// old values already named the system colour each one approximated; the
    /// real ones adapt to dark mode and Increase Contrast, the approximations
    /// stayed the same in both.
    var tint: Color {
        switch self {
        case .developerResidue: return .indigo
        case .appResidue:       return .orange
        case .largeFiles:       return .pink
        case .duplicateFiles:   return .teal
        case .caches:           return .blue
        case .emptyFolders:     return .gray
        case .appUninstall:     return .red
        }
    }

    /// A soft fill for the icon tile behind the glyph.
    var softTint: Color { tint.opacity(0.14) }
}

/// The rounded icon tile used for categories throughout the UI. One definition
/// so the corner radius and glyph weight cannot drift between screens.
struct CategoryIcon: View {
    let category: ScanCategory
    var size: CGFloat = 28
    var isEnabled: Bool = true

    var body: some View {
        let tint = isEnabled ? category.tint : Color.secondary
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        Image(systemName: category.symbolName)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.20), tint.opacity(0.09)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: shape
            )
            .overlay(shape.strokeBorder(tint.opacity(0.22), lineWidth: 0.7))
    }
}

/// Stacked proportion bar: how the reclaimable total splits across categories.
/// A single glance answers "where is my space going", which a column of numbers
/// does not.
struct CategoryProportionBar: View {
    let segments: [(category: ScanCategory, bytes: Int64)]
    var height: CGFloat = 10
    var highlightedCategory: ScanCategory? = nil

    var body: some View {
        let mapped = segments.map {
            SegmentedStorageBar.Segment(
                id: $0.category.rawValue,
                label: $0.category.title,
                bytes: $0.bytes,
                color: $0.category.tint
            )
        }
        SegmentedStorageBar(
            segments: mapped,
            height: height,
            highlightedID: highlightedCategory?.rawValue
        )
    }
}
