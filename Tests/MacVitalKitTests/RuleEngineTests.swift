import XCTest
@testable import MacVitalKit

/// These are the tests that matter. Everything else in this app is a feature;
/// this is the part where a mistake costs somebody their data.
final class RuleEngineTests: XCTestCase {

    private var sandbox: URL!
    private var engine: RuleEngine!
    private var rules: RuleIndex!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)

        rules = RuleIndex(rules: RuleCatalog.all + [testRule])
        engine = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex(entries: []),
            selfProtectedPrefixes: ["\(PathRedaction.home)/Library/Application Support/MacVital"]
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    /// A permissive rule scoped to the temp sandbox, so we can exercise the
    /// guards without touching anything real.
    private var testRule: CleanupRule {
        CleanupRule(
            id: "test.sandbox",
            category: .caches,
            pattern: "/**",
            kind: "测试",
            rationale: "测试用规则",
            allowedInUserData: true
        )
    }

    private func item(at url: URL, ruleID: String = "test.sandbox", isDirectory: Bool = false) -> ScanItem {
        ScanItem(
            path: url.path,
            category: .caches,
            ruleID: ruleID,
            kindHint: "测试",
            sizeBytes: 1024,
            isDirectory: isDirectory
        )
    }

    // MARK: - Default deny

    func testUnknownRuleIsDenied() throws {
        let file = sandbox.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)

        let decision = engine.evaluate(item(at: file, ruleID: "no.such.rule"))
        XCTAssertEqual(decision.admission, .deny)
        XCTAssertEqual(decision.denyReason, .unknownRule)
    }

    func testMissingPathIsDenied() {
        let decision = engine.evaluate(item(at: sandbox.appendingPathComponent("gone.txt")))
        XCTAssertEqual(decision.denyReason, .missing)
    }

    // MARK: - Protected paths

    func testSystemPathsAreDenied() {
        for path in ["/System/Library/CoreServices/Finder.app", "/bin/sh", "/usr/lib/dyld"] {
            let decision = engine.evaluate(item(at: URL(fileURLWithPath: path)))
            XCTAssertEqual(decision.admission, .deny, "expected deny for \(path)")
        }
    }

    func testHomeAndVolumeRootsAreDenied() {
        let home = URL(fileURLWithPath: PathRedaction.home)
        XCTAssertEqual(engine.evaluate(item(at: home)).admission, .deny)
        XCTAssertEqual(engine.evaluate(item(at: URL(fileURLWithPath: "/Users"))).admission, .deny)
        XCTAssertEqual(engine.evaluate(item(at: URL(fileURLWithPath: "/"))).admission, .deny)
    }

    func testShallowPathsAreDenied() {
        let decision = engine.evaluate(item(at: URL(fileURLWithPath: "/opt/somedir")))
        XCTAssertEqual(decision.denyReason, .pathTooShallow)
    }

    /// The structural deny list must not be conditional on the filesystem. A
    /// protected path answers "protected" whether or not it happens to exist —
    /// otherwise the verdict for the same rule changes with the state of the
    /// disk, and a protected path that is briefly absent reads as merely gone.
    func testProtectedPathsAreDeniedWithoutConsultingTheFilesystem() {
        let cases: [(String, DenyReason)] = [
            ("\(PathRedaction.home)/Library/Keychains/does-not-exist.keychain-db", .criticalPath),
            ("\(PathRedaction.home)/.ssh/does-not-exist", .criticalPath),
            ("/System/Library/NoSuchThing", .criticalPath),
            ("/opt/nothing-here", .pathTooShallow),
        ]
        for (path, expected) in cases {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path), "fixture must not exist: \(path)")
            XCTAssertEqual(
                engine.evaluate(item(at: URL(fileURLWithPath: path))).denyReason,
                expected,
                "expected \(expected) for \(path)"
            )
        }
    }

    /// The self-protection prefixes are compared against realpath-resolved
    /// candidates, so they have to survive the same normalisation. A prefix
    /// given as /var/... must still cover its own /private/var/... contents.
    func testSelfProtectionSurvivesFirmlinkNormalisation() throws {
        let quarantine = sandbox.appendingPathComponent("Quarantine", isDirectory: true)
        let inside = quarantine.appendingPathComponent("Items/abc", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)

        // Feed the prefix in unnormalised form on purpose — the temp directory
        // is reached through /var, while realpath resolves it to /private/var.
        let unnormalized = quarantine.path.replacingOccurrences(of: "/private/var/", with: "/var/")
        let selfAware = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex(entries: []),
            selfProtectedPrefixes: [unnormalized]
        )
        XCTAssertEqual(selfAware.evaluate(item(at: inside, isDirectory: true)).denyReason, .selfProtection)
    }

    func testKeychainDirectoryIsDenied() {
        let path = URL(fileURLWithPath: "\(PathRedaction.home)/Library/Keychains/login.keychain-db")
        XCTAssertEqual(engine.evaluate(item(at: path)).admission, .deny)
    }

    /// Documents is off limits unless the rule opts in — and the opt-in only
    /// exists for build output like node_modules.
    func testUserDataRequiresRuleOptIn() throws {
        let fakeHome = sandbox.appendingPathComponent("FakeHome", isDirectory: true)
        let documents = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        let target = documents.appendingPathComponent("MacVitalTestProbe", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let protectedPaths = ProtectedPaths(home: fakeHome.path)
        XCTAssertTrue(protectedPaths.isInSensitiveUserData("\(fakeHome.path)/Documents/taxes.pdf"))
        XCTAssertTrue(protectedPaths.isInSensitiveUserData("\(fakeHome.path)/Desktop/x/y"))
        XCTAssertFalse(protectedPaths.isInSensitiveUserData("\(fakeHome.path)/Library/Caches/foo"))

        let strictRule = CleanupRule(
            id: "test.strict",
            category: .caches,
            pattern: "/**",
            kind: "测试",
            rationale: "不允许进入用户数据目录",
            allowedInUserData: false
        )
        let strictEngine = RuleEngine(
            rules: RuleIndex(rules: [strictRule]),
            protectedPaths: protectedPaths,
            processIndex: RunningProcessIndex(entries: [])
        )
        let decision = strictEngine.evaluate(item(at: target, ruleID: "test.strict", isDirectory: true))
        XCTAssertEqual(decision.denyReason, .protectedUserData)
    }

    func testProtectedPathsNormalizesHomeFirmlink() {
        let protectedPaths = ProtectedPaths(home: "/var/folders/test/Home/")
        XCTAssertEqual(
            protectedPaths.isHardDenied("/private/var/folders/test/Home/.ssh/id_rsa"),
            .criticalPath
        )
        XCTAssertEqual(
            protectedPaths.isHardDenied("/private/var/folders/test/Home/Documents"),
            .criticalPath
        )
        XCTAssertTrue(
            protectedPaths.isInSensitiveUserData("/private/var/folders/test/Home/Documents/a.txt")
        )
    }

    // MARK: - Symlinks

    func testSymlinkIsRefusedRatherThanFollowed() throws {
        let target = sandbox.appendingPathComponent("real.txt")
        try Data("payload".utf8).write(to: target)
        let link = sandbox.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let decision = engine.evaluate(item(at: link))
        XCTAssertEqual(decision.denyReason, .symlinkEscape)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: - Pattern re-validation

    func testPathMustMatchTheClaimingRule() throws {
        let file = sandbox.appendingPathComponent("b.txt")
        try Data("x".utf8).write(to: file)

        // Claim a rule whose pattern cannot possibly cover a temp path.
        let decision = engine.evaluate(item(at: file, ruleID: "dev.xcode.derivedData"))
        XCTAssertEqual(decision.denyReason, .patternMismatch)
    }

    // MARK: - In-use detection

    func testRunningProcessBlocksRemoval() throws {
        let directory = sandbox.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("tool")
        try Data("#!/bin/sh\n".utf8).write(to: binary)

        let busyEngine = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex(entries: [
                .init(pid: 4242, executablePath: binary.path, bundleIdentifier: nil, localizedName: "Tool")
            ])
        )
        let decision = busyEngine.evaluate(item(at: directory, isDirectory: true))
        XCTAssertEqual(decision.denyReason, .inUse)
        XCTAssertTrue(decision.rationale.contains("4242"))
    }

    func testRunningAppBundleIDBlocksRemoval() throws {
        let directory = sandbox.appendingPathComponent("container", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let busyEngine = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex(entries: [
                .init(pid: 1, executablePath: "/Applications/Acme.app/Contents/MacOS/Acme",
                      bundleIdentifier: "com.acme.editor", localizedName: "Acme")
            ])
        )
        var busyItem = item(at: directory, isDirectory: true)
        busyItem.ownerHint = OwnerHint(bundleIdentifier: "com.acme.editor", appName: "Acme")

        XCTAssertEqual(busyEngine.evaluate(busyItem).denyReason, .inUse)
    }

    // MARK: - Self protection

    func testQuarantineStoreIsNeverRemovable() throws {
        let quarantine = sandbox.appendingPathComponent("Quarantine", isDirectory: true)
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        let inside = quarantine.appendingPathComponent("Items", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)

        let selfAware = RuleEngine(
            rules: rules,
            processIndex: RunningProcessIndex(entries: []),
            selfProtectedPrefixes: [quarantine.path]
        )
        XCTAssertEqual(selfAware.evaluate(item(at: inside, isDirectory: true)).denyReason, .selfProtection)
    }

    // MARK: - Happy path

    func testOrdinaryFileInSandboxIsAllowed() throws {
        let file = sandbox.appendingPathComponent("ok.txt")
        try Data("x".utf8).write(to: file)

        let decision = engine.evaluate(item(at: file))
        XCTAssertEqual(decision.admission, .allow)
        XCTAssertNil(decision.denyReason)
    }

    // MARK: - Catalog invariants

    /// Only rules whose artifacts are unambiguously build output may reach
    /// into Documents / Desktop. If this list grows, it should be deliberate.
    ///
    /// The user-file rules are the second, deliberate group: they exist to let
    /// the user pick their own large and duplicate files, they are never
    /// pre-ticked, and since they carry the opt-in they are the ones whose
    /// pattern has to be readable. One per named root, rather than the single
    /// `~/**` this used to allow.
    func testUserDataOptInIsNarrow() {
        let optedIn = Set(RuleCatalog.all.filter(\.allowedInUserData).map(\.id))
        let buildOutput: Set<String> = [
            "dev.project.nodeModules",
            "dev.project.pods",
            "dev.project.swiftBuild",
            "dev.project.cargoTarget",
            "dev.project.pythonVenv",
            "dev.project.nextCache",
        ]
        let userFiles = Set(RuleCatalog.userFileRoots.flatMap {
            ["file.large.\($0.suffix)", "file.duplicate.\($0.suffix)"]
        })
        XCTAssertEqual(optedIn, buildOutput.union(userFiles))
    }

    /// The opt-in bypasses the Documents / Desktop ban, so the pattern is the
    /// only thing left bounding these rules. `~/**` bounded nothing: an item
    /// emitted with a user-file rule id and a `~/Library` path would have been
    /// admitted outright.
    func testUserFileRulesNameOneRootEach() {
        for rule in RuleCatalog.all where rule.allowedInUserData && rule.id.hasPrefix("file.") {
            XCTAssertFalse(rule.pattern.raw == "~/**", "\(rule.id) is unbounded")
            XCTAssertTrue(
                RuleCatalog.userFileRoots.contains { rule.pattern.raw == "~/\($0.relativePath)/**" },
                "\(rule.id) has pattern \(rule.pattern.raw), which names no declared root"
            )
            XCTAssertFalse(rule.autoSelectable, "\(rule.id) must never be pre-ticked")
        }
    }

    /// Nothing opted into user data may reach `~/Library`, whatever its root.
    func testUserDataOptInNeverReachesTheLibrary() {
        let engine = RuleEngine(rules: RuleIndex(), processIndex: RunningProcessIndex(entries: []))
        for rule in RuleCatalog.all where rule.allowedInUserData {
            let item = ScanItem(
                path: "\(PathRedaction.home)/Library/Preferences/.GlobalPreferences.plist",
                category: rule.category,
                ruleID: rule.id,
                kindHint: "测试",
                sizeBytes: 7,
                isDirectory: false
            )
            XCTAssertTrue(engine.evaluate(item).isDenied, "\(rule.id) admitted a ~/Library path")
        }
    }

    /// Every rule that asks for root must live in one of a small, enumerated
    /// set of system roots. The point is not the list itself — it is that
    /// adding a privileged rule somewhere new has to be a deliberate edit to
    /// this test, not something that slips in with a feature.
    func testPrivilegedRulesLiveOnlyInApprovedSystemRoots() {
        let approvedRoots = [
            "/Library/",
            // App bundles an installer wrote as root. Removing the app is the
            // point of the uninstaller, and a `root:wheel` bundle has no other
            // route — `ProtectedPaths` still hard-denies Safari and Utilities,
            // and the two-component carve-out for `/Applications/Foo.app` was
            // written for exactly this shape.
            "/Applications/",
            // Installer receipts. Reachable only through the single named
            // exemption in `ProtectedPaths.isInstallerReceipt`.
            "/private/var/db/receipts/",
        ]
        for rule in RuleCatalog.all where rule.requiresPrivilege {
            XCTAssertTrue(
                approvedRoots.contains { rule.pattern.raw.hasPrefix($0) },
                "\(rule.id) needs privilege but its pattern \(rule.pattern.raw) is not under an approved system root"
            )
            // Nothing privileged may ever point into the user's home: those
            // paths are writable without root, so a privilege requirement there
            // would mean the pattern is wrong.
            XCTAssertFalse(
                rule.pattern.raw.hasPrefix("~"),
                "\(rule.id) is privileged but points into the home directory"
            )
        }
    }
}

