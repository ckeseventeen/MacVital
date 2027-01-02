import Foundation
import AppKit
import MacVitalKit
import SwiftUI

@MainActor
@Observable
final class QuarantineViewModel {
    private(set) var health: QuarantineHealth = .healthy
    private(set) var records: [QuarantineRecord] = []
    /// Containers under `Items/` that no record points at — invisible, never
    /// restorable, never swept. See `QuarantineStore.orphanedContainers`.
    private(set) var orphans: [QuarantineStore.Orphan] = []
    private(set) var historyEntries: [OperationHistoryEntry] = []
    var errorMessage: String?
    var statusMessage: String?
    private(set) var busyID: UUID?
    private(set) var isPurgingAll = false

    var isBusy: Bool { busyID != nil || isReaping || isPurgingAll }
    private(set) var isReaping = false

    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var totalBytes: Int64 { records.reduce(0) { $0 + $1.sizeBytes } }

    var orphanBytes: Int64 { orphans.reduce(0) { $0 + $1.sizeBytes } }
    var orphansWithContent: Int { orphans.filter { !$0.isEmpty }.count }

    var isManifestCorrupted: Bool {
        if case .manifestCorrupted = health { return true }
        return false
    }

    func reload() async {
        health = await environment.quarantine.health()
        records = await environment.quarantine.allRecords()
        orphans = await environment.quarantine.orphanedContainers()
        historyEntries = await environment.history.allEntries()
        await environment.refreshQuarantine(recentHistoryEntries: historyEntries)
        environment.refreshDiskSpace()
    }

    func reloadManifest() async {
        guard !isBusy else { return }
        health = await environment.quarantine.reloadManifest()
        await reload()
    }

    func revealQuarantineFolder() {
        if case .manifestCorrupted(_, let backupPath) = health,
           let backupPath,
           FileManager.default.fileExists(atPath: backupPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: backupPath)])
            return
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: environment.quarantineRoot)
    }

    func copyHistoryLog() async {
        let text = await environment.history.exportRedactedText()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusMessage = "已拷贝脱敏操作日志"
    }

    /// Collect every orphan in one go. There is nothing to choose between them
    /// — none is reachable from the UI and none can be restored — so a per-row
    /// list would be busywork.
    func discardOrphans() async {
        guard !isBusy, !orphans.isEmpty else { return }
        isReaping = true
        defer { isReaping = false }

        let targetOrphans = orphans
        let paths = Set(targetOrphans.map(\.path))
        let outcome = await environment.coordinator.discardOrphans(paths: paths)
        let failedCount = max(0, targetOrphans.count - outcome.removed)
        await environment.history.record(OperationHistoryEntry(
            kind: .discardOrphans,
            succeededCount: outcome.removed,
            skippedCount: failedCount,
            bytes: outcome.bytes,
            items: targetOrphans.prefix(20).map { orphan in
                OperationHistoryItem(
                    displayName: orphan.name,
                    redactedPath: orphan.path,
                    outcome: failedCount == 0 ? "已清理" : "已尝试清理"
                )
            }
        ))
        await reload()
        environment.refreshDiskSpace()
        if outcome.removed < paths.count {
            let stuck = paths.count - outcome.removed
            errorMessage = "清理了 \(outcome.removed)/\(paths.count) 个，还有 \(stuck) 个删不掉。"
                + "这类目录（Spelling、FontCollections 等）即使被移动过，系统仍按受保护内容对待，"
                + "需要「完整磁盘访问权限」。可以在系统设置里补上并重启 App，或用下面的按钮在访达中手动删除。"
        }
    }

    /// True when the privileged helper can never work on this build, so rows
    /// that need it should say so instead of failing on click.
    var helperUnavailableOnThisBuild: Bool { !HelperClient.isSupportedByThisBuild }

    /// Delegates to `RecordBlocker`, which lives in the kit because that is the
    /// layer with tests — and getting this decision wrong here is precisely
    /// what shipped last time.
    func blocker(for record: QuarantineRecord) -> RecordBlocker? {
        RecordBlocker.evaluate(record, privilegedRemovalPossible: HelperClient.isSupportedByThisBuild)
    }

    func revealOrphans() {
        guard let first = orphans.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first.path)])
    }

    func restore(_ record: QuarantineRecord) async {
        guard !isBusy else { return }
        errorMessage = nil
        busyID = record.id
        defer { busyID = nil }
        do {
            try await environment.coordinator.restore(record)
            await environment.history.record(OperationHistoryEntry(
                kind: .restore,
                succeededCount: 1,
                skippedCount: 0,
                bytes: record.sizeBytes,
                items: [OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "已还原"
                )]
            ))
            await reload()
        } catch {
            await environment.history.record(OperationHistoryEntry(
                kind: .restore,
                succeededCount: 0,
                skippedCount: 1,
                bytes: 0,
                items: [OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "失败",
                    detail: error.localizedDescription
                )]
            ))
            historyEntries = await environment.history.allEntries()
            environment.updateRecentHistory(from: historyEntries)
            errorMessage = error.localizedDescription
        }
    }

    func purge(_ record: QuarantineRecord) async {
        guard !isBusy else { return }
        errorMessage = nil
        busyID = record.id
        defer { busyID = nil }
        do {
            try await environment.coordinator.purge(record)
            await environment.history.record(OperationHistoryEntry(
                kind: .purge,
                succeededCount: 1,
                skippedCount: 0,
                bytes: record.sizeBytes,
                items: [OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "已永久删除"
                )]
            ))
            await reload()
        } catch {
            await environment.history.record(OperationHistoryEntry(
                kind: .purge,
                succeededCount: 0,
                skippedCount: 1,
                bytes: 0,
                items: [OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "失败",
                    detail: error.localizedDescription
                )]
            ))
            historyEntries = await environment.history.allEntries()
            environment.updateRecentHistory(from: historyEntries)
            errorMessage = error.localizedDescription
        }
    }

    /// Reports what did not go away.
    ///
    /// Every failure used to be swallowed by `try?`, so "全部删除" could remove
    /// nothing at all and say nothing about it — while the single-row 立即删除
    /// beside it surfaced the very same error.
    func purgeAll() async {
        guard !isBusy else { return }
        isPurgingAll = true
        errorMessage = nil
        defer { isPurgingAll = false }
        var failures: [String] = []
        var succeeded = 0
        var freedBytes: Int64 = 0
        var historyItems: [OperationHistoryItem] = []

        for record in records {
            do {
                try await environment.coordinator.purge(record)
                succeeded += 1
                freedBytes += record.sizeBytes
                historyItems.append(OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "已永久删除"
                ))
            } catch {
                failures.append("\(record.displayName)：\(error.localizedDescription)")
                historyItems.append(OperationHistoryItem(
                    displayName: record.displayName,
                    redactedPath: record.originalPath,
                    outcome: "失败",
                    detail: error.localizedDescription
                ))
            }
        }
        await environment.history.record(OperationHistoryEntry(
            kind: .purge,
            succeededCount: succeeded,
            skippedCount: failures.count,
            bytes: freedBytes,
            items: historyItems
        ))
        await reload()
        if !failures.isEmpty {
            errorMessage = "有 \(failures.count) 项没有删除成功：\n"
                + failures.prefix(3).joined(separator: "\n")
        }
    }

    func revealInFinder(_ record: QuarantineRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.storedPath)])
    }
}
