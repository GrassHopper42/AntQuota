import Foundation
import Testing

@testable import AntQuotaCore

@Suite("RuntimeEnvironment")
struct RuntimeEnvironmentTests {
    @Test("app bundle supports UserNotifications")
    func appBundleSupportsUserNotifications() {
        let environment = RuntimeEnvironment(
            mainBundleURL: URL(fileURLWithPath: "/Applications/AntQuota.app")
        )

        #expect(environment.supportsUserNotifications)
    }

    @Test("swift package debug directory does not support UserNotifications")
    func swiftPackageDebugDirectoryDoesNotSupportUserNotifications() {
        let environment = RuntimeEnvironment(
            mainBundleURL: URL(fileURLWithPath: "/workspace/.build/arm64-apple-macosx/debug/")
        )

        #expect(!environment.supportsUserNotifications)
    }
}