/// Guards on the shape of the catalog itself.
///
/// The premise of this file is that reading a rule's pattern tells you the
/// complete set of paths it can ever authorise. A wildcard that swallows a
/// whole tree breaks that premise silently — and did: a plug-in rule shipped
/// with `~/Library/**`, which authorises every path under Library, on the
/// reasoning that the planner only ever produced plug-in paths. That is a
/// property of today's caller, not of the catalog.
extension RuleEngineTests {

    /// Patterns whose breadth is deliberate, each for a stated reason.
    ///
    /// This was two hand-written entries — `~/**` for the user-file rules and
    /// `~/Library/**` for the empty-folder rule — on the grounds that narrowing
    /// them would mean enumerating the roots. Enumerating the roots turned out
    /// to be the right answer: both are now one rule per named directory,
    /// generated from the list the matching scanner walks, so the breadth is
    /// bounded by something a reader can see.
    ///
    /// Derived from the catalog rather than restated, so a root added to a
    /// sweep does not need this list edited too — while any *other* shallow
    /// `**` still has to answer for itself below.
    private static var approvedBroadPatterns: Set<String> {
        Set(RuleCatalog.userFileRoots.map { "~/\($0.relativePath)/**" })
            .union(RuleCatalog.emptyFolderRoots.map { "~/\($0.relativePath)/**" })
    }

