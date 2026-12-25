import XCTest
@testable import MacVitalKit

final class OperationHistoryTests: XCTestCase {

    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    func testRecordsPersistReloadAndRedactPaths() async {
        let file = sandbox.appendingPathComponent("history.json")
        let rawPath = "\(PathRedaction.home)/Library/Caches/com.acme.SecretApp"
        let store = OperationHistoryStore(fileURL: file)
        await store.record(OperationHistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            kind: .cleanup,
            succeededCount: 1,
            skippedCount: 0,
            bytes: 4096,
            items: [OperationHistoryItem(
                displayName: "com.acme.SecretApp",
                redactedPath: rawPath,
                outcome: "已隔离"
            )]
        ))

        let reloaded = OperationHistoryStore(fileURL: file)
        let entries = await reloaded.allEntries()
        XCTAssertEqual(entries.count, 1)
        let item = entries[0].items[0]
        XCTAssertFalse(item.redactedPath.contains(PathRedaction.home))
        if !PathRedaction.userName.isEmpty {
            XCTAssertFalse(item.redactedPath.contains(PathRedaction.userName))
        }
        XCTAssertTrue(item.redactedPath.hasPrefix("~/"))
    }

    func testMaxEntriesCapKeepsNewestRecords() async {
        let file = sandbox.appendingPathComponent("capped.json")
        let store = OperationHistoryStore(fileURL: file, maxEntries: 3)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0..<5 {
            await store.record(OperationHistoryEntry(
                timestamp: base.addingTimeInterval(Double(index)),
                kind: .cleanup,
                succeededCount: index,
                skippedCount: 0,
                bytes: Int64(index * 100)
            ))
        }

        let entries = await store.allEntries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.map(\.succeededCount), [4, 3, 2])
    }

    func testExportRedactedTextOmitsUsername() async {
        let file = sandbox.appendingPathComponent("export.json")
        let store = OperationHistoryStore(fileURL: file)
        await store.record(OperationHistoryEntry(
            kind: .purge,
            succeededCount: 1,
            skippedCount: 0,
            bytes: 1024,
            items: [OperationHistoryItem(
                displayName: "demo",
                redactedPath: "\(PathRedaction.home)/Library/Logs/demo.log",
                outcome: "已永久删除"
            )]
        ))

        let exported = await store.exportRedactedText()
        XCTAssertTrue(exported.contains("永久删除"))
        XCTAssertTrue(exported.contains("~/Library/Logs/demo.log"))
        XCTAssertFalse(exported.contains(PathRedaction.home))
        if !PathRedaction.userName.isEmpty {
            XCTAssertFalse(exported.contains(PathRedaction.userName))
        }
    }
}
