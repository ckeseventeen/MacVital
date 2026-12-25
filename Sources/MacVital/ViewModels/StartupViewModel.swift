import Foundation
import AppKit
import MacVitalKit

@MainActor
@Observable
final class StartupViewModel {
    struct Row: Identifiable {
        let item: LoginItem
        let decision: RuleDecision
        /// Built once, in `init`, and stored.
        ///
        /// This was a computed property, and `LoginItemScanner.scanItem(for:)`
        /// mints a fresh `ScanItem.id` on every call. So `rows.map(\.finding)`
        /// and `Set(rows.map(\.finding.id))` produced two disjoint sets of
        /// UUIDs, the coordinator's `findings.filter { selection.contains(…) }`
        /// matched nothing, and "停用" moved nothing while reporting success.
        let finding: Finding

        /// The process this job is running right now, if it is up. Resolved
        /// from the same snapshot the engine uses, so the two agree.
        let running: RunningProcess?

        struct RunningProcess: Equatable {
            var pid: pid_t
            var executablePath: String
        }

        var id: String { item.id }
        var isSelectable: Bool { !decision.isDenied }

        /// `KeepAlive` means launchd owns the process. Killing it is answered
        /// by launchd restarting it about a second later, and quarantining the
        /// plist does not change that either — the job stays loaded until the
        /// next login. So there is nothing to offer here but the truth.
        var stoppingWouldNotStick: Bool { item.keepAlive }

        var canStopNow: Bool { running != nil && !stoppingWouldNotStick }

        init(item: LoginItem, decision: RuleDecision, running: RunningProcess? = nil) {
            self.item = item
            self.decision = decision
            self.running = running
            self.finding = Finding(item: LoginItemScanner.scanItem(for: item), decision: decision)
        }
    }

    private(set) var rows: [Row] = []
    var selection: Set<String> = []
    private(set) var isLoading = false
    private(set) var isRemoving = false
    private(set) var summary: String?
    private(set) var stopMessage: String?
    var showOnlyOrphaned = false

    private let environment: AppEnvironment
    /// Only the newest reload may publish rows or clear `isLoading`. A reload
    /// that began before a removal describes the disk as it was, and landing
    /// after it would put the removed rows back on screen.
    private var loadGeneration = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var visibleRows: [Row] {
        showOnlyOrphaned ? rows.filter { $0.item.isOrphaned } : rows
    }

    var orphanCount: Int { rows.filter { $0.item.isOrphaned }.count }

    /// The one thing standing in the way, when it is the same thing for every
    /// row on screen.
    ///
    /// On a build without a working privileged helper that is every time: this
    /// machine's five launch items all live in `/Library`, `~/Library/LaunchAgents`
    /// is empty, and so the entire list comes back locked. The page said so
    /// only in a tooltip on each disabled checkbox — and a disabled control
    /// does not reliably show one — while the section headers said
    /// 「需要管理员授权」, which reads as "go and authorise it" rather than
    /// "this build cannot, and no amount of clicking will change that".
    ///
    /// `nil` as soon as anything is actionable, or when the rows are blocked
    /// for different reasons; a single banner would be a lie in both cases.
    var uniformBlocker: String? {
        let visible = visibleRows
        guard !visible.isEmpty, visible.allSatisfy({ !$0.isSelectable }) else { return nil }
        let reasons = Set(visible.compactMap(\.decision.denyReason))
        guard reasons.count == 1 else { return nil }
        return visible.first?.decision.rationale
    }

    var needsHelper: Bool {
        rows.contains { selection.contains($0.id) && $0.decision.admission == .allowWithPrivilege }
            && environment.helperStatus != .enabled
    }

    // MARK: - Load

    /// - Parameter preservingSelection: keep the ticks that still apply. A
    ///   refresh the user did not ask for — coming back to the window — must
    ///   not throw away what they had ticked; row IDs are plist paths, so they
    ///   survive the reload.
    func reload(preservingSelection: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if loadGeneration == generation { isLoading = false }
        }

        let rules = environment.rules
        let selfProtectedPrefixes = environment.selfProtectedPrefixes

        let loaded: [Row] = await Task.detached(priority: .userInitiated) {
            // This screen does not go through `ScanEngine`, so nothing else
            // drops the memoised answers. Without it, disabling an item and
            // watching the list reload still showed the old launchd verdict.
            ScanCaches.invalidate()
            let items = LoginItemScanner().scan()
            // One snapshot for both questions: what the engine sees as in use,
            // and which of these jobs is up right now.
            let processes = RunningProcessIndex.snapshot()
            let engine = RuleEngine(
                rules: rules,
                processIndex: processes,
                selfProtectedPrefixes: selfProtectedPrefixes
            )
            return items.map { item in
                let running = item.program
                    .flatMap { processes.executingProcess(under: ProtectedPaths.normalize($0)) }
                    .map { Row.RunningProcess(pid: $0.pid, executablePath: $0.executablePath) }
                return Row(
                    item: item,
                    decision: engine.evaluate(LoginItemScanner.scanItem(for: item)),
                    running: running
                )
            }
        }.value

