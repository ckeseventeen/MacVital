import Foundation
import MacVitalKit
import SwiftUI

@MainActor
@Observable
final class ScanViewModel {
    enum Phase: Equatable {
        case idle
        case scanning
        case results
        case cleaning
    }

    struct CleanupSummary: Equatable {
        /// Moved into quarantine. Free space does not change until it expires.
        var quarantinedBytes: Int64
        var removedCount: Int
        var skipped: [String]
    }

    struct CategorySummary: Identifiable, Equatable, Sendable {
        let category: ScanCategory
        let totalCount: Int
        let selectableCount: Int
        let selectableBytes: Int64
        var id: ScanCategory { category }
    }

    private(set) var phase: Phase = .idle
    private(set) var findings: [Finding] = [] {
        didSet { rebuildMetrics() }
    }
    private(set) var totalFoundBytes: Int64 = 0
    private(set) var selectableCount: Int = 0
    private(set) var findingsRevision: Int = 0
    private(set) var categorySummaries: [CategorySummary] = []
    private(set) var selectableCategorySegments: [CategorySummary] = []
    private(set) var proportionSegments: [(category: ScanCategory, bytes: Int64)] = []
    private var summaryByCategory: [ScanCategory: CategorySummary] = [:]

    var selection: Set<UUID> = []
    var enabledCategories: Set<ScanCategory> = Set(ScanCategory.sweepCategories)
    var categoryFilter: ScanCategory? = nil
    var selectedFindingID: UUID?
    private(set) var progressText: String = ""
    private(set) var progressFraction: Double = 0
    private(set) var lastScanDuration: TimeInterval = 0
    private(set) var deniedCount: Int = 0
    private(set) var scanWarnings: [String] = []
    var errorMessage: String?
    private(set) var cleanupProgress: (done: Int, total: Int) = (0, 0)

    /// The most recent cleanup, kept so it can be undone.
    struct LastCleanup {
        let id = UUID()
        let records: [QuarantineRecord]
        /// The rows those records came from, to put back in the list.
        let findings: [Finding]
    }
    private(set) var lastCleanup: LastCleanup?
    /// What the last cleanup did, shown in place in the action bar until the
    /// user moves on. It used to be a page of its own that had to be
    /// dismissed before the list came back.
    private(set) var lastSummary: CleanupSummary?
    private(set) var isUndoing = false
    /// What an undo could not put back. `nil` when everything went back.
    var undoReport: String?

    private let environment: AppEnvironment
    private var scanTask: Task<Void, Never>?
    /// Incremented on every `startScan`. A scan that was superseded while it
    /// was still winding down must not write its result — or its cancellation —
    /// over the state of the scan that replaced it.
    private var scanGeneration = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var isScanning: Bool { phase == .scanning }
    var isCleaning: Bool { phase == .cleaning }

    var selectedFinding: Finding? {
        findings.first { $0.id == selectedFindingID }
    }

