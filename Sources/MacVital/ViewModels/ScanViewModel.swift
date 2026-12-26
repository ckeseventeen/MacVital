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

    private(set) var phase: Phase = .idle
    private(set) var findings: [Finding] = []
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

    var totalFoundBytes: Int64 {
        findings.filter(\.isSelectable).reduce(0) { $0 + $1.item.sizeBytes }
    }

    func bytes(in category: ScanCategory) -> Int64 {
        findings.filter { $0.item.category == category && $0.isSelectable }
            .reduce(0) { $0 + $1.item.sizeBytes }
    }

    func count(in category: ScanCategory) -> Int {
        findings.filter { $0.item.category == category && $0.isSelectable }.count
    }

    var categorySegments: [(category: ScanCategory, bytes: Int64, count: Int)] {
        ScanCategory.sweepCategories.compactMap { category in
            let total = bytes(in: category)
            guard total > 0 else { return nil }
            return (category: category, bytes: total, count: count(in: category))
        }
        .sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.category.title < $1.category.title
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
        selection.formUnion(CleanPlanBuilder.selectAll(in: nil, findings: findings))
    }

    /// Called only after the user confirms that global selection also includes
    /// large files, duplicates, and empty folders.
    func selectEverySelectable() {
        selection.formUnion(CleanPlanBuilder.selectEverySelectable(in: findings))
    }

    /// Categories the current scope's "select all" deliberately leaves alone,
    /// so the UI can say so rather than looking broken.
    var categoriesNeedingExplicitSelection: [ScanCategory] {
        Array(Set(findings.filter { $0.isSelectable && $0.item.category.requiresExplicitSelection }
            .map(\.item.category))).sorted { $0.title < $1.title }
    }

    func deselectAll() {
        selection = []
    }

    /// Reset to what the rules and the model agree on, discarding manual edits.
    func resetToRecommended() {
        selection = CleanPlanBuilder.defaultSelection(for: findings, rules: environment.rules)
    }

    // MARK: - Clean

    func performCleanup() async {
        // Not while an undo is putting files back: the undo ends by setting
        // the phase itself, which would drop this cleanup out of `.cleaning`
        // halfway through and re-enable scanning over it.
        guard phase == .results, !isUndoing, !selection.isEmpty else { return }
        scanGeneration += 1 // Invalidate any revalidation still evaluating old rows.
        phase = .cleaning
        cleanupProgress = (0, selection.count)

        let coordinator = environment.coordinator
        let snapshot = findings
        let selected = selection

        let outcome = await coordinator.execute(
            findings: snapshot,
            selection: selected,
            progress: { done, total, name in
                Task { @MainActor [weak self] in
                    self?.cleanupProgress = (done, total)
                    self?.progressText = name
                }
            }
        )

        let removedPaths = Set(outcome.removed.map(\.originalPath))
        findings.removeAll { removedPaths.contains($0.item.path) }
        selection = []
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
