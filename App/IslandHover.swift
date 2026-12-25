import AppKit

/// macOS opens its island on a click only. This notices the pointer resting on it, so that it can open then too.
@MainActor
final class IslandHover {
    /// Time to open the island, or to keep it open.
    var onOpen: () -> Void = {}
    /// True if it should close now, or false after a click, when macOS decides.
    var onClose: (Bool) -> Void = { _ in }
    /// The microphone's island may be in the middle, with this one as a circle on its right.
    var indicator = false
    /// Alerts keep macOS's island open for three seconds each.
    private static let renewal = 2.2
    private var rest = PointerRest()
    private var opened: Date?
    private var timer: Timer?
    private var height: CGFloat = 0

    /// Pass what macOS's island shows, or nil while there is none.
    func watch(_ state: AgentActivity.ContentState?) {
        guard let state else {
            timer?.invalidate()
            (timer, rest, opened) = (nil, PointerRest(), nil)
            return
        }
        height = IslandDetails.height(state)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }),
              let before = screen.auxiliaryTopLeftArea, let after = screen.auxiliaryTopRightArea else { return }
        let point = NSEvent.mouseLocation, x = point.x - (before.maxX + after.minX) / 2, down = screen.frame.maxY - point.y
        let onIsland = down >= 0 && down < 41 && x >= -108 && x <= (indicator ? 124 : 108)
        let onCard = down >= 0 && down < height + 10 && abs(x) <= IslandDetails.width / 2 + 5
        if rest.look(onIsland: onIsland, onCard: onCard, pressed: NSEvent.pressedMouseButtons != 0) {
            if let opened, Date().timeIntervalSince(opened) < Self.renewal { return }
            opened = Date()
            onOpen()
        } else if opened != nil {
            opened = nil
            onClose(!rest.blocked)
        }
    }
}

/// Decides when the pointer has rested on the island, and when it has left again.
struct PointerRest {
    private(set) var isOpen = false
    private var since: Date?
    private(set) var blocked = false

    /// Stay closed until the pointer has left.
    mutating func block() { (isOpen, since, blocked) = (false, nil, true) }

    mutating func look(onIsland: Bool, onCard: Bool, pressed: Bool, at now: Date = Date()) -> Bool {
        // A click on macOS's island opens or closes that one, so get out of its way.
        if onIsland, pressed { block() }
        if blocked, !onIsland, !onCard { blocked = false }
        guard !blocked else { return false }
        // Not at once: the pointer may only be passing by, or slip off the edge for a moment.
        guard isOpen ? !onCard : onIsland else { since = nil; return isOpen }
        guard let since else { self.since = now; return isOpen }
        if now.timeIntervalSince(since) >= (isOpen ? 0.25 : 0.1) { (isOpen, self.since) = (!isOpen, nil) }
        return isOpen
    }
}
