import XCTest
@testable import MacVitalKit

/// A scanner that reports exactly what it is told to.
private struct StubScanner: MacVitalKit.Scanner {
    let category: ScanCategory
    let items: [ScanItem]

    func scan(context: ScanContext, progress: @Sendable (ScanProgress) -> Void) async throws -> [ScanItem] {
        progress(ScanProgress(category: category, message: "stub", fraction: 1.0))
        return items
    }
}

private struct FailingScanner: MacVitalKit.Scanner {
    let category: ScanCategory = .caches
    func scan(context: ScanContext, progress: @Sendable (ScanProgress) -> Void) async throws -> [ScanItem] {
        throw CocoaError(.fileReadNoPermission)
    }
}

final class ScanEngineTests: XCTestCase {

    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalScanEngine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    /// A path deep enough to clear the "shallower than three components" guard,
    /// so the rule engine's verdict is about the rule rather than the shape.
    private func makeFile(_ name: String) throws -> String {
        let url = sandbox.appendingPathComponent(name)
        try Data("payload".utf8).write(to: url)
        return ProtectedPaths.normalize(url.path)
    }

    private func item(path: String, category: ScanCategory, kind: String) -> ScanItem {
        ScanItem(
            path: path,
            category: category,
            ruleID: "file.large.downloads",
            kindHint: kind,
            sizeBytes: 7,
            isDirectory: false
        )
    }

    private func engine(scanners: [MacVitalKit.Scanner]) -> ScanEngine {
        ScanEngine(
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: scanners
        )
    }

    func testPartialFailureIsReportedAlongsideSuccessfulResults() async throws {
        let path = try makeFile("surviving.bin")
        let result = try await engine(scanners: [
            FailingScanner(),
            StubScanner(category: .largeFiles, items: [item(path: path, category: .largeFiles, kind: "大文件")]),
        ]).scan(categories: [.caches, .largeFiles], progress: { _ in })
        XCTAssertEqual(result.findings.count, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings[0].contains(ScanCategory.caches.title))
    }

    // MARK: - Cross-scanner collisions

    /// The large-file and duplicate scanners walk the same roots, so one file
    /// could come back from both. That double-counted it in the summary, and
    /// ticking both rows made the second one fail during cleanup with
    /// "文件已不存在" about a file the user had just removed themselves.
    func testOnePathYieldsOneFinding() async throws {
        let path = try makeFile("shared.bin")
        let result = try await engine(scanners: [
            StubScanner(category: .duplicateFiles, items: [item(path: path, category: .duplicateFiles, kind: "副本")]),
            StubScanner(category: .largeFiles, items: [item(path: path, category: .largeFiles, kind: "大文件")]),
        ]).scan(categories: [.duplicateFiles, .largeFiles], progress: { _ in })

        XCTAssertEqual(result.findings.count, 1)
    }

    /// Scanners run concurrently, so the winner of a collision has to come from
    /// declaration order rather than from whoever happens to finish first.
    func testEarlierScannerWinsACollision() async throws {
        let path = try makeFile("shared.bin")

        for _ in 0..<5 {
            let result = try await engine(scanners: [
                StubScanner(category: .duplicateFiles, items: [item(path: path, category: .duplicateFiles, kind: "副本")]),
                StubScanner(category: .largeFiles, items: [item(path: path, category: .largeFiles, kind: "大文件")]),
            ]).scan(categories: [.duplicateFiles, .largeFiles], progress: { _ in })

            XCTAssertEqual(result.findings.first?.item.category, .duplicateFiles)
        }
    }

    // MARK: - Nested findings

    private let sandboxRule = CleanupRule(
        id: "test.sandbox",
        category: .developerResidue,
        pattern: "/**",
        kind: "测试",
        rationale: "测试用规则",
        allowedInUserData: true
    )

    private func folder(_ name: String) throws -> String {
        let url = sandbox.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ProtectedPaths.normalize(url.path)
    }

    private func folderItem(path: String, ruleID: String) -> ScanItem {
        ScanItem(path: path, category: .developerResidue, ruleID: ruleID,
                 kindHint: "node_modules", sizeBytes: 70, isDirectory: true)
    }

    private func fileItem(path: String) -> ScanItem {
        ScanItem(path: path, category: .largeFiles, ruleID: "test.sandbox",
                 kindHint: "大文件", sizeBytes: 7, isDirectory: false)
    }