    func testRulePatternsAreNotBroaderThanNecessary() {
        for rule in RuleCatalog.all {
            let raw = rule.pattern.raw
            guard raw.hasSuffix("/**") else { continue }
            guard !Self.approvedBroadPatterns.contains(raw) else { continue }

            // A `**` deeper in the tree is fine — `~/Library/Caches/Yarn/**`
            // still names exactly one directory. What is not fine is a `**`
            // hanging directly off a top-level root.
            let components = raw.split(separator: "/").dropLast()
            XCTAssertGreaterThanOrEqual(
                components.count, 3,
                "\(rule.id) uses \(raw), which authorises far more than it needs to"
            )
        }
    }

    /// Every generated plug-in rule names exactly one directory.
    func testPluginRulesNameASingleDirectory() {
        XCTAssertFalse(RuleCatalog.pluginResidue.isEmpty)
        for rule in RuleCatalog.pluginResidue {
            XCTAssertTrue(
                rule.pattern.raw.hasSuffix("/*"),
                "\(rule.id) should match one directory's direct children, not \(rule.pattern.raw)"
            )
            XCTAssertFalse(rule.pattern.raw.contains("**"), "\(rule.id) must not recurse")
            XCTAssertFalse(rule.autoSelectable, "\(rule.id) must not auto-select")
        }
    }

