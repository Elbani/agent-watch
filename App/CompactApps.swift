import Foundation

/// Apps whose menus reach past the camera. While one is in front, the island is only a ring around the camera.
/// Measuring the menus would take the Accessibility permission, so this is a list the user can change.
enum CompactApps {
    private static let key = "compactApps"
    private static let known = ["com.jetbrains.", "com.google.android.studio", "com.apple.dt.Xcode"]

    static func contains(_ bundleID: String, in defaults: UserDefaults = .standard) -> Bool {
        (defaults.dictionary(forKey: key)?[bundleID] as? Bool) ?? known.contains { bundleID.hasPrefix($0) }
    }

    static func set(_ bundleID: String, _ compact: Bool, in defaults: UserDefaults = .standard) {
        var choices = defaults.dictionary(forKey: key) ?? [:]
        choices[bundleID] = compact
        defaults.set(choices, forKey: key)
    }
}
