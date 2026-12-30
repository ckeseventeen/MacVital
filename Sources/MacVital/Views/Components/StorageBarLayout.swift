import CoreGraphics

/// Pure proportion-bar width allocation shared by SwiftUI bars and unit tests.
enum StorageBarLayout {
    static func widths(
        values: [Int64],
        denominator: Int64,
        totalWidth: CGFloat,
        spacing: CGFloat,
        minWidth: CGFloat
    ) -> [CGFloat] {
        guard !values.isEmpty else { return [] }
        let gaps = CGFloat(max(values.count - 1, 0)) * spacing
        let usable = max(totalWidth - gaps, 0)
        guard usable > 0 else { return Array(repeating: 0, count: values.count) }

        let safeDenom = CGFloat(max(denominator, 1))
        let floorWidth = min(minWidth, usable / CGFloat(values.count))
        var result = values.map { max(usable * CGFloat(max($0, 0)) / safeDenom, 0) }

        var deficit: CGFloat = 0
        for index in result.indices where result[index] > 0 && result[index] < floorWidth {
            deficit += floorWidth - result[index]
            result[index] = floorWidth
        }

        if deficit > 0 {
            let donorIndices = result.indices.filter { result[$0] > floorWidth }
            let spareTotal = donorIndices.reduce(CGFloat(0)) { $0 + (result[$1] - floorWidth) }
            if spareTotal > 0 {
                let ratio = min(deficit / spareTotal, 1)
                for index in donorIndices {
                    let spare = result[index] - floorWidth
                    result[index] -= spare * ratio
                }
            }
        }
        return result
    }
}
