import AppKit
import SwiftUI

/// Stands in for the Live Activity when it should stay open, or while macOS won't draw it,
/// such as when a menu bar hider is on.
@MainActor
final class FallbackIsland {
    var decide: (String, Bool) -> Void = { _, _ in }
    var review: () -> Void = {}
    var open: (String) -> Void = { _ in }
    var clearFinished: () -> Void = {}
    /// Called when the pinned island is clicked shut.
    var unpin: () -> Void = {}
    private var pinned = false
    /// Apple's island is on screen and nothing can be drawn over it, so hang a card below it instead.
    private var detached = false
    /// The microphone or camera dot is showing. It covers whatever is around the camera, so stay out of its way.
    var indicator = false { didSet { if indicator != oldValue { layout() } } }
    /// The front app's menus need the space around the camera, so be just a ring there.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            stopWatching()
            (hovering, left) = (false, true)
            layout()
        }
    }
    /// The pointer has been elsewhere since the ring was last closed with a click.
    private var left = true
    private let model = IslandModel()
    private var panel: NSPanel?
    private var state: AgentActivity.ContentState?
    private var hovering = false
    private var collapsedRequest: String?
    private var observer: NSObjectProtocol?
    private var shrink: Task<Void, Never>?
    /// Where the pointer is. A test can put it anywhere.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private var watch: Timer?
    private var looks = 0
    /// Out of sight, because the menus behind the island are being used.
    private(set) var yielding = false
    /// Where the card and its buttons are, or will be once it stops yielding.
    private var place: String?
    private var clicks = ClickGuard()

    /// Clear space around the shape, so the opening spring can overshoot without being cut off.
    static let margin: CGFloat = 14
    /// Measured from the system's own island, so that the two match when side by side.
    static let height: CGFloat = 34
    private static let top: CGFloat = 6
    /// The camera's black area is 58 by 30.5 points, and the ring goes around that.
    static let ringHeight: CGFloat = 36
    private static let ringTop: CGFloat = 5.75
    /// How far right of the camera's middle the island starts while the dot is showing.
    /// It can hold a microphone icon as well, and then reaches 77 points. macOS leaves 9 between its own islands.
    private static let aside: CGFloat = 87

    init() {
        model.toggle = { [weak self] in
            guard let self else { return }
            collapsedRequest = model.expanded ? state?.request?.id : nil
            hovering = !model.expanded
            left = hovering
            if pinned { unpin() } else { layout() }
        }
        model.hover = { [weak self] inside in
            guard let self else { return }
            // The camera's own black area lies over the ring and takes its mouse events, so look() does this there.
            guard !compact, inside != hovering else { return }
            hovering = inside
            layout()
        }
        model.decide = { [weak self] id, allow in
            guard let self, clicks.accepts() else { return }
            decide(id, allow)
        }
        model.open = { [weak self] in self?.open($0) }
        model.review = { [weak self] in self?.review() }
        model.clearFinished = { [weak self] in self?.clearFinished() }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
    }

    /// Pass nil to hide it.
    func show(_ new: AgentActivity.ContentState?, pinned: Bool = false, detached: Bool = false) {
        guard new != state || pinned != self.pinned || detached != self.detached else { return }
        (state, self.pinned, self.detached) = (new, pinned, detached)
        layout()
    }

    private func hide() {
        shrink?.cancel()
        stopWatching()
        place = nil
        clicks.moved(to: nil)
        hovering = false
        model.expanded = false
        panel?.orderOut(nil)
    }

    private func layout() {
        let notched = NSScreen.screens.first { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }
        guard let state, let screen = notched ?? NSScreen.screens.first else { return hide() }
        let asking = state.request != nil && state.request?.id != collapsedRequest
        // Without a camera cutout there is nothing to wrap around, so only questions show, under the menu bar.
        guard notched != nil || asking else { return hide() }
        let expanded = asking || hovering || pinned
        var gap: CGFloat = 0, middle = screen.frame.midX
        if let left = notched?.auxiliaryTopLeftArea, let right = notched?.auxiliaryTopRightArea {
            gap = right.minX - left.maxX
            middle = (left.maxX + right.minX) / 2
        }
        // Beside the dot when small, below the menu bar when it has to stay open.
        let blocked = (indicator || compact) && notched != nil && !self.detached
        let detached = self.detached || blocked && (asking || pinned)
        // Beside the dot there would be menus too, so then the menu bar icon has to do.
        if blocked, indicator, compact, !detached { return hide() }
        let beside = blocked && !detached && indicator
        let ring = blocked && !detached && compact && !expanded
        if beside { gap = 0 }
        // Measured apart from the window: letting the window follow its content can loop AppKit's layout.
        let probe = IslandModel()
        (probe.state, probe.expanded, probe.gap, probe.detached, probe.ring) = (state, expanded, gap, detached, ring)
        let fit = NSHostingController(rootView: IslandShape(model: probe)).sizeThatFits(in: CGSize(width: 360, height: 700))
        let size = CGSize(width: fit.width + Self.margin * 2, height: fit.height + Self.margin)
        let top = notched == nil || detached ? screen.visibleFrame.maxY - 6 : screen.frame.maxY - (ring ? Self.ringTop : Self.top)
        func frame(_ s: CGSize) -> NSRect {
            NSRect(x: beside ? middle + Self.aside - Self.margin : (middle - s.width / 2).rounded(), y: top - s.height, width: s.width, height: s.height)
        }

        let panel = panel ?? makePanel()
        let opening = !panel.isVisible
        self.panel = panel
        if detached || notched == nil { stopWatching() } else { startWatching() }
        shrink?.cancel()
        model.gap = gap
        model.detached = detached
        model.beside = beside
        // Give the animation room first, then fit the window to the result.
        let room = opening ? size : CGSize(width: max(size.width, panel.frame.width), height: max(size.height, panel.frame.height))
        panel.setFrame(frame(room), display: true)
        if !yielding { panel.orderFrontRegardless() }
        let still = opening || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(still ? nil : .spring(duration: 0.4, bounce: 0.2)) {
            model.state = state
            model.expanded = expanded
            model.ring = ring
        }
        place = "\(state.request?.id ?? "") \(expanded) \(frame(size).midX) \(top)"
        if !yielding { clicks.moved(to: place) }
        guard room != size else { return }
        shrink = Task { [weak panel] in
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { panel?.setFrame(frame(size), display: true) }
        }
    }

    /// An app's menus carry on past the camera, behind the island. Only the Accessibility permission would tell where they
    /// end, so go by the pointer instead: while it's up there among the menus, the island is out of the way.
    private func startWatching() {
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    private func stopWatching() {
        watch?.invalidate()
        (watch, looks, yielding) = (nil, 0, false)
        panel?.alphaValue = 1
    }

    private func look() {
        guard let panel, let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) else { return }
        let point = pointer(), island = panel.frame.insetBy(dx: Self.margin, dy: 0)
        let bar = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
        if compact { return lookAtRing(point, island) }
        // To the right there may be a few more menus, and then the menu bar icons.
        let among = point.y > screen.frame.maxY - bar && point.y <= screen.frame.maxY
            && point.x >= screen.frame.minX && point.x < island.maxX + 100
        if yielding {
            looks = among || Self.menuIsOpen(below: bar) ? 0 : looks + 1
            if looks >= 3 { yield(false) }
        } else {
            // Twice in a row, so that crossing the menu bar on the way to the island doesn't count.
            looks = among && !(island.minX...island.maxX).contains(point.x) ? looks + 1 : 0
            if looks >= 2 { yield(true) }
        }
    }

    /// Opens the ring when the pointer rests on it, and closes it again once the pointer has left the open island.
    private func lookAtRing(_ point: NSPoint, _ island: NSRect) {
        let shape = NSRect(x: island.minX, y: island.minY + Self.margin, width: island.width, height: island.height)
        let inside = shape.contains(point)
        if !inside { left = true }
        // Not at once: the pointer also crosses the ring on its way from one menu to the next.
        looks = inside != hovering && (left || !inside) ? looks + 1 : 0
        guard looks >= (inside ? 4 : 3) else { return }
        (hovering, looks) = (inside, 0)
        layout()
    }

    private func yield(_ away: Bool) {
        guard let panel else { return }
        (yielding, looks) = (away, 0)
        clicks.moved(to: away ? nil : place)
        if !away { panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = away ? 0 : 1
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.yielding { self.panel?.orderOut(nil) }
            }
        }
    }

    /// Another app has a menu pulled down from the menu bar.
    private static func menuIsOpen(below bar: CGFloat) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)),
                  window[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat], let y = bounds["Y"] else { return false }
            return abs(y - bar) < 12
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = FirstClickHost(rootView: IslandStage(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        return panel
    }
}

