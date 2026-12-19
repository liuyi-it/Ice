//
//  MenuBarVisibility.swift
//  Ice
//

import Cocoa

/// A process-scoped visibility request. No system preferences are changed.
/// MenuBarAgent releases the request when Ice exits, even after a crash.
@MainActor
final class MenuBarVisibility {
    enum Failure: LocalizedError {
        case unavailable
        case accessibilityRequired

        var errorDescription: String? {
            switch self {
            case .unavailable: "系统菜单栏暂不支持按应用隐藏。请检查 macOS 版本和 Ice 签名。"
            case .accessibilityRequired: "请在系统设置的“隐私与安全性”中为 Ice 开启辅助功能权限。"
            }
        }
    }

    private static let framework = dlopen(
        "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore",
        RTLD_LAZY
    )
    private static let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    private static let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private static let invalidate = NSSelectorFromString("invalidate")
    // Keep system modules, including those added in newer system builds.
    private static let modules = (0...255).map(NSNumber.init(value:)) as NSArray

    private var assertion: NSObject?
    private var allowedApplications: Set<String>?
    private var agentPID: pid_t?

    func release() {
        assertion?.perform(Self.invalidate)
        assertion = nil
        allowedApplications = nil
        agentPID = nil
    }

    /// Callers serialize transitions. Keep the old request until the new one
    /// succeeds, so an error cannot partially apply a layout change.
    func apply(allowed: Set<String>?) async throws {
        guard let allowed else {
            release()
            return
        }
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        guard allowed != allowedApplications || pid != agentPID else {
            return
        }
        let next = try await Self.makeAssertion(allowed: allowed)
        release()
        assertion = next
        allowedApplications = allowed
        agentPID = pid
    }

    private static func makeAssertion(allowed: Set<String>) async throws -> NSObject {
        guard
            framework != nil,
            let configType = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
            let assertionType = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
            configType.instancesRespond(to: configure),
            assertionType.instancesRespond(to: activate),
            assertionType.instancesRespond(to: invalidate),
            let allocated = configType.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
            let config = allocated.perform(configure, with: modules, with: Array(allowed) as NSArray)?.takeRetainedValue()
        else {
            throw Failure.unavailable
        }

        let candidate = assertionType.init()
        let (responses, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let reply: @convention(block) (NSError?) -> Void = { error in
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.yield(())
                continuation.finish()
            }
        }
        candidate.perform(activate, with: config, with: reply)
        do {
            try await Task.withTimeout(.seconds(2)) {
                for try await _ in responses {
                    return
                }
                throw CancellationError()
            }
            try Task.checkCancellation()
            return candidate
        } catch {
            candidate.perform(invalidate)
            throw error
        }
    }
}