        guard loadGeneration == generation else { return }
        rows = loaded
        // Nothing is pre-ticked. A startup item that looks dead to us may be
        // the thing the user's workflow depends on, and the orphan filter is
        // already one click away for the unambiguous cases.
        if preservingSelection {
            selection.formIntersection(Set(loaded.filter(\.isSelectable).map(\.id)))
        } else {
            selection = []
        }
    }

    // MARK: - Selection

    func toggle(_ row: Row) {
        guard row.isSelectable else { return }
        if selection.contains(row.id) { selection.remove(row.id) } else { selection.insert(row.id) }
    }

    func selectOrphaned() {
        selection = Set(rows.filter { $0.item.isOrphaned && $0.isSelectable }.map(\.id))
    }

    func deselectAll() { selection = [] }

    // MARK: - Stopping

    /// Stop the process a job is currently running.
    ///
    /// Separate from 停用, and neither replaces the other: quarantining the
    /// plist stops it starting *next* login, this stops it *now*. Doing only
    /// the first left the process running for the rest of the session, which
    /// the summary said out loud and could do nothing about.
    ///
    /// Returns false when it refused to go, so the caller can offer the
    /// harsher option.
    @discardableResult
    func stop(_ row: Row, force: Bool = false) async -> Bool {
        guard let running = row.running else { return true }
        let target = ProcessTerminator.Target.process(
            pid: running.pid,
            executablePath: running.executablePath,
            name: row.item.displayName
        )

        let outcome = force
            ? await ProcessTerminator.forceQuit(target)
            : await ProcessTerminator.quit(target)

        switch outcome {
        case .closed:
            stopMessage = "已结束「\(row.item.displayName)」。"
                + (row.isSelectable ? "它下次登录时仍会启动，除非一并停用。" : "")
            // Stopping one process is not a reason to drop what else the
            // user had ticked — the message even suggests disabling next.
            await reload(preservingSelection: true)
            return true
        case .stillRunning:
            stopMessage = nil
            return false
        case .notPermitted:
            stopMessage = "「\(row.item.displayName)」由系统或其他用户运行，"
                + "PureMark 不以 root 运行，无法结束它。停用后下次开机不再启动。"
            return true
        }
    }

    func clearStopMessage() { stopMessage = nil }

    /// Open the directory these locked items live in.
    ///
    /// The way out that the page never offered. PureMark cannot write to
    /// `/Library/LaunchDaemons` without the helper, but Finder can — it asks
    /// for an administrator password and moves the file. "需要管理员权限，
    /// 然后又授权不了" was an accurate reading of a screen that showed a wall
    /// and no door.
    ///
    /// The trade is real and worth stating where the user can see it: doing it
    /// in Finder means the plist goes to the Trash rather than the quarantine,
    /// so there is no one-click restore afterwards.
    func revealBlockedDirectory() {
        let directory = visibleRows.first(where: { !$0.isSelectable })?.item.scope.directory
            ?? LoginItem.Scope.daemon.directory
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
    }

    func reveal(_ row: Row) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.item.path)])
    }

    // MARK: - Disable

    /// "Disable" is a quarantine move, not `launchctl unload`. The job stops
    /// running from the next login, the plist is restorable for the whole
    /// retention window, and the operation goes through the same rule engine
    /// and privileged helper as every other removal.
    func disableSelected() async {
        // Not gated on `isLoading`: coming back to the window starts a reload,
        // and a confirmation that landed during it used to do nothing at all.
        // The rows the user confirmed are the ones acted on; the coordinator
        // re-evaluates each against the disk, and the reload below supersedes
        // whatever was in flight.
        guard !isRemoving, !selection.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }

        // One array, used for both arguments. Deriving the selection from a
        // second traversal is what broke this before.
        let findings = rows.filter { selection.contains($0.id) }.map(\.finding)
        let outcome = await environment.coordinator.execute(
            findings: findings,
            selection: Set(findings.map(\.id))
        )

        await environment.history.record(OperationHistoryEntry(
            kind: .startupDisable,
            succeededCount: outcome.removed.count,
            skippedCount: outcome.skipped.count,
            bytes: outcome.quarantinedBytes,
            items: outcome.removed.map {
                OperationHistoryItem(displayName: $0.displayName, redactedPath: $0.originalPath, outcome: "已停用")
            } + outcome.skipped.map {
                OperationHistoryItem(displayName: $0.item.displayName, redactedPath: $0.item.path, outcome: "跳过", detail: $0.reason)
            }
        ))
        await environment.refreshQuarantine()

        var lines = ["已停用 \(outcome.removed.count) 项，配置已移入隔离区，可随时还原。"]
        if !outcome.skipped.isEmpty {
            lines.append("跳过 \(outcome.skipped.count) 项：" + outcome.skipped.prefix(2).map(\.reason).joined(separator: "；"))
        }
        // Only true for the ones that are actually still up; the row-level
        // 停止 button handles those, and says so for the ones it cannot.
        lines.append("已在运行的进程不会被终止——用每行的「停止」按钮结束它，或重新登录。")
        summary = lines.joined(separator: "\n")

        selection = []
        await reload()
    }
}
