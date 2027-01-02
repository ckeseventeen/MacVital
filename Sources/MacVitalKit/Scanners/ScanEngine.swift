import Foundation

public struct ScanResult: Sendable {
    public var findings: [Finding]
    public var defaultSelection: Set<UUID>
    public var duration: TimeInterval
    public var deniedCount: Int
    public var warnings: [String]

    public init(findings: [Finding], defaultSelection: Set<UUID>, duration: TimeInterval, deniedCount: Int, warnings: [String] = []) {
        self.findings = findings
        self.defaultSelection = defaultSelection
        self.duration = duration
        self.deniedCount = deniedCount
        self.warnings = warnings
    }
}

/// Combines the scanners' independent progress reports into one number.
///
/// Each scanner reports its own 0→1. Forwarding those straight through meant
/// the bar jumped between five unrelated timelines — and since each hop to the
/// main actor is its own `Task`, they did not even arrive in order, so it also
/// went backwards. Averaging the per-scanner maxima gives a single figure that
/// only moves forward.
private final class ProgressAggregator: @unchecked Sendable {
    private let lock = NSLock()
    private var fractions: [ScanCategory: Double]
    private let total: Double
    private let report: @Sendable (ScanProgress) -> Void

    init(categories: [ScanCategory], report: @escaping @Sendable (ScanProgress) -> Void) {
        self.fractions = Dictionary(uniqueKeysWithValues: categories.map { ($0, 0.0) })
        self.total = Double(max(categories.count, 1))
        self.report = report
    }

    func record(_ progress: ScanProgress) {
        lock.lock()
        if let fraction = progress.fraction, let category = progress.category {
            fractions[category] = max(fractions[category] ?? 0, min(max(fraction, 0), 1))
        }
        let combined = fractions.values.reduce(0, +) / total
        lock.unlock()
        // Scanning owns 0…0.9; the explanation pass owns the last tenth.
        report(ScanProgress(
            category: progress.category,
            message: progress.message,
            fraction: combined * 0.9
        ))
    }
}

/// Orchestration: run the scanners, run every item through the rule engine,
/// then hand the admissible ones to the AI layer for explanation.
///
/// The order matters. Items the engine denies are never sent to a model —
/// there is nothing to explain and no reason to describe a protected path to
/// anything, local or remote.
public struct ScanEngine: Sendable {
    private let scanners: [Scanner]
    private let rules: RuleIndex
    private let advisor: AIAdvisor
    private let quarantineRoot: String
    private let selfProtectedPrefixes: [String]

    public init(
        rules: RuleIndex = RuleIndex(),
        advisor: AIAdvisor = CompositeAdvisor(primary: nil),
        quarantineRoot: String,
        selfProtectedPrefixes: [String]? = nil,
        scanners: [Scanner]? = nil
    ) {
        self.rules = rules
        self.advisor = advisor
        self.quarantineRoot = quarantineRoot
        self.selfProtectedPrefixes = selfProtectedPrefixes
            ?? RuleEngine.defaultSelfProtectedPrefixes(quarantineRoot: quarantineRoot)
        // Declaration order is also precedence order: when two scanners produce
        // the same path, the earlier one wins (see `scan`). The duplicate
        // scanner sits ahead of the large-file scanner deliberately — both walk
        // the same roots, and "副本，保留 …" tells the user strictly more about a
        // big file than "大文件" does.
        self.scanners = scanners ?? [
            DeveloperResidueScanner(),
            AppResidueScanner(),
            CacheScanner(),
            EmptyDirectoryScanner(),
            DuplicateFileScanner(),
            LargeFileScanner(),
        ]
    }