    /// Rule ids have to be unique — `RuleIndex` keys on them, and a duplicate
    /// would silently shadow whichever came second.
    func testRuleIDsAreUnique() {
        let ids = RuleCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate rule ids: \(Dictionary(grouping: ids) { $0 }.filter { $0.value.count > 1 }.keys)")
    }

    func testModernAIDevCacheRulesAreSafeAndExplicit() {
        let expected: [(id: String, sampleRelative: String)] = [
            ("dev.huggingface.cache", ".cache/huggingface/hub/models--demo"),
            ("dev.ollama.models", ".ollama/models/blobs/sha256-demo"),
            ("dev.playwright.browsers", "Library/Caches/ms-playwright/chromium-1234"),
            ("dev.uv.cache", "Library/Caches/uv/archive-v0/demo"),
            ("dev.bun.cache", ".bun/install/cache/demo"),
            ("dev.conda.pkgs", ".conda/pkgs/demo-pkg"),
        ]
        let protected = ProtectedPaths()
        let rulesByID = Dictionary(uniqueKeysWithValues: RuleCatalog.developerResidue.map { ($0.id, $0) })

        for entry in expected {
            guard let rule = rulesByID[entry.id] else {
                XCTFail("missing rule \(entry.id)")
                continue
            }
            XCTAssertFalse(rule.autoSelectable, "\(entry.id) must not auto-select")
            XCTAssertFalse(rule.allowedInUserData, "\(entry.id) must not opt into user data")
            XCTAssertFalse(rule.requiresPrivilege, "\(entry.id) must not require privilege")
            XCTAssertTrue(rule.rebuildable, "\(entry.id) should be marked rebuildable")
            XCTAssertTrue(rule.pattern.matches(rule.pattern.literalPrefix), "\(entry.id) should match its literal prefix")
            let samplePath = ProtectedPaths.normalize("\(PathRedaction.home)/\(entry.sampleRelative)")
            XCTAssertTrue(rule.pattern.matches(samplePath), "\(entry.id) failed to match \(samplePath)")
            XCTAssertNil(protected.isHardDenied(rule.pattern.literalPrefix), "\(entry.id) literal prefix should not be hard-denied")
            XCTAssertNil(protected.isHardDenied(samplePath), "\(entry.id) sample path should not be hard-denied")
        }
    }
}

