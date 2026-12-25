import AppKit
import SwiftUI

/// Stands in for the Live Activity when it should stay open, or while macOS won't draw it,
/// such as when a menu bar hider is on.
@MainActor
final class FallbackIsland {
    var decide: (String, Bool) -> Void = { _, _ in }
    var review: () -> Void = {}
    var open: (String) -> Void = { _ in }
    /// Called when the pinned island is clicked shut.
    var unpin: () -> Void = {}
    private var pinned = false
    /// Apple's island is on screen and nothing can be drawn over it, so hang a card below it instead.
    private var detached = false
    private let model = IslandModel()
    private var panel: NSPanel?
    private var state: AgentActivity.ContentState?
    private var hovering = false
    private var collapsedRequest: String?
    private var observer: NSObjectProtocol?
    private var shrink: Task<Void, Never>?

    /// Clear space around the shape, so the opening spring can overshoot without being cut off.
    static let margin: CGFloat = 14

    init() {
        model.toggle = { [weak self] in
            guard let self else { return }
            collapsedRequest = model.expanded ? state?.request?.id : nil
            hovering = !model.expanded
            if pinned { unpin() } else { layout() }
        }
        model.hover = { [weak self] inside in
            guard let self, inside != hovering else { return }
            hovering = inside
            layout()
        }
        model.decide = { [weak self] id, allow in self?.decide(id, allow) }
        model.open = { [weak self] in self?.open($0) }
        model.review = { [weak self] in self?.review() }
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
        // Measured apart from the window: letting the window follow its content can loop AppKit's layout.
        let probe = IslandModel()
        (probe.state, probe.expanded, probe.gap, probe.detached) = (state, expanded, gap, detached)
        let fit = NSHostingController(rootView: IslandShape(model: probe)).sizeThatFits(in: CGSize(width: 360, height: 700))
        let size = CGSize(width: fit.width + Self.margin * 2, height: fit.height + Self.margin)
        let top = notched == nil || detached ? screen.visibleFrame.maxY - 6 : screen.frame.maxY - 6
        func frame(_ s: CGSize) -> NSRect {
            NSRect(x: (middle - s.width / 2).rounded(), y: top - s.height, width: s.width, height: s.height)
        }

        let panel = panel ?? makePanel()
        let opening = !panel.isVisible
        self.panel = panel
        shrink?.cancel()
        model.gap = gap
        model.detached = detached
        // Give the animation room first, then fit the window to the result.
        let room = opening ? size : CGSize(width: max(size.width, panel.frame.width), height: max(size.height, panel.frame.height))
        panel.setFrame(frame(room), display: true)
        panel.orderFrontRegardless()
        let still = opening || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(still ? nil : .spring(duration: 0.4, bounce: 0.2)) {
            model.state = state
            model.expanded = expanded
        }
        guard room != size else { return }
        shrink = Task { [weak panel] in
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { panel?.setFrame(frame(size), display: true) }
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
    @ObservationIgnored var toggle: () -> Void = {}
    @ObservationIgnored var hover: (Bool) -> Void = { _ in }
    @ObservationIgnored var decide: (String, Bool) -> Void = { _, _ in }
    @ObservationIgnored var review: () -> Void = {}
    @ObservationIgnored var open: (String) -> Void = { _ in }
}

private struct IslandStage: View {
    let model: IslandModel
    var body: some View {
        IslandShape(model: model).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct IslandShape: View {
    let model: IslandModel

    /// While the microphone or camera is in use, macOS widens its black area around the camera to about 110 points
    /// and draws it over everything, so nothing may go there.
    private var clear: CGFloat { model.gap > 0 ? max(model.gap, 124) : 0 }

    private func closedWidth(_ state: AgentActivity.ContentState) -> CGFloat {
        guard clear > 0 else { return 126 }
        let hours = state.waiting == 0 && (state.workingSince?.timeIntervalSinceNow ?? 0) < -3500
        return clear + (hours ? 146 : 110)
    }

    var body: some View {
        if let state = model.state {
            let expanded = model.expanded
            let shape = RoundedRectangle(cornerRadius: model.detached ? 24 : expanded ? 30 : 17, style: .continuous)
            VStack(spacing: 0) {
                if !model.detached { Button(action: model.toggle) {
                    HStack(spacing: 0) {
                        IslandLeading(state: state, expanded: expanded).frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: clear)
                        IslandTrailing(state: state, expanded: expanded).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .minimumScaleFactor(0.8)
                    .frame(height: 34).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Collapses" : "Expands") }
                if expanded {
                    details(state).padding(.top, model.detached ? 16 : 8).padding(.bottom, model.detached ? 16 : 20)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                }
            }
            .padding(.horizontal, expanded ? 20 : 13)
            .frame(width: expanded ? 284 : closedWidth(state))
            .fixedSize(horizontal: false, vertical: true)
            .background(.black, in: shape)
            .clipShape(shape)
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
