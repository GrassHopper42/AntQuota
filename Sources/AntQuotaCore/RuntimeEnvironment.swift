import Foundation

public struct RuntimeEnvironment: Equatable, Sendable {
    public static let current = RuntimeEnvironment(mainBundleURL: Bundle.main.bundleURL)

    public let mainBundleURL: URL

    public init(mainBundleURL: URL) {
        self.mainBundleURL = mainBundleURL
    }

    public var supportsUserNotifications: Bool {
        mainBundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }
}