/// A build that cannot reach root must not offer to remove root-owned paths.
///
/// A sweep used to tick a dozen /Library/LaunchDaemons entries, the user
/// pressed 移入隔离区, and every one came back in the skipped list with a
/// code-signing complaint about the privileged helper. The reported "可回收"
/// total counted them too.
extension RuleEngineTests {

    private func privilegedSandboxRule() -> CleanupRule {
        CleanupRule(
            id: "test.privileged",
            category: .appResidue,
            pattern: "\(ProtectedPaths.normalize(sandbox.path))/**",
            kind: "系统守护进程",
            rationale: "测试用特权规则",
            requiresPrivilege: true
        )
    }

    private func privilegedSandboxItem() throws -> ScanItem {
        let plist = sandbox.appendingPathComponent("com.acme.daemon.plist")
        try Data("plist".utf8).write(to: plist)
        return ScanItem(
            path: ProtectedPaths.normalize(plist.path),
            category: .appResidue,
            ruleID: "test.privileged",
            kindHint: "系统守护进程",
            sizeBytes: 2048,
            isDirectory: false
        )
    }

    private func engine(privileged possible: Bool) -> RuleEngine {
        RuleEngine(
            rules: RuleIndex(rules: [privilegedSandboxRule()]),
            processIndex: RunningProcessIndex(entries: []),
            privilegedRemovalPossible: possible
        )
    }