    /// A big file inside a folder that is already on the list was counted
    /// twice, and the second of the two failed during cleanup.
    func testFileInsideAListedFolderIsNotListedAgain() async throws {
        let modules = try folder("project/node_modules")
        let big = try makeFile("project/node_modules/electron.zip")
        let result = try await ScanEngine(
            rules: RuleIndex(rules: [sandboxRule]),
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: [
                StubScanner(category: .developerResidue, items: [folderItem(path: modules, ruleID: "test.sandbox")]),
                StubScanner(category: .largeFiles, items: [fileItem(path: big)]),
            ]
        ).scan(categories: [.developerResidue, .largeFiles], progress: { _ in })

        XCTAssertEqual(result.findings.map(\.item.path), [modules])
    }

    /// A locked folder cannot be removed, so it must not hide the file inside
    /// that can.
    func testFileInsideALockedFolderStaysListed() async throws {
        let modules = try folder("project/node_modules")
        let big = try makeFile("project/node_modules/electron.zip")
        let result = try await ScanEngine(
            rules: RuleIndex(rules: [sandboxRule]),
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: [
                // No such rule: the engine denies it, as it would any folder
                // it cannot vouch for.
                StubScanner(category: .developerResidue, items: [folderItem(path: modules, ruleID: "test.unknown")]),
                StubScanner(category: .largeFiles, items: [fileItem(path: big)]),
            ]
        ).scan(categories: [.developerResidue, .largeFiles], progress: { _ in })

        XCTAssertEqual(Set(result.findings.map(\.item.path)), [modules, big])
        XCTAssertEqual(result.deniedCount, 1)
    }

    /// A sibling that only shares a name prefix is not inside the folder.
    func testPrefixSiblingIsNotTreatedAsInside() async throws {
        let modules = try folder("project/node_modules")
        let sibling = try makeFile("project/node_modules.zip")
        let result = try await ScanEngine(
            rules: RuleIndex(rules: [sandboxRule]),
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: [
                StubScanner(category: .developerResidue, items: [folderItem(path: modules, ruleID: "test.sandbox")]),
                StubScanner(category: .largeFiles, items: [fileItem(path: sibling)]),
            ]
        ).scan(categories: [.developerResidue, .largeFiles], progress: { _ in })

        XCTAssertEqual(Set(result.findings.map(\.item.path)), [modules, sibling])
    }

    func testDistinctPathsAreAllKept() async throws {
        let first = try makeFile("one.bin")
        let second = try makeFile("two.bin")
        let result = try await engine(scanners: [
            StubScanner(category: .largeFiles, items: [
                item(path: first, category: .largeFiles, kind: "大文件"),
                item(path: second, category: .largeFiles, kind: "大文件"),
            ]),
        ]).scan(categories: [.largeFiles], progress: { _ in })

        XCTAssertEqual(Set(result.findings.map(\.item.path)), [first, second])
    }

    // MARK: - Progress

    /// Every scanner reports its own 0→1. Forwarding those unchanged made the
    /// bar jump between independent timelines; the engine now combines them.
    func testProgressNeverExceedsOneAndRises() async throws {
        let path = try makeFile("one.bin")
        let recorder = FractionRecorder()

        _ = try await engine(scanners: [
            StubScanner(category: .largeFiles, items: [item(path: path, category: .largeFiles, kind: "大文件")]),
            StubScanner(category: .caches, items: []),
        ]).scan(categories: [.largeFiles, .caches], progress: { recorder.record($0.fraction) })

        let fractions = recorder.values
        XCTAssertFalse(fractions.isEmpty)
        XCTAssertTrue(fractions.allSatisfy { $0 >= 0 && $0 <= 1 }, "fractions out of range: \(fractions)")
        // Two scanners, one of them done: the combined figure must be a
        // fraction of the whole, never a single scanner's own 1.0.
        XCTAssertTrue(fractions.contains { $0 > 0 && $0 < 0.9 }, "no partial progress reported: \(fractions)")
    }

    /// The explanation pass belongs to no category. It used to be reported as
    /// `.developerResidue`, which put "开发者残留 · 生成说明" on screen.
    func testExplanationPhaseCarriesNoCategory() async throws {
        let path = try makeFile("one.bin")
        let recorder = MessageRecorder()

        _ = try await engine(scanners: [
            StubScanner(category: .largeFiles, items: [item(path: path, category: .largeFiles, kind: "大文件")]),
        ]).scan(categories: [.largeFiles], progress: { recorder.record($0) })

        let explanation = recorder.values.first { $0.message == "生成说明" }
        XCTAssertNotNil(explanation)
        XCTAssertNil(explanation?.category)
    }

