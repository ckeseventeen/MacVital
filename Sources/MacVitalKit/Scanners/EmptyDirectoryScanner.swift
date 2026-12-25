import Foundation

/// Directories with nothing left in them.
///
/// These are what uninstalling leaves behind after every tool — including this
/// one — has taken the files: `~/Library/Application Support/SomeVendor/` with
/// an empty `Logs/` inside it and nothing else. They cost no meaningful disk
/// space, so this is not a space feature; it is a tidiness feature, and the
/// honest framing in the UI is "骨架", not "可回收 X GB".
///
/// Only the **topmost** empty directory of a run is reported. A vendor folder
/// containing three empty subfolders is one row, not four — removing the parent
/// takes the children with it, and listing all four would let the user tick a
/// child and a parent and then wonder why one of them failed.
public struct EmptyDirectoryScanner: Scanner {
    public let category: ScanCategory = .emptyFolders

    /// Deep enough to reach real residue, shallow enough that a stray symlink
    /// farm cannot turn this into a full-disk walk.
    private let maxDepth = 8

    /// Files that do not make a directory non-empty.
    ///
    /// Finder writes `.DS_Store` into any directory a window has ever been
    /// opened on, and a custom folder icon lives in `Icon\r`. Treating either
    /// as content would hide most genuinely empty folders on a normal Mac —
    /// every other cleaner ignores them for the same reason. It does mean a
    /// removal here deletes those two files, which is why the rationale says so.
    private static let ignorableFiles: Set<String> = [".DS_Store", ".localized", "Icon\r"]

    public init() {}

    public func scan(context: ScanContext, progress: @Sendable (ScanProgress) -> Void) async throws -> [ScanItem] {
        let roots = Self.roots(context: context).filter { FileWalker.exists(URL(fileURLWithPath: $0.path)) }
        var items: [ScanItem] = []

        for (position, root) in roots.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            progress(ScanProgress(
                category: category,
                message: PathRedaction.abbreviate(root.path),
                fraction: Double(position) / Double(max(roots.count, 1))
            ))
            await Task.yield()

            let url = URL(fileURLWithPath: root.path)
            // The root itself is never a candidate, however empty it is:
            // `~/Library/Caches` with nothing in it is a normal state, not
            // residue, and `ProtectedPaths` denies it anyway.
            for child in FileWalker.children(of: url, issues: context.issues) {
                if Task.isCancelled { throw CancellationError() }
                try collect(child, depth: 1, ruleID: root.ruleID, issues: context.issues, into: &items)
            }
        }

        progress(ScanProgress(category: category, message: "完成", fraction: 1.0))
        return items.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Appends `url` when it is the top of an empty run; otherwise descends
    /// into it looking for empty runs further down.
    ///
    /// Descending is the whole point and the first version did not do it: it
    /// only examined the direct children of each root, so
    /// `Application Support/Vendor/` holding a config file *and* an empty
    /// `Logs/` produced nothing at all — the parent was not empty, and the walk
    /// stopped there. That is the single most common shape of the residue this
    /// scanner exists to find.
    private func collect(_ url: URL, depth: Int, ruleID: String, issues: ScanIssueCollector, into items: inout [ScanItem]) throws {
        if Task.isCancelled { throw CancellationError() }
        guard depth <= maxDepth else { return }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true,
              // Never look inside a bundle. An app with an empty `Resources/`
              // is not residue, it is a shipped bundle, and proposing pieces of
              // one is how a working app gets broken.
              values.isPackage != true
        else { return }

        guard let measurement = try measureEmptiness(url, depth: depth, issues: issues), measurement.isEmpty else {
            // Not empty — but something inside it may be. Only this branch
            // recurses, so an empty run is still reported once, at its top.
            for child in FileWalker.children(of: url, issues: issues) {
                try collect(child, depth: depth + 1, ruleID: ruleID, issues: issues, into: &items)
            }
            return
        }

        let attributes = FileWalker.attributes(of: url)
        items.append(ScanItem(
            path: ProtectedPaths.normalize(url.path),
            displayName: url.lastPathComponent,
            category: .emptyFolders,
            ruleID: ruleID,
            kindHint: measurement.subdirectoryCount == 0
                ? "空目录"
                : "空目录（含 \(measurement.subdirectoryCount) 个同样为空的子目录）",
            // Reported as zero rather than the few KB the directory entries
            // occupy. Claiming a number here would inflate "可回收" with space
            // that removing them does not return.
            sizeBytes: 0,
            fileCount: 0,
            isDirectory: true,
            lastModified: attributes.modified,
            rebuildable: false
        ))
    }

    private struct Emptiness {
        var isEmpty: Bool
        var subdirectoryCount: Int
    }

    /// Recursive, post-order: a directory is empty when it holds no files worth
    /// counting and every subdirectory beneath it is empty too.
    private func measureEmptiness(_ url: URL, depth: Int, issues: ScanIssueCollector) throws -> Emptiness? {
        guard depth <= maxDepth else { return nil }
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                options: []
            )
        } catch {
            // Unreadable is not the same as empty. Refusing here is what keeps
            // a permission error from being reported as "nothing inside".
            if FileWalker.isPermissionError(error) {
                issues.recordPermissionDenied(at: url)
            }
            return nil
        }

        var subdirectories = 0
        for child in contents {
            if Task.isCancelled { throw CancellationError() }
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            else { return nil }

            // A symlink is content: the directory is not empty, and following
            // it would take us somewhere this scan has no business being.
            if values.isSymbolicLink == true { return Emptiness(isEmpty: false, subdirectoryCount: 0) }

            if values.isDirectory == true, values.isPackage != true {
                guard let nested = try measureEmptiness(child, depth: depth + 1, issues: issues), nested.isEmpty else {
                    return Emptiness(isEmpty: false, subdirectoryCount: 0)
                }
                subdirectories += 1 + nested.subdirectoryCount
                continue
            }

            guard Self.ignorableFiles.contains(child.lastPathComponent) else {
                return Emptiness(isEmpty: false, subdirectoryCount: 0)
            }
        }
        return Emptiness(isEmpty: true, subdirectoryCount: subdirectories)
    }

    // MARK: - Roots

    /// `~/Library` only, and read from the catalog rather than restated here.
    ///
    /// The list used to live in this file while the rule was a single
    /// `~/Library/**`, which meant the catalog could not tell you where this
    /// scanner reaches. Now each directory has its own rule and the pairing is
    /// derived from one list, so the sweep and the allowlist cannot drift.
    static func roots(context: ScanContext) -> [(path: String, ruleID: String)] {
        RuleCatalog.emptyFolderRoots.map { root in
            (path: "\(context.home)/\(root.relativePath)", ruleID: "empty.\(root.suffix)")
        }
    }
}