    func testPrivilegedPathIsDeniedWhenTheHelperCannotWork() throws {
        let item = try privilegedSandboxItem()
        let decision = engine(privileged: false).evaluate(item)
        XCTAssertTrue(decision.isDenied)
        XCTAssertEqual(decision.denyReason, .privilegedHelperUnavailable)
    }

    func testPrivilegedPathIsOfferedWhenTheHelperCanWork() throws {
        let item = try privilegedSandboxItem()
        let decision = engine(privileged: true).evaluate(item)
        XCTAssertEqual(decision.admission, .allowWithPrivilege)
    }

    /// The distinction matters: the path is removable in principle, just not by
    /// this copy of the app. Reporting it as SIP-protected would be false.
    func testUnavailableHelperIsNotReportedAsProtection() {
        XCTAssertNotEqual(DenyReason.privilegedHelperUnavailable, .systemIntegrityProtected)
        XCTAssertNotEqual(DenyReason.privilegedHelperUnavailable, .immutableFlag)
    }
}

/// Only a `requiresPrivilege` rule may be routed to the helper.
///
/// `HelperPolicy.validateRulePath` accepts a path only when a
/// `requiresPrivilege` rule in the shared catalog matches it. The engine used
/// to send anything it could not unlink to the helper regardless of its rule —
/// including plain user files — and every one of those came back
/// "没有匹配的特权清理规则". The two sides now agree on what root is for.
final class PrivilegeRoutingTests: XCTestCase {

    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacVitalPrivilege-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Restore write permission first or the sandbox itself cannot be removed.
        if let enumerator = FileManager.default.enumerator(atPath: sandbox.path) {
            for case let relative as String in enumerator {
                let child = sandbox.appendingPathComponent(relative)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: child.path)
            }
        }
        try? FileManager.default.removeItem(at: sandbox)
    }

    /// A rule anchored at the sandbox, so the test says nothing about the real
    /// catalog and touches nothing in the user's home.
    private func engine() -> RuleEngine {
        let rule = CleanupRule(
            id: "test.sandbox",
            category: .caches,
            pattern: "\(ProtectedPaths.normalize(sandbox.path))/**",
            kind: "测试",
            rationale: "测试用",
            requiresPrivilege: false
        )
        return RuleEngine(
            rules: RuleIndex(rules: [rule]),
            processIndex: RunningProcessIndex(entries: []),
            privilegedRemovalPossible: true
        )
    }

    private func item(at url: URL) -> ScanItem {
        ScanItem(
            path: ProtectedPaths.normalize(url.path),
            category: .caches,
            ruleID: "test.sandbox",
            kindHint: "测试",
            sizeBytes: 7,
            isDirectory: false
        )
    }

    /// `unlink(2)` asks the *parent* for permission. A read-only file in a
    /// writable directory moves to quarantine perfectly well — this used to be
    /// reported as needing root, and root would have refused it too.
    func testReadOnlyFileInAWritableDirectoryIsAllowed() throws {
        let file = sandbox.appendingPathComponent("locked.bin")
        try Data("payload".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

        let decision = engine().evaluate(item(at: file))
        XCTAssertEqual(decision.admission, .allow, decision.rationale)
    }

    /// When the parent really is unwritable, the honest answer is "you cannot
    /// remove this" — not an offer of a helper that would refuse it.
    func testUnwritableParentIsDeniedRatherThanRoutedToRoot() throws {
        let directory = sandbox.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("child.bin")
        try Data("payload".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)

        let decision = engine().evaluate(item(at: file))
        XCTAssertTrue(decision.isDenied, "expected a deny, got \(decision.admission)")
        XCTAssertEqual(decision.denyReason, .notRemovableByUser)
        XCTAssertNotEqual(decision.admission, .allowWithPrivilege)
    }

    /// The two "cannot do this" reasons answer different questions and the UI
    /// says different things about them.
    func testNotRemovableIsDistinctFromHelperUnavailable() {
        XCTAssertNotEqual(DenyReason.notRemovableByUser, .privilegedHelperUnavailable)
    }

    func testRuleEngineAndHelperPolicyAgreeOnPrivilegedCatalogRules() {
        let policy = HelperPolicy()
        let index = RuleIndex()

        func samplePath(for pattern: String) -> String {
            var expanded = pattern
            if expanded.hasPrefix("~/") {
                expanded = PathRedaction.home + String(expanded.dropFirst(1))
            }
            expanded = expanded.replacingOccurrences(of: "**", with: "sample/item.bin")
            expanded = expanded.replacingOccurrences(of: "*", with: "sample")
            return ProtectedPaths.normalize(expanded)
        }

        for rule in RuleCatalog.all {
            let sample = samplePath(for: rule.pattern.raw)
            if rule.requiresPrivilege {
                XCTAssertNoThrow(
                    try policy.validateRulePath(sample),
                    "\(rule.id) is privileged but HelperPolicy rejected \(sample)"
                )
            } else {
                let overlappedByPrivileged = index.all.contains {
                    $0.requiresPrivilege && $0.pattern.matches(sample)
                }
                if !overlappedByPrivileged {
                    XCTAssertThrowsError(
                        try policy.validateRulePath(sample),
                        "\(rule.id) is non-privileged yet HelperPolicy accepted \(sample)"
                    )
                }
            }
        }
        XCTAssertThrowsError(try policy.validateRulePath("\(PathRedaction.home)/Library/Caches/com.acme.app"))
    }

    func testDefaultSelfProtectedPrefixesCoversQuarantineSupportAndAppBundle() throws {
        let quarantine = sandbox.appendingPathComponent("Support/Quarantine", isDirectory: true)
        let support = sandbox.appendingPathComponent("Support", isDirectory: true)
        let appBundle = sandbox.appendingPathComponent("PureMark.app", isDirectory: true)
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)

        let prefixes = RuleEngine.defaultSelfProtectedPrefixes(
            quarantineRoot: quarantine.path,
            appBundlePath: appBundle.path,
            supportDirectory: support.path
        )
        let expected = [
            ProtectedPaths.normalize(quarantine.path),
            ProtectedPaths.normalize(support.path),
            ProtectedPaths.normalize(appBundle.path),
        ]
        XCTAssertEqual(prefixes, expected)

        let deduped = RuleEngine.defaultSelfProtectedPrefixes(
            quarantineRoot: support.path,
            appBundlePath: appBundle.path,
            supportDirectory: support.path
        )
        XCTAssertEqual(deduped.count, 2)

        let rule = CleanupRule(
            id: "test.self",
            category: .caches,
            pattern: "/**",
            kind: "测试",
            rationale: "测试",
            allowedInUserData: true
        )
        let selfEngine = RuleEngine(
            rules: RuleIndex(rules: [rule]),
            processIndex: RunningProcessIndex(entries: []),
            selfProtectedPrefixes: prefixes
        )
        for target in [quarantine, support, appBundle] {
            let probe = target.appendingPathComponent("probe.bin")
            try Data("x".utf8).write(to: probe)
            let scanItem = ScanItem(
                path: ProtectedPaths.normalize(probe.path),
                category: .caches,
                ruleID: "test.self",
                kindHint: "测试",
                sizeBytes: 1,
                isDirectory: false
            )
            XCTAssertEqual(selfEngine.evaluate(scanItem).denyReason, .selfProtection)
        }
    }
}
