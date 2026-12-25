import AppKit
import CoreAudio

/// macOS opens its island on a click only. This notices the pointer resting on it, so that it can open then too.
@MainActor
final class IslandHover {
    /// Time to open the island, or to keep it open.
    var onOpen: () -> Void = {}
    /// True if it should close now, or false after a click, when macOS decides.
    var onClose: (Bool) -> Void = { _ in }
    /// Something else may have taken the island's place beside the menu bar icons. The newest gets it, so start again.
    var onMoved: () -> Void = {}
    /// The microphone's island may be in the middle, with this one as a circle on its right.
    var indicator = false
    /// Alerts keep macOS's island open for three seconds each.
    private static let renewal = 2.2
    private var rest = PointerRest()
    private var opened: Date?
    private var timer: Timer?
    private var height: CGFloat = 0
    private var asking = false
    private let marker = IslandMarker()
    private var sound = SoundStart()
    private var listened = Date.distantPast
    private var moved = Date.distantPast
    /// Where the pointer is. A test can put it anywhere.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    /// Pass what macOS's island shows, or nil while there is none.
    func watch(_ state: AgentActivity.ContentState?) {
        guard let state else {
            timer?.invalidate()
            (timer, rest, opened) = (nil, PointerRest(), nil)
            marker.remove()
            return
        }
        height = IslandDetails.height(state)
        asking = state.request != nil
        // It came just too early for the move, so listen for the sound again afterwards.
        if asking, Date().timeIntervalSince(moved) < 1 { sound = SoundStart() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        let point = pointer(), onIsland: Bool, onCard: Bool
        if let (screen, middle) = NSScreen.withIsland {
            marker.remove()
            let x = point.x - middle, down = screen.frame.maxY - point.y
            onIsland = down >= 0 && down < 41 && x >= -108 && x <= (indicator ? 124 : 108)
            onCard = down >= 0 && down < height + 10 && abs(x) <= IslandDetails.width / 2 + 5
        } else {
            // The lid is closed, or this Mac has a notch or no cutout at all. The island is then among the menu bar icons.
            if let opened, Date().timeIntervalSince(opened) > 0.5 { marker.learn() }
            // Now Playing appears in the island's place. Moving away from there would close a card that was opened with a click.
            if opened == nil, !rest.blocked, !asking, Date().timeIntervalSince(listened) > 1 {
                listened = Date()
                if sound.look(playing: SoundStart.isPlaying) {
                    moved = Date()
                    onMoved()
                }
            }
            guard let island = marker.island() else { return }
            let x = point.x - island.midX, down = island.maxY - point.y
            let near = down >= 0 && down <= island.height && abs(x) <= island.width / 2 + 3
            // Full-screen apps hide the menu bar, and have something of their own there.
            onIsland = near && (rest.isOpen || IslandMarker.menuBarShows())
            onCard = down >= 0 && down < island.height + IslandMarker.cardHeight(height) + 10 && abs(x) <= IslandMarker.cardWidth(asking) / 2 + 8
        }
        if rest.look(onIsland: onIsland, onCard: onCard, pressed: NSEvent.pressedMouseButtons != 0) {
            if let opened, Date().timeIntervalSince(opened) < Self.renewal { return }
            opened = Date()
            onOpen()
        } else if opened != nil {
            opened = nil
            marker.closed(replaced: !rest.blocked)
            onClose(!rest.blocked)
        }
    }
}

extension NSScreen {
    /// The screen macOS draws its island on, around the camera, and the middle of it.
    static var withIsland: (NSScreen, CGFloat)? {
        for screen in screens {
            guard let before = screen.auxiliaryTopLeftArea, let after = screen.auxiliaryTopRightArea,
                  isIsland(cutout: after.minX - before.maxX, width: screen.frame.width) else { continue }
            return (screen, (before.maxX + after.minX) / 2)
        }
        return nil
    }

    /// The camera takes up about 4% of the screen's width where there's an island, and a notch about 12%.
    nonisolated static func isIsland(cutout: CGFloat, width: CGFloat) -> Bool { cutout > 0 && cutout < width * 0.08 }
}

/// Notices when something has been playing for a while, unlike the short sounds of alerts.
struct SoundStart {
    private var since: Date?
    private var told = false

    /// True once each time.
    mutating func look(playing: Bool, at now: Date = Date()) -> Bool {
        guard playing else { (since, told) = (nil, false); return false }
        guard let since else { self.since = now; return false }
        guard !told, now.timeIntervalSince(since) >= 3 else { return false }
        told = true
        return true
    }

    /// Whether any app is using the speakers or headphones.
    static var isPlaying: Bool {
        var device = AudioObjectID(kAudioObjectUnknown), running: UInt32 = 0, size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }
}

/// Finds macOS's island on a screen where it isn't around the camera. There it's a menu bar item, to the left of all icons, and
/// macOS doesn't say where. An app can see its own icons though, so an invisible one is put beside the island.
@MainActor
final class IslandMarker {
    /// The space macOS leaves between the island and the icon next to it.
    nonisolated private static let gap: CGFloat = 7.5
    nonisolated private static let width: CGFloat = 108
    private static let name = "island"
    private var item: NSStatusItem?
    /// From the marker's left edge to the middle of the island, once a card has shown where that is.
    private var learned: CGFloat?
    private var looked = false

    /// macOS makes the card smaller here than the island around the camera.
    static func cardHeight(_ height: CGFloat) -> CGFloat { height * 0.62 }
    static func cardWidth(_ asking: Bool) -> CGFloat { asking ? 276 : 208 }

    /// Where the island is, across the full height of the menu bar.
    func island() -> NSRect? {
        if item == nil { add() }
        // Icons that don't fit in the menu bar are moved off the screen.
        guard let frame = item?.button?.window?.frame, NSScreen.screens.contains(where: { $0.frame.contains(frame) }) else { return nil }
        return Self.island(marker: frame, learned: learned)
    }

    nonisolated static func island(marker: NSRect, learned: CGFloat?) -> NSRect {
        let middle = marker.minX + (learned ?? -gap - width / 2)
        return NSRect(x: middle - width / 2, y: marker.minY, width: width, height: marker.height)
    }

    /// The card hangs from the middle of the island. An icon that was added later may have moved it away from the marker.
    func learn() {
        guard !looked, let frame = item?.button?.window?.frame, let card = Self.card() else { return }
        (learned, looked) = (card.midX - frame.minX, true)
    }

    /// A replaced island is beside the icons again. If it wasn't before, the marker has to go there too.
    func closed(replaced: Bool) {
        looked = false
        if replaced, let learned, Self.isElsewhere(learned) { remove() }
    }

    nonisolated static func isElsewhere(_ learned: CGFloat) -> Bool { abs(learned + gap + width / 2) > 8 }

    func remove() {
        guard let item else { return }
        NSStatusBar.system.removeStatusItem(item)
        (self.item, learned, looked) = (nil, nil, false)
    }

    private func add() {
        // New icons go to the far left, unless macOS remembers another place for them.
        UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(Self.name)")
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.autosaveName = Self.name
        item.button?.setAccessibilityElement(false)
        self.item = item
    }

    static func menuBarShows() -> Bool { window(of: "Window Server", at: .mainMenuWindow) != nil }

    private static func card() -> CGRect? { window(of: "MenuBarAgent", at: .popUpMenuWindow) }

    private static func window(of owner: String, at level: CGWindowLevelKey) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first {
            $0[kCGWindowOwnerName as String] as? String == owner && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(level))
        }.flatMap { $0[kCGWindowBounds as String] as? NSDictionary }.flatMap { CGRect(dictionaryRepresentation: $0) }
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