    var selectedBytes: Int64 {
        findings.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.item.sizeBytes }
    }

    func bytes(in category: ScanCategory) -> Int64 {
        summaryByCategory[category]?.selectableBytes ?? 0
    }

    func count(in category: ScanCategory) -> Int {
        summaryByCategory[category]?.selectableCount ?? 0
    }

    var categorySegments: [CategorySummary] {
        selectableCategorySegments
    }

    private func rebuildMetrics() {
        var totalBytes: Int64 = 0
        var totalSelectable = 0
        var buckets: [ScanCategory: (total: Int, selectable: Int, bytes: Int64)] = [:]

        for finding in findings {
            let category = finding.item.category
            var entry = buckets[category] ?? (total: 0, selectable: 0, bytes: 0)
            entry.total += 1
            if finding.isSelectable {
                entry.selectable += 1
                entry.bytes += finding.item.sizeBytes
                totalSelectable += 1
                totalBytes += finding.item.sizeBytes
            }
            buckets[category] = entry
        }

        let ordered = buckets.map { category, entry in
            CategorySummary(
                category: category,
                totalCount: entry.total,
                selectableCount: entry.selectable,
                selectableBytes: entry.bytes
            )
        }
        .sorted {
            if $0.selectableBytes != $1.selectableBytes { return $0.selectableBytes > $1.selectableBytes }
            if $0.selectableCount != $1.selectableCount { return $0.selectableCount > $1.selectableCount }
            return $0.category.title < $1.category.title
        }

        totalFoundBytes = totalBytes
        selectableCount = totalSelectable
        findingsRevision &+= 1
        summaryByCategory = Dictionary(uniqueKeysWithValues: ordered.map { ($0.category, $0) })
        categorySummaries = ordered
        selectableCategorySegments = ordered.filter { $0.selectableCount > 0 }
        proportionSegments = ordered.compactMap { summary in
            summary.selectableBytes > 0 ? (category: summary.category, bytes: summary.selectableBytes) : nil
        }
    }

    // MARK: - Scan

    func startScan() async {
        // Cleanup mutates the same findings and filesystem. Starting a scan
        // from the menu-bar command while cleanup is suspended would let the
        // two operations overwrite each other's phase and rows.
        guard !isCleaning else { return }
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        phase = .scanning
        findings = []
        selection = []
        categoryFilter = nil
        lastSummary = nil
        errorMessage = nil
        scanWarnings = []
        progressFraction = 0
        progressText = "准备扫描"

        let engine = environment.makeScanEngine()
        let options = environment.settings.scanOptions()
        let categories = enabledCategories

        // Built here rather than inline in the task below: nesting a second
        // `[weak self]` inside one is a capture of the outer binding, not of
        // `self`, which Swift 6 rejects outright.
        let onProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.scanGeneration == generation, self.isScanning else { return }
                self.progressText = [progress.category?.title, progress.message]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                if let fraction = progress.fraction {
                    // Each report reaches the main actor in its own `Task`, so
                    // they can land out of order even though the engine only
                    // ever emits a rising number. Clamping upward keeps the bar
                    // from stuttering backwards; `startScan` resets it to 0.
                    self.progressFraction = max(self.progressFraction, fraction)
                }
            }
        }

        let task = Task { [weak self] in
            do {
                let result = try await engine.scan(
                    categories: categories,
                    options: options,
                    progress: onProgress
                )
                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.scanWarnings = result.warnings
                    self.findings = result.findings
                    self.selection = result.defaultSelection
                    self.lastScanDuration = result.duration
                    self.deniedCount = result.deniedCount
                    self.progressFraction = 1
                    self.phase = .results
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.phase = .idle
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.errorMessage = error.localizedDescription
                    self.phase = .idle
                }
            }
        }
        scanTask = task
        await task.value
    }

    func cancelScan() {
        guard isScanning else { return }
        scanTask?.cancel()
        scanTask = nil
        scanGeneration += 1
        phase = .idle
    }

    /// Re-run the engine over the findings already on screen.
    ///
    /// The process snapshot is taken once, when the scan runs, so a row locked
    /// with `.inUse` stays locked for the life of that scan — the user quits
    /// the app that was holding it and nothing on screen changes, which reads
    /// as the lock being permanent when for this one reason it is not.
    ///
    /// Cheap on purpose: it re-evaluates existing items rather than re-walking
    /// the disk. Same reason `UninstallViewModel.replan` exists.
    func revalidate() async {
        guard phase == .results, !findings.isEmpty else { return }
        let generation = scanGeneration
        let rules = environment.rules
        let selfProtectedPrefixes = environment.selfProtectedPrefixes
        let snapshot = findings

        let updated: [Finding] = await Task.detached(priority: .userInitiated) {
            let engine = RuleEngine(
                rules: rules,
                processIndex: RunningProcessIndex.snapshot(),
                selfProtectedPrefixes: selfProtectedPrefixes
            )
            return snapshot.map { finding in
                var revised = finding
                revised.decision = engine.evaluate(finding.item)
                return revised
            }
        }.value

        guard scanGeneration == generation, phase == .results else { return }
        findings = updated
        deniedCount = updated.filter { $0.decision.isDenied }.count
        // A row that just became inadmissible must not stay ticked. The
        // coordinator would skip it anyway, but the footer's "将移动 N 项"
        // would have been counting it.
        let selectable = Set(updated.filter(\.isSelectable).map(\.id))
        selection.formIntersection(selectable)
    }

    // MARK: - Selection

    func toggle(_ finding: Finding) {
        guard finding.isSelectable else { return }
        lastSummary = nil
        if selection.contains(finding.id) {
            selection.remove(finding.id)
        } else {
            selection.insert(finding.id)
        }
    }

    /// Delegates to `CleanPlanBuilder` so this and `defaultSelection` cannot
    /// drift apart on what `requiresExplicitSelection` means — they already had
    /// once, and a global 全选 was quietly ticking every large file and
    /// duplicate the design says must be approved one at a time.
    func selectAll() {
        lastSummary = nil
        selection.formUnion(CleanPlanBuilder.selectAll(in: nil, findings: findings))
    }

    /// Called only after the user confirms that global selection also includes
    /// large files, duplicates, and empty folders.
    func selectEverySelectable() {
        lastSummary = nil
        selection.formUnion(CleanPlanBuilder.selectEverySelectable(in: findings))
    }

    func selectCategory(_ category: ScanCategory) {
        lastSummary = nil
        selection.formUnion(CleanPlanBuilder.selectAll(in: category, findings: findings))
    }

    func deselectCategory(_ category: ScanCategory) {
        lastSummary = nil
        let ids = Set(findings.lazy.filter { $0.item.category == category }.map(\.id))
        selection.subtract(ids)
    }

    func keepOnlySelection(in category: ScanCategory) {
        lastSummary = nil
        let ids = Set(findings.lazy.filter { $0.item.category == category }.map(\.id))
        selection.formIntersection(ids)
    }

    func deselect(ids: Set<UUID>) {
        lastSummary = nil
        selection.subtract(ids)
    }

    func keepOnlySelection(in ids: Set<UUID>) {
        lastSummary = nil
        selection.formIntersection(ids)
    }

    /// Categories the current scope's "select all" deliberately leaves alone,
    /// so the UI can say so rather than looking broken.
    var categoriesNeedingExplicitSelection: [ScanCategory] {
        selectableCategorySegments
            .filter { $0.category.requiresExplicitSelection }
            .map(\.category)
            .sorted { $0.title < $1.title }
    }

    func deselectAll() {
        lastSummary = nil
        selection = []
    }

    /// Reset to what the rules and the model agree on, discarding manual edits.
    func resetToRecommended() {
        lastSummary = nil
        selection = CleanPlanBuilder.defaultSelection(for: findings, rules: environment.rules)
    }

    /// Persist user-ignored paths and immediately hide matching items from the
    /// current scan results so the list reflects the exclusion right away.
    func ignore(_ targets: [Finding]) {
        guard !targets.isEmpty else { return }
        for target in targets {
            environment.settings.addIgnoredPath(target.item.path)
        }
        let prefixes = ScanEngine.normalizedIgnoredPrefixes(targets.map(\.item.path))
        let removedIDs = Set(
            findings.filter { ScanEngine.isIgnored($0.item.path, ignoredPrefixes: prefixes) }.map(\.id)
        )
        findings.removeAll { removedIDs.contains($0.id) }
        selection.subtract(removedIDs)
        if let selectedID = selectedFindingID, removedIDs.contains(selectedID) {
            selectedFindingID = nil
        }
        deniedCount = findings.filter(\.decision.isDenied).count
        lastSummary = nil
        let message = targets.count == 1
            ? "已忽略「\(targets[0].item.displayName)」，以后不再扫描"
            : "已忽略 \(targets.count) 项，以后不再扫描"
        environment.showToast(message, systemImage: "eye.slash", tint: .accent)
    }

    // MARK: - Clean

    func performCleanup(onlyIDs allowedIDs: Set<UUID>? = nil) async {
        // Not while an undo is putting files back: the undo ends by setting
        // the phase itself, which would drop this cleanup out of `.cleaning`
        // halfway through and re-enable scanning over it.
        guard phase == .results, !isUndoing else { return }
        let targetSelection = allowedIDs.map { selection.intersection($0) } ?? selection
        guard !targetSelection.isEmpty else { return }
        scanGeneration += 1 // Invalidate any revalidation still evaluating old rows.
        lastSummary = nil
        phase = .cleaning
        cleanupProgress = (0, targetSelection.count)

        let coordinator = environment.coordinator
        let snapshot = findings

        let outcome = await coordinator.execute(
            findings: snapshot,
            selection: targetSelection,
            progress: { done, total, name in
                Task { @MainActor [weak self] in
                    self?.cleanupProgress = (done, total)
                    self?.progressText = name
                }
            }
        )

        let removedPaths = Set(outcome.removed.map(\.originalPath))
        findings.removeAll { removedPaths.contains($0.item.path) }
        let remainingIDs = Set(findings.map(\.id))
        selection.subtract(targetSelection)
        selection.formIntersection(remainingIDs)
        if !outcome.removed.isEmpty {
            lastCleanup = LastCleanup(
                records: outcome.removed,
                findings: snapshot.filter { removedPaths.contains($0.item.path) }
            )
        }

        await environment.history.record(OperationHistoryEntry(
            kind: .cleanup,
            succeededCount: outcome.removed.count,
            skippedCount: outcome.skipped.count,
            bytes: outcome.quarantinedBytes,
            items: outcome.removed.map {
                OperationHistoryItem(displayName: $0.displayName, redactedPath: $0.originalPath, outcome: "已隔离")
            } + outcome.skipped.map {
                OperationHistoryItem(displayName: $0.item.displayName, redactedPath: $0.item.path, outcome: "跳过", detail: $0.reason)
            }
        ))

        await environment.refreshQuarantine()
        // The quarantine total just changed and the dashboard shows it. Free
        // space has not moved — quarantine is on the same volume — but the tile
        // beside it has, and leaving both stale until the next window reopen
        // made the whole overview look frozen.
        environment.refreshDiskSpace()

        lastSummary = CleanupSummary(
            quarantinedBytes: outcome.quarantinedBytes,
            removedCount: outcome.removed.count,
            skipped: outcome.skipped.map { "\($0.item.displayName)：\($0.reason)" }
        )
        if allowedIDs != nil {
            if !outcome.removed.isEmpty && outcome.skipped.isEmpty {
                environment.showToast(
                    "已移入隔离区 \(ByteFormat.string(outcome.quarantinedBytes))（⌘Z 可撤销）",
                    systemImage: "checkmark.circle.fill",
                    tint: .success
                )
            } else if !outcome.removed.isEmpty && !outcome.skipped.isEmpty {
                environment.showToast(
                    "已移入 \(outcome.removed.count) 项，\(outcome.skipped.count) 项被跳过",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .warning
                )
            } else if !outcome.skipped.isEmpty {
                environment.showToast(
                    "本批 \(outcome.skipped.count) 项均被跳过，可在底栏查看原因",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .warning
                )
            }
        }
        // Straight back to the list. There is no confirmation step before
        // this and no summary page after it: everything moved is in the
        // quarantine for the retention window, and ⌘Z or 撤销 in the action
        // bar puts it back — an undo is the safety net, not a dialog.
        phase = .results
    }

    func dismissLastSummary() {
        lastSummary = nil
    }

    /// Put the last cleanup back — ⌘Z, or the button on the summary.
    ///
    /// Every record goes through the ordinary restore (see
    /// `CleanupCoordinator.undo`), so nothing is overwritten and anything that
    /// cannot go back stays in the quarantine. The rows return to the list
    /// unticked: putting a file back is not the user asking for it to be
    /// removed again, and the tick is their authorisation.
    func undoLastCleanup() async {
        guard let last = lastCleanup, !isUndoing, !isCleaning else { return }
        isUndoing = true
        defer { isUndoing = false }
        lastCleanup = nil
        lastSummary = nil

        let outcome = await environment.coordinator.undo(last.records)

        // A scan in flight is rebuilding the list; let it find them itself.
        // A scan that started *and finished* during the await has already
        // done so, and the dedupe below keeps its rows.
        if !isScanning {
            let restored = Set(outcome.restored.map(\.originalPath))
            let present = Set(findings.map(\.item.path))
            findings += last.findings.filter {
                restored.contains($0.item.path) && !present.contains($0.item.path)
            }
            if phase == .idle { phase = .results }
        }
        await environment.refreshQuarantine()
        environment.refreshDiskSpace()

        if !outcome.failed.isEmpty {
            undoReport = outcome.failed
                .map { "\($0.record.displayName)：\($0.reason)" }
                .joined(separator: "\n")
        }
    }
}
