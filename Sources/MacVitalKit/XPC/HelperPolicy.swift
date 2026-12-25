import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum HelperValidationError: LocalizedError, Equatable, Sendable {
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .rejected(let reason): return reason
        }
    }
}

/// Pure, testable path and container policy enforced by the privileged helper.
///
/// Keeping this in `MacVitalKit` lets unit tests cover the root helper's exact
/// admission rules without spawning a privileged daemon.
public struct HelperPolicy: Sendable {
    public let protectedPaths: ProtectedPaths
    public let rules: RuleIndex

    public init(
        protectedPaths: ProtectedPaths = ProtectedPaths(home: "/var/empty"),
        rules: RuleIndex = RuleIndex()
    ) {
        self.protectedPaths = protectedPaths
        self.rules = rules
    }

    public func validateRulePath(_ path: String) throws -> String {
        let normalized = ProtectedPaths.normalize(path)
        if let flag = SIPGuard.blockingFlag(at: normalized) {
            throw HelperValidationError.rejected("受系统保护（\(flag)），拒绝操作")
        }
        if let reason = protectedPaths.isHardDenied(normalized) {
            throw HelperValidationError.rejected("命中保护规则 \(reason.rawValue)")
        }
        guard rules.all.contains(where: {
            $0.requiresPrivilege && $0.pattern.matches(normalized)
        }) else {
            throw HelperValidationError.rejected("没有匹配的特权清理规则")
        }
        return normalized
    }

    public func validateQuarantineRootPath(
        _ path: String,
        clientUID: uid_t,
        clientHome: String
    ) throws -> String {
        guard clientUID != 0 else {
            throw HelperValidationError.rejected("拒绝 root 客户端")
        }
        let declared = ProtectedPaths.normalize(path)
        let expected = URL(fileURLWithPath: clientHome, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("MacVital", isDirectory: true)
            .appendingPathComponent("Quarantine", isDirectory: true)
        guard declared == ProtectedPaths.normalize(expected.path) else {
            throw HelperValidationError.rejected("隔离区不属于当前调用者的用户目录")
        }
        guard let resolved = SIPGuard.realPath(declared),
              ProtectedPaths.normalize(resolved) == declared
        else {
            throw HelperValidationError.rejected("隔离区包含符号链接")
        }
        return declared
    }

    public func quarantineComponents(_ path: String, root: String) throws -> [String] {
        let normalized = ProtectedPaths.normalize(path)
        guard normalized.hasPrefix(root + "/") else {
            throw HelperValidationError.rejected("路径不在隔离区内")
        }
        let suffix = String(normalized.dropFirst(root.count + 1))
        let components = suffix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw HelperValidationError.rejected("隔离路径包含非法组件")
        }
        return components
    }

    public func validateStoredItemComponents(
        _ path: String,
        root: String
    ) throws -> (identifier: String, name: String) {
        let relative = try quarantineComponents(path, root: root)
        guard relative.count == 3,
              relative[0] == "Items",
              UUID(uuidString: relative[1]) != nil
        else {
            throw HelperValidationError.rejected("隔离项目路径格式不合法")
        }
        return (identifier: relative[1], name: relative[2])
    }

    public func validateContainerIdentifier(_ path: String, root: String) throws -> String {
        let relative = try quarantineComponents(path, root: root)
        guard relative.count == 2,
              relative[0] == "Items",
              UUID(uuidString: relative[1]) != nil
        else {
            throw HelperValidationError.rejected("只能清除完整的隔离容器")
        }
        return relative[1]
    }

    public func validateSealMatch(
        sealedOriginalPath: String,
        requestedOriginalPath: String
    ) throws -> String {
        let original = ProtectedPaths.normalize(requestedOriginalPath)
        guard sealedOriginalPath == original else {
            throw HelperValidationError.rejected("隔离凭据与原位置不匹配")
        }
        return original
    }
}
