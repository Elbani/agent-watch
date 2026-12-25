import Foundation

/// Keeps a click that was meant for something else from landing on a button that just appeared or moved.
struct ClickGuard {
    private var place: String?
    private var since = Date.distantPast

    /// Say where the buttons are now, or nil if they can't be seen.
    mutating func moved(to new: String?, at now: Date = Date()) {
        if new != place { (place, since) = (new, now) }
    }

    func accepts(at now: Date = Date()) -> Bool { place != nil && now.timeIntervalSince(since) > 1 }
}