/// Buttons react to the first click, although the panel never becomes active.
private final class FirstClickHost: NSHostingView<IslandStage> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor @Observable
final class IslandModel {
    var state: AgentActivity.ContentState?
    var expanded = false
    var gap: CGFloat = 0
    var detached = false
    var beside = false
    var ring = false
    @ObservationIgnored var toggle: () -> Void = {}
    @ObservationIgnored var hover: (Bool) -> Void = { _ in }
    @ObservationIgnored var decide: (String, Bool) -> Void = { _, _ in }
    @ObservationIgnored var review: () -> Void = {}
    @ObservationIgnored var open: (String) -> Void = { _ in }
    @ObservationIgnored var clearFinished: () -> Void = {}
}

private struct IslandStage: View {
    let model: IslandModel
    var body: some View {
        IslandShape(model: model)
            .padding(.leading, model.beside ? FallbackIsland.margin : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.beside ? .topLeading : .top)
    }
}

struct IslandShape: View {
    let model: IslandModel

    /// While the microphone or camera is in use, macOS widens its black area around the camera to about 128 points
    /// and draws it over everything, so nothing may go there.
    private var clear: CGFloat { model.gap > 0 ? max(model.gap, 132) : 0 }

    private func closedWidth(_ state: AgentActivity.ContentState) -> CGFloat {
        let hours = state.waiting == 0 && (state.workingSince?.timeIntervalSinceNow ?? 0) < -3500
        if model.ring { return model.gap + 4.5 }
        if clear > 0 { return clear + (hours ? 146 : 110) + CGFloat(max(0, state.kinds - 1)) * 44 }
        // Nothing to wrap around: just the icon, the count and the time, close together.
        let trailing: CGFloat = state.waiting > 1 ? 32 : state.waiting == 1 || state.working == 0 ? 18 : hours ? 56 : 38
        return 26 + 18 + (state.total > 1 ? 20 : 0) + CGFloat(max(0, state.kinds - 1)) * 26 + 12 + trailing
    }

