import Foundation

/// Watching for menu bar hiders uses a part of macOS that Apple doesn't document. If a macOS update changes it, the app
/// could crash each time it opens. So after two starts in a row that didn't survive it, leave it out until the next update.
struct RiskyStart {
    private static let key = "menuBarWatchStarts"
    var defaults = UserDefaults.standard
    var system = ProcessInfo.processInfo.operatingSystemVersionString

    /// Call just before the risky part. False means to leave it out.
    func begin() -> Bool {
        let failed = (defaults.dictionary(forKey: Self.key)?[system] as? Int) ?? 0
        guard failed < 2 else { return false }
        defaults.set([system: failed + 1], forKey: Self.key)
        // A crash may be only a moment away.
        defaults.synchronize()
        return true
    }

    /// Call after begin() returned true, once it has clearly gone well.
    func survived() { defaults.removeObject(forKey: Self.key) }
}
