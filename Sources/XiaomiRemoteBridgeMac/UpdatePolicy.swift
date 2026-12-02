import Foundation

/// How Vibe Remote updates itself: Sparkle reads a signed appcast attached to
/// the latest GitHub Release, checks once a day, and installs only after the
/// user agrees.
enum UpdatePolicy {
    static let feedURLString = "https://github.com/RunzhouLi/vibe-remote/releases/latest/download/appcast.xml"
    static let scheduledCheckInterval: TimeInterval = 86_400
    static let allowsAutomaticInstallation = false

    static func displayVersion(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        return "\(version)（\(build)）"
    }
}