    var body: some View {
        if let state = model.state {
            let expanded = model.expanded
            let shape = RoundedRectangle(cornerRadius: model.detached ? 24 : expanded ? 30 : model.ring ? FallbackIsland.ringHeight / 2 : FallbackIsland.height / 2, style: .continuous)
            VStack(spacing: 0) {
                if !model.detached { Button(action: model.toggle) {
                    if model.ring {
                        Color.clear.frame(height: FallbackIsland.ringHeight).contentShape(.rect)
                            .accessibilityLabel(state.headline)
                    } else { HStack(spacing: 0) {
                        IslandLeading(state: state, expanded: expanded).frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: clear)
                        IslandTrailing(state: state, expanded: expanded).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .minimumScaleFactor(0.8)
                    .frame(height: FallbackIsland.height).contentShape(.rect) }
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Collapses" : "Expands") }
                if expanded {
                    details(state).padding(.top, model.detached ? 16 : 8).padding(.bottom, model.detached ? 16 : 20)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                }
            }
            .padding(.horizontal, expanded ? 20 : model.ring ? 0 : 13)
            .frame(width: expanded ? 284 : closedWidth(state))
            .fixedSize(horizontal: false, vertical: true)
            .background(.black, in: shape)
            .clipShape(shape)
            .overlay { if model.ring { shape.strokeBorder(state.status.color, lineWidth: 2.25) } }
            .contentShape(shape)
            // Without the header row, a click anywhere outside the buttons closes the card.
            .onTapGesture { if model.detached { model.toggle() } }
            .accessibilityAction(named: "Close") { if model.expanded { model.toggle() } }
            .environment(\.colorScheme, .dark)
            .onHover(perform: model.hover)
        }
    }

    private func details(_ state: AgentActivity.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let request = state.request {
                RequestView(request: request) {
                    Button { model.decide(request.id, false) } label: { PillLabel(title: "Deny") }
                    if request.canAllowHere {
                        Button { model.decide(request.id, true) } label: { PillLabel(title: "Allow Once", prominent: true) }
                    } else {
                        Button { model.review() } label: { PillLabel(title: "Review…", prominent: true) }
                    }
                }
            }
            if let row = state.solo {
                Button { model.open(row.id) } label: { SoloView(row: row).contentShape(.rect) }.buttonStyle(PressStyle())
            } else {
                ForEach(state.sessions.prefix(state.request == nil ? 4 : 2)) { row in
                    Button { model.open(row.id) } label: { SessionRow(row: row).contentShape(.rect) }.buttonStyle(PressStyle())
                }
            }
            if state.request == nil, state.more(than: state.sessions.count) > 0 {
                Button { model.review() } label: { MoreLabel(count: state.more(than: state.sessions.count)) }.buttonStyle(PressStyle())
            }
            if state.canClear { Button(action: model.clearFinished) { PillLabel(title: "Clear Finished") }.buttonStyle(PressStyle()) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
