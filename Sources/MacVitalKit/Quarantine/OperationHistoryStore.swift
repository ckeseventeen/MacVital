import Foundation

public enum OperationHistoryKind: String, Codable, Hashable, Sendable {
    case cleanup
    case uninstall
    case startupDisable
    case restore
    case purge
    case discardOrphans

    public var title: String {
        switch self {
        case .cleanup: return "垃圾清理"
        case .uninstall: return "卸载应用"
        case .startupDisable: return "停用启动项"
        case .restore: return "还原"
        case .purge: return "永久删除"
        case .discardOrphans: return "清理无主容器"
        }
    }
}

public struct OperationHistoryItem: Codable, Hashable, Sendable {
    public var displayName: String
    public var redactedPath: String
    public var outcome: String
    public var detail: String?

    public init(
        displayName: String,
        redactedPath: String,
        outcome: String,
        detail: String? = nil
    ) {
        self.displayName = displayName
        self.redactedPath = PathRedaction.redact(redactedPath)
        self.outcome = outcome
        self.detail = detail
    }
}

public struct OperationHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var kind: OperationHistoryKind
    public var succeededCount: Int
    public var skippedCount: Int
    public var bytes: Int64
    public var items: [OperationHistoryItem]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: OperationHistoryKind,
        succeededCount: Int,
        skippedCount: Int,
        bytes: Int64,
        items: [OperationHistoryItem] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.succeededCount = succeededCount
        self.skippedCount = skippedCount
        self.bytes = bytes
        self.items = items
    }
}

/// Persistent, redacted history of cleanup/uninstall/quarantine operations.
public actor OperationHistoryStore {
    private let fileURL: URL
    private let maxEntries: Int
    private var entries: [OperationHistoryEntry] = []
    private var loaded = false

    public init(fileURL: URL? = nil, maxEntries: Int = 200) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacVital", isDirectory: true)
            .appendingPathComponent("history.json")
        self.maxEntries = max(1, maxEntries)
    }

    public func allEntries() -> [OperationHistoryEntry] {
        loadIfNeeded()
        return entries.sorted { $0.timestamp > $1.timestamp }
    }

    public func record(_ entry: OperationHistoryEntry) {
        loadIfNeeded()
        var sanitized = entry
        sanitized.items = entry.items.map { item in
            OperationHistoryItem(
                displayName: item.displayName,
                redactedPath: PathRedaction.redact(item.redactedPath),
                outcome: item.outcome,
                detail: item.detail
            )
        }
        entries.insert(sanitized, at: 0)
        entries.sort { $0.timestamp > $1.timestamp }
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        persist()
    }

    public func exportRedactedText() -> String {
        loadIfNeeded()
        let formatter = ISO8601DateFormatter()
        let sorted = entries.sorted { $0.timestamp > $1.timestamp }
        guard !sorted.isEmpty else { return "暂无操作记录。" }

        var lines: [String] = []
        for entry in sorted {
            lines.append("[\(formatter.string(from: entry.timestamp))] \(entry.kind.title) · 成功 \(entry.succeededCount) 项 · 跳过/失败 \(entry.skippedCount) 项 · \(ByteFormat.string(entry.bytes))")
            for item in entry.items {
                var detailLine = "  - [\(item.outcome)] \(item.displayName) (\(PathRedaction.redact(item.redactedPath)))"
                if let detail = item.detail, !detail.isEmpty {
                    detailLine += "：\(detail)"
                }
                lines.append(detailLine)
            }
        }
        return lines.joined(separator: "\n")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([OperationHistoryEntry].self, from: data) {
            entries = decoded
        } else {
            Log.app.error("operation history failed to decode; keeping existing file untouched")
        }
    }

    private func persist() {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Log.app.error("operation history write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
