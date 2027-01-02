import Foundation

/// Volume capacity for the storage ring and the menu bar readout.
enum DiskSpace {
    struct Snapshot: Equatable, Sendable {
        struct Breakdown: Equatable, Sendable {
            let systemUsed: Int64
            let reclaimable: Int64
            let quarantined: Int64
            let free: Int64
        }

        var total: Int64
        var free: Int64
        var volumeName: String = "Macintosh HD"

        var used: Int64 { max(total - free, 0) }
        /// 0...1, clamped for abnormal volume capacity readings.
        var usedFraction: Double {
            guard total > 0 else { return 0 }
            return min(max(Double(used) / Double(total), 0), 1)
        }

        func breakdown(reclaimable rawReclaimable: Int64, quarantined rawQuarantined: Int64) -> Breakdown {
            let clampedReclaimable = min(max(rawReclaimable, 0), used)
            let clampedQuarantined = min(max(rawQuarantined, 0), max(used - clampedReclaimable, 0))
            let systemUsed = max(used - clampedReclaimable - clampedQuarantined, 0)
            return Breakdown(
                systemUsed: systemUsed,
                reclaimable: clampedReclaimable,
                quarantined: clampedQuarantined,
                free: max(free, 0)
            )
        }
    }

    /// `volumeAvailableCapacityForImportantUsage` rather than the raw free
    /// count: it is what Finder shows, because it includes space macOS would
    /// reclaim from purgeable caches under pressure. Quoting a smaller number
    /// than Finder does makes the app look wrong.
    static func current() -> Snapshot? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
        ]) else { return nil }

        guard let total = values.volumeTotalCapacity else { return nil }
        let free = values.volumeAvailableCapacityForImportantUsage ?? 0
        let rawName = values.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let volumeName = rawName.isEmpty ? "Macintosh HD" : rawName
        return Snapshot(total: Int64(total), free: free, volumeName: volumeName)
    }
}