    func testPermissionDeniedIssuesSurfaceAsScanWarning() async throws {
        let scanner = PermissionReportingScanner(
            deniedURL: URL(fileURLWithPath: "\(PathRedaction.home)/Library/Protected")
        )
        let result = try await engine(scanners: [scanner])
            .scan(categories: [.caches], progress: { _ in })

        XCTAssertTrue(
            result.warnings.contains { $0.contains("权限不足") },
            "expected permission warning, got \(result.warnings)"
        )
    }

    // MARK: - Ignored paths

    func testIgnoredPathsExcludeExactAndSubtreeWithoutAffectingSiblings() async throws {
        let exact = try makeFile("exact.bin")
        let inside = try makeFile("keep_dir/nested/file.bin")
        let keepDir = ProtectedPaths.normalize(sandbox.appendingPathComponent("keep_dir").path)
        let sibling = try makeFile("keep_dir_sibling/file.bin")
        let kept = try makeFile("normal.bin")
        let homeRelativePrefix = "~/ignored-demo-nonexistent"
        let normalizedHomeSample = ProtectedPaths.normalize("\(PathRedaction.home)/ignored-demo-nonexistent/sub.bin")

        XCTAssertTrue(ScanEngine.isIgnored(
            normalizedHomeSample,
            ignoredPrefixes: ScanEngine.normalizedIgnoredPrefixes([homeRelativePrefix, "/"])
        ))
        XCTAssertFalse(ScanEngine.isIgnored(
            kept,
            ignoredPrefixes: ScanEngine.normalizedIgnoredPrefixes(["/"])
        ))

        let options = ScanOptions(ignoredPaths: [exact, keepDir, "/"])
        let result = try await ScanEngine(
            rules: RuleIndex(rules: [sandboxRule]),
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: [
                StubScanner(category: .largeFiles, items: [
                    fileItem(path: exact),
                    fileItem(path: inside),
                    fileItem(path: sibling),
                    fileItem(path: kept),
                ]),
            ]
        ).scan(categories: [.largeFiles], options: options, progress: { _ in })

        XCTAssertEqual(Set(result.findings.map(\.item.path)), [sibling, kept])
    }

    func testIgnoredPathsNeverReachAdvisor() async throws {
        let ignored = try makeFile("private.bin")
        let visible = try makeFile("public.bin")
        let recorder = RecordingAdvisor()
        let options = ScanOptions(ignoredPaths: [ignored])

        let result = try await ScanEngine(
            rules: RuleIndex(rules: [sandboxRule]),
            advisor: recorder,
            quarantineRoot: sandbox.appendingPathComponent("Quarantine").path,
            scanners: [
                StubScanner(category: .largeFiles, items: [
                    fileItem(path: ignored),
                    fileItem(path: visible),
                ]),
            ]
        ).scan(categories: [.largeFiles], options: options, progress: { _ in })

        XCTAssertEqual(result.findings.map(\.item.path), [visible])
        let seenPaths = recorder.recordedPaths
        XCTAssertEqual(seenPaths.count, 1)
        XCTAssertFalse(seenPaths.contains { $0.contains("private.bin") })
        XCTAssertTrue(seenPaths.contains { $0.contains("public.bin") })
    }
}

private final class RecordingAdvisor: AIAdvisor, @unchecked Sendable {
    let source: AISource = .heuristic
    private let lock = NSLock()
    private var paths: [String] = []

    var recordedPaths: [String] {
        lock.lock(); defer { lock.unlock() }
        return paths
    }

    func assess(_ batch: [AIEvidence]) async throws -> [UUID: AIAssessment] {
        lock.lock()
        paths.append(contentsOf: batch.map(\.redactedPath))
        lock.unlock()
        return [:]
    }
}

private struct PermissionReportingScanner: MacVitalKit.Scanner {
    let category: ScanCategory = .caches
    let deniedURL: URL

    func scan(context: ScanContext, progress: @Sendable (ScanProgress) -> Void) async throws -> [ScanItem] {
        context.issues.recordPermissionDenied(at: deniedURL)
        return []
    }
}

// MARK: - Recorders

/// `progress` is `@Sendable` and called from the scanners' tasks, so the test
/// needs somewhere thread-safe to put what it sees.
private final class FractionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    func record(_ fraction: Double?) {
        guard let fraction else { return }
        lock.lock(); storage.append(fraction); lock.unlock()
    }

    var values: [Double] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

private final class MessageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ScanProgress] = []

    func record(_ progress: ScanProgress) {
        lock.lock(); storage.append(progress); lock.unlock()
    }

    var values: [ScanProgress] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}
