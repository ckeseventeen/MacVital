import Foundation

public struct ScanOptions: Sendable, Codable, Equatable {
    /// Where to look for node_modules / Pods / target / .build.
    public var projectRoots: [String]
    /// How deep to search under each project root.
    public var projectSearchDepth: Int
    /// Minimum size for the large-file scanner.
    public var largeFileThreshold: Int64
    /// Roots for large-file and duplicate scanning.
    public var userFileRoots: [String]
    /// Cap on how many large files and duplicate groups to report.
    public var maxUserFileResults: Int
    /// Ignore developer artifacts smaller than this — noise, not signal.
    public var minimumReportedSize: Int64
    /// User-managed paths excluded from scan results and AI explanations.
    public var ignoredPaths: [String]

    public init(
        projectRoots: [String]? = nil,
        projectSearchDepth: Int = 5,
        largeFileThreshold: Int64 = 256 * 1_000_000,
        userFileRoots: [String]? = nil,
        maxUserFileResults: Int = 300,
        minimumReportedSize: Int64 = 1_000_000,
        ignoredPaths: [String] = []
    ) {
        let home = PathRedaction.home
        self.projectRoots = projectRoots ?? [
            "\(home)/Developer", "\(home)/Projects", "\(home)/Code", "\(home)/src",
            "\(home)/Documents", "\(home)/Desktop", "\(home)/repos", "\(home)/work",
        ]
        self.projectSearchDepth = projectSearchDepth
        self.largeFileThreshold = largeFileThreshold
        // Derived from the catalog, not restated: these roots and the rules
        // that authorise removals inside them have to be the same list.
        self.userFileRoots = userFileRoots ?? RuleCatalog.userFileRoots.map {
            "\(home)/\($0.relativePath)"
        }
        self.maxUserFileResults = maxUserFileResults
        self.minimumReportedSize = minimumReportedSize
        self.ignoredPaths = ignoredPaths
    }

    private enum CodingKeys: String, CodingKey {
        case projectRoots
        case projectSearchDepth
        case largeFileThreshold
        case userFileRoots
        case maxUserFileResults
        case minimumReportedSize
        case ignoredPaths
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.projectRoots = try container.decode([String].self, forKey: .projectRoots)
        self.projectSearchDepth = try container.decode(Int.self, forKey: .projectSearchDepth)
        self.largeFileThreshold = try container.decode(Int64.self, forKey: .largeFileThreshold)
        self.userFileRoots = try container.decode([String].self, forKey: .userFileRoots)
        self.maxUserFileResults = try container.decode(Int.self, forKey: .maxUserFileResults)
        self.minimumReportedSize = try container.decode(Int64.self, forKey: .minimumReportedSize)
        self.ignoredPaths = try container.decodeIfPresent([String].self, forKey: .ignoredPaths) ?? []
    }

    public static let `default` = ScanOptions()
}

public struct ScanCoverageSummary: Equatable, Sendable {
    public var permissionDeniedCount: Int
    public var permissionDeniedSamples: [String]

    public init(permissionDeniedCount: Int = 0, permissionDeniedSamples: [String] = []) {
        self.permissionDeniedCount = permissionDeniedCount
        self.permissionDeniedSamples = permissionDeniedSamples
    }
}

/// Thread-safe collector recording unreadable directories encountered during a
/// scan so the UI can distinguish "permission denied" from "nothing found".
public final class ScanIssueCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var permissionDeniedCount = 0
    private var samples: [String] = []
    private var sampleSet = Set<String>()
    private let maxSamples = 5

    public init() {}

    public func recordPermissionDenied(at url: URL) {
        let abbreviated = PathRedaction.abbreviate(url.path)
        lock.lock()
        permissionDeniedCount += 1
        if samples.count < maxSamples, sampleSet.insert(abbreviated).inserted {
            samples.append(abbreviated)
        }
        lock.unlock()
    }

    public func snapshot() -> ScanCoverageSummary {
        lock.lock()
        defer { lock.unlock() }
        return ScanCoverageSummary(
            permissionDeniedCount: permissionDeniedCount,
            permissionDeniedSamples: samples
        )
    }
}

public struct ScanContext: Sendable {
    public let rules: RuleIndex
    public let options: ScanOptions
    public let home: String
    public let issues: ScanIssueCollector

    public init(
        rules: RuleIndex,
        options: ScanOptions = .default,
        home: String = PathRedaction.home,
        issues: ScanIssueCollector = ScanIssueCollector()
    ) {
        self.rules = rules
        self.options = options
        self.home = home
        self.issues = issues
    }
}

public struct ScanProgress: Sendable {
    /// nil for phases that belong to no single category — the explanation pass
    /// at the end. That step used to be reported as `.developerResidue`, which
    /// put "开发者残留 · 生成说明" on screen while nothing of the sort was
    /// happening.
    public var category: ScanCategory?
    public var message: String
    /// nil while the total is unknown.
    public var fraction: Double?

    public init(category: ScanCategory?, message: String, fraction: Double? = nil) {
        self.category = category
        self.message = message
        self.fraction = fraction
    }
}

public protocol Scanner: Sendable {
    var category: ScanCategory { get }
    func scan(context: ScanContext, progress: @Sendable (ScanProgress) -> Void) async throws -> [ScanItem]
}
