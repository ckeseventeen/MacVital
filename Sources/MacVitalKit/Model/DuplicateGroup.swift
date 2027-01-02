import Foundation

/// Groups duplicate-file findings by SHA-256 content digest while keeping the
/// elected keeper metadata separate from selectable removable copies.
public struct DuplicateGroup: Identifiable, Sendable {
    public let id: String
    public let digest: String?
    public let keeperPath: String?
    public let keeperDisplayName: String
    public let duplicates: [Finding]

    public init(
        id: String,
        digest: String?,
        keeperPath: String?,
        keeperDisplayName: String,
        duplicates: [Finding]
    ) {
        self.id = id
        self.digest = digest
        self.keeperPath = keeperPath
        self.keeperDisplayName = keeperDisplayName
        self.duplicates = duplicates
    }

    public var totalReclaimableBytes: Int64 {
        duplicates.lazy.filter(\.isSelectable).reduce(0) { $0 + $1.item.sizeBytes }
    }

    public var selectableIDs: Set<UUID> {
        Set(duplicates.lazy.filter(\.isSelectable).map(\.id))
    }

    public static func build(from findings: [Finding]) -> [DuplicateGroup] {
        var buckets: [String: [Finding]] = [:]
        for finding in findings where finding.item.category == .duplicateFiles {
            let key = finding.item.groupKey ?? "single:\(finding.id.uuidString)"
            buckets[key, default: []].append(finding)
        }

        return buckets.compactMap { key, members -> DuplicateGroup? in
            let sorted = members.sorted { lhs, rhs in
                if lhs.item.sizeBytes != rhs.item.sizeBytes {
                    return lhs.item.sizeBytes > rhs.item.sizeBytes
                }
                return lhs.item.path < rhs.item.path
            }
            guard let first = sorted.first else { return nil }
            let keeperPath = sorted.compactMap(\.item.duplicateKeeperPath).first
            let keeperDisplayName = keeperPath
                .map { ($0 as NSString).lastPathComponent }
                .flatMap { $0.isEmpty ? nil : $0 }
                ?? first.item.displayName
            return DuplicateGroup(
                id: key,
                digest: first.item.groupKey,
                keeperPath: keeperPath,
                keeperDisplayName: keeperDisplayName,
                duplicates: sorted
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalReclaimableBytes != rhs.totalReclaimableBytes {
                return lhs.totalReclaimableBytes > rhs.totalReclaimableBytes
            }
            if lhs.duplicates.count != rhs.duplicates.count {
                return lhs.duplicates.count > rhs.duplicates.count
            }
            return lhs.keeperDisplayName.localizedStandardCompare(rhs.keeperDisplayName) == .orderedAscending
        }
    }
}
