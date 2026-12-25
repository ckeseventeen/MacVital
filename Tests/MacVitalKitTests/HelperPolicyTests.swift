import XCTest
@testable import MacVitalKit

final class HelperPolicyTests: XCTestCase {

    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalHelperPolicy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    // MARK: - Rule path validation

    func testValidateRulePathAcceptsOnlyPrivilegedNonDeniedPaths() {
        let policy = HelperPolicy()

        XCTAssertNoThrow(try policy.validateRulePath("/Library/LaunchDaemons/com.acme.agent.plist"))
        XCTAssertNoThrow(try policy.validateRulePath("/Applications/Acme.app"))
        XCTAssertNoThrow(try policy.validateRulePath("/private/var/db/receipts/com.acme.pkg.bom"))

        XCTAssertThrowsError(try policy.validateRulePath("\(PathRedaction.home)/Library/Caches/foo"))
        XCTAssertThrowsError(try policy.validateRulePath("/Applications/Safari.app"))
        XCTAssertThrowsError(try policy.validateRulePath("/System/Library/CoreServices/Finder.app"))
        XCTAssertThrowsError(try policy.validateRulePath("/private/var/db/dslocal/a"))
    }

    // MARK: - Quarantine root validation

    func testValidateQuarantineRootPathEnforcesUIDHomeAndNoSymlinks() throws {
        let policy = HelperPolicy()
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let quarantine = fakeHome
            .appendingPathComponent("Library/Application Support/MacVital/Quarantine", isDirectory: true)
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)

        XCTAssertEqual(
            try policy.validateQuarantineRootPath(quarantine.path, clientUID: 501, clientHome: fakeHome.path),
            ProtectedPaths.normalize(quarantine.path)
        )
        XCTAssertThrowsError(
            try policy.validateQuarantineRootPath(quarantine.path, clientUID: 0, clientHome: fakeHome.path)
        )
        XCTAssertThrowsError(
            try policy.validateQuarantineRootPath(
                sandbox.appendingPathComponent("other/Quarantine").path,
                clientUID: 501,
                clientHome: fakeHome.path
            )
        )

        let symlinkHome = sandbox.appendingPathComponent("symlink-home", isDirectory: true)
        let parent = symlinkHome.appendingPathComponent("Library/Application Support/MacVital", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let realTarget = sandbox.appendingPathComponent("real-target", isDirectory: true)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        let linkQuarantine = parent.appendingPathComponent("Quarantine")
        try FileManager.default.createSymbolicLink(at: linkQuarantine, withDestinationURL: realTarget)

        XCTAssertThrowsError(
            try policy.validateQuarantineRootPath(linkQuarantine.path, clientUID: 501, clientHome: symlinkHome.path)
        )
    }

    // MARK: - Stored items, containers & seals

    func testValidateStoredItemAndContainerComponents() throws {
        let policy = HelperPolicy()
        let root = "/Users/alice/Library/Application Support/MacVital/Quarantine"
        let uuid = UUID().uuidString

        let stored = try policy.validateStoredItemComponents("\(root)/Items/\(uuid)/payload.plist", root: root)
        XCTAssertEqual(stored.identifier, uuid)
        XCTAssertEqual(stored.name, "payload.plist")

        let containerID = try policy.validateContainerIdentifier("\(root)/Items/\(uuid)", root: root)
        XCTAssertEqual(containerID, uuid)

        XCTAssertThrowsError(try policy.validateStoredItemComponents("\(root)/Items/\(uuid)/../secret", root: root))
        XCTAssertThrowsError(try policy.validateStoredItemComponents("\(root)/Items/not-a-uuid/payload", root: root))
        XCTAssertThrowsError(try policy.validateStoredItemComponents("\(root)/Items/\(uuid)", root: root))
        XCTAssertThrowsError(try policy.validateStoredItemComponents("/tmp/outside/Items/\(uuid)/payload", root: root))

        XCTAssertThrowsError(try policy.validateContainerIdentifier("\(root)/Items/not-a-uuid", root: root))
        XCTAssertThrowsError(try policy.validateContainerIdentifier("\(root)/Items/\(uuid)/nested", root: root))
        XCTAssertThrowsError(try policy.validateContainerIdentifier("\(root)/Items/\(uuid)/..", root: root))
        XCTAssertThrowsError(try policy.validateContainerIdentifier("/tmp/Items/\(uuid)", root: root))
    }