    public func scan(
        categories: Set<ScanCategory> = Set(ScanCategory.sweepCategories),
        options: ScanOptions = .default,
        progress: @Sendable @escaping (ScanProgress) -> Void
    ) async throws -> ScanResult {
        let start = Date()
        // These answer questions about state that changes between scans. They
        // exist to stop one pass asking the same question twice, not to carry
        // an answer across the life of the process.
        ScanCaches.invalidate()
        let context = ScanContext(rules: rules, options: options)
        let active = scanners.filter { categories.contains($0.category) }
        let aggregator = ProgressAggregator(categories: active.map(\.category), report: progress)

        // Scanners are independent and mostly I/O bound; run them together.
        //
        // Results are keyed by the scanner's index so they can be put back in
        // declaration order afterwards. Concurrent completion order is
        // arbitrary, and without this the winner of a path collision below
        // would change from run to run.
        var produced: [Int: [ScanItem]] = [:]
        var failures: [Int: String] = [:]
        try await withThrowingTaskGroup(of: (Int, [ScanItem], String?).self) { group in
            for (index, scanner) in active.enumerated() {
                group.addTask {
                    do {
                        let items = try await scanner.scan(
                            context: context,
                            progress: { aggregator.record($0) }
                        )
                        return (index, items, nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        Log.scan.error("\(scanner.category.rawValue, privacy: .public) scanner failed: \(error.localizedDescription, privacy: .public)")
                        return (index, [], "\(scanner.category.title)：\(error.localizedDescription)")
                    }
                }
            }
            for try await (index, items, failure) in group {
                produced[index] = items
                failures[index] = failure
            }
        }

        // One finding per path.
        //
        // The large-file and duplicate scanners walk the same roots, so a big
        // file that also has a copy elsewhere came back from both. It was
        // counted twice in "发现 X 可回收", and if the user ticked both rows the
        // second one failed during cleanup with "文件已不存在，可能已被其他程序
        // 清理" — about a file they had just removed themselves.
        var items: [ScanItem] = []
        var claimed = Set<String>()
        for index in produced.keys.sorted() {
            for item in produced[index] ?? [] where claimed.insert(item.path).inserted {
                items.append(item)
            }
        }

        // Drop user-ignored paths before rule evaluation and AI explanations so
        // excluded paths are never sent to local or cloud models.
        let ignoredPrefixes = Self.normalizedIgnoredPrefixes(options.ignoredPaths, home: context.home)
        if !ignoredPrefixes.isEmpty {
            items.removeAll { Self.isIgnored($0.path, ignoredPrefixes: ignoredPrefixes) }
        }

        // One process snapshot for the whole evaluation pass, taken after the
        // scan so it reflects what is running now rather than 40 seconds ago.
        let engine = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex.snapshot(),
            selfProtectedPrefixes: selfProtectedPrefixes
        )

        var findings = items.map { Finding(item: $0, decision: engine.evaluate($0)) }
        findings = Self.droppingContainedFindings(findings)
        let deniedCount = findings.filter(\.decision.isDenied).count

        // Explanations, for admissible items only.
        progress(ScanProgress(category: nil, message: "生成说明", fraction: 0.95))
        let explainable = findings.filter(\.isSelectable)
        if !explainable.isEmpty {
            let evidence = explainable.map {
                EvidenceCollector.collect(for: $0.item, rule: rules.rule(for: $0.item.ruleID))
            }
            if let assessments = try? await advisor.assess(evidence) {
                for index in findings.indices {
                    findings[index].assessment = assessments[findings[index].id]
                }
            }
        }

        try Task.checkCancellation()
        findings.sort { $0.rank > $1.rank }
        let selection = CleanPlanBuilder.defaultSelection(for: findings, rules: rules)

        var warnings = failures.keys.sorted().compactMap { failures[$0] }
        let coverage = context.issues.snapshot()
        if coverage.permissionDeniedCount > 0 {
            let sampleSuffix = coverage.permissionDeniedSamples.isEmpty
                ? ""
                : "（例如：\(coverage.permissionDeniedSamples.joined(separator: "、"))）"
            warnings.append("有 \(coverage.permissionDeniedCount) 个目录因权限不足被跳过\(sampleSuffix)。请确认已授予「完整磁盘访问权限」并重启 PureMark。")
        }

        return ScanResult(
            findings: findings,
            defaultSelection: selection,
            duration: Date().timeIntervalSince(start),
            deniedCount: deniedCount,
            warnings: warnings
        )
    }

    /// One finding per tree, not only per path.
    ///
    /// The large-file scanner walks the user folders whole, so a big file
    /// inside a `node_modules` or `.build` the developer scanner reported as a
    /// folder came back twice. It was counted twice in "可回收", and ticking
    /// both failed the second with "源文件已不存在". The enclosing folder wins —
    /// unless it is locked, in which case the file inside is still the user's
    /// only way at that space.
    static func droppingContainedFindings(_ findings: [Finding]) -> [Finding] {
        let removableFolders = Set(
            findings.filter { $0.isSelectable && $0.item.isDirectory }.map(\.item.path)
        )
        guard !removableFolders.isEmpty else { return findings }
        return findings.filter { finding in
            var parent = (finding.item.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if removableFolders.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    public static func normalizedIgnoredPrefixes(_ rawPaths: [String], home: String = PathRedaction.home) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded: String
            if trimmed == "~" {
                expanded = home
            } else if trimmed.hasPrefix("~/") {
                expanded = home + String(trimmed.dropFirst(1))
            } else {
                expanded = trimmed
            }
            let normalized = ProtectedPaths.normalize(expanded)
            guard normalized != "/", seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    public static func isIgnored(_ path: String, ignoredPrefixes: [String]) -> Bool {
        guard !ignoredPrefixes.isEmpty else { return false }
        let normalized = ProtectedPaths.normalize(path)
        return ignoredPrefixes.contains { prefix in
            normalized == prefix || normalized.hasPrefix(prefix + "/")
        }
    }
}