    func testValidateSealMatch() throws {
        let policy = HelperPolicy()
        let path = "/Library/LaunchDaemons/com.acme.agent.plist"
        XCTAssertEqual(
            try policy.validateSealMatch(sealedOriginalPath: path, requestedOriginalPath: path),
            ProtectedPaths.normalize(path)
        )
        XCTAssertThrowsError(
            try policy.validateSealMatch(
                sealedOriginalPath: path,
                requestedOriginalPath: "/Library/LaunchDaemons/com.other.plist"
            )
        )
    }

    // MARK: - Idle shutdown monitor

    func testIdleShutdownMonitorFiresWhenQuiet() {
        let fired = expectation(description: "idle monitor fired")
        let monitor = IdleShutdownMonitor(timeout: 0.08) {
            fired.fulfill()
        }
        monitor.arm()
        wait(for: [fired], timeout: 1.0)
    }

    func testIdleShutdownMonitorSuspendsDuringActivity() {
        let earlyFire = expectation(description: "must not fire while active")
        earlyFire.isInverted = true
        let afterEnd = expectation(description: "fires after activity ends")
        let state = FireFlag()

        let monitor = IdleShutdownMonitor(timeout: 0.08) {
            if state.markAndCheckWasActive() {
                earlyFire.fulfill()
            } else {
                afterEnd.fulfill()
            }
        }
        state.setActive(true)
        monitor.beginActivity()
        monitor.arm()
        wait(for: [earlyFire], timeout: 0.25)

        state.setActive(false)
        monitor.endActivity()
        wait(for: [afterEnd], timeout: 1.0)
    }

    func testIdleShutdownMonitorCancelPreventsFiring() {
        let fired = expectation(description: "cancelled monitor must not fire")
        fired.isInverted = true
        let monitor = IdleShutdownMonitor(timeout: 0.08) {
            fired.fulfill()
        }
        monitor.arm()
        monitor.cancel()
        wait(for: [fired], timeout: 0.25)
    }

    // MARK: - Code requirement

    func testCodeRequirementPinsDeveloperIDOIDsAndIdentifier() {
        let certReq = CodeRequirement.developerIDCertificateRequirement(team: "TEAM123456")
        XCTAssertTrue(certReq.contains("anchor apple generic"))
        XCTAssertTrue(certReq.contains("certificate leaf[subject.OU] = \"TEAM123456\""))
        XCTAssertTrue(certReq.contains("1.2.840.113635.100.6.2.6"))
        XCTAssertTrue(certReq.contains("1.2.840.113635.100.6.1.13"))

        let fullReq = CodeRequirement.requirement(identifier: HelperConstants.appBundleIdentifier, team: "TEAM123456")
        XCTAssertTrue(fullReq.contains("identifier \"\(HelperConstants.appBundleIdentifier)\""))
        XCTAssertTrue(fullReq.contains("1.2.840.113635.100.6.2.6"))
    }

    // MARK: - CacheScanner ownerHint

    func testCacheScannerOwnerHintPopulatesBundleIDForInstalledAndSimilarMatches() {
        let index = InstalledAppIndex(apps: [
            InstalledAppIndex.App(
                bundleIdentifier: "com.acme.Widget",
                name: "Acme Widget",
                path: "/Applications/Acme Widget.app"
            )
        ])

        let installedOwner = CacheScanner.ownerHint(forCacheName: "com.acme.Widget", index: index)
        XCTAssertEqual(installedOwner.appName, "Acme Widget")
        XCTAssertEqual(installedOwner.bundleIdentifier, "com.acme.Widget")

        let similarOwner = CacheScanner.ownerHint(forCacheName: "AcmeWidgetCache", index: index)
        XCTAssertEqual(similarOwner.appName, "Acme Widget")
        XCTAssertEqual(similarOwner.bundleIdentifier, "com.acme.Widget")
    }
}

private final class FireFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false

    func setActive(_ value: Bool) {
        lock.lock()
        active = value
        lock.unlock()
    }

    func markAndCheckWasActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }
}
