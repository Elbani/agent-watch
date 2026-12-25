import ActivityKit
import AppKit
import Foundation
import os

/// Keeps one Live Activity in step with the store. It appears when an agent starts working
/// and goes away once you've seen that the last one finished.
@MainActor
final class ActivityController {
    private let log = Logger(subsystem: "local.agentwatch", category: "activity")
    private var activity: Activity<AgentActivity>?
    private var last: AgentActivity.ContentState?
    private var chain: Task<Void, Never>?
    private var closing = false
    private(set) var problem: String?
    /// Called when a problem turns up between two updates.
    var onProblem: () -> Void = {}
    private var tries = 0
    private var retry: Task<Void, Never>?
    private var foothold: NSPanel?
    private var renewal: Task<Void, Never>?
    /// What should be on screen now, whoever draws it.
    private(set) var current: AgentActivity.ContentState?

    func endLeftovers() {
        let old = Activity<AgentActivity>.activities
        chain = Task { for a in old { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    func sync(_ store: SessionStore, alert: Bool, reserve: Bool) {
        guard !closing else { return }
        let sessions = store.listed
        guard !sessions.isEmpty else {
            current = nil
            return end()
        }
        var state = Self.state(sessions.map(store.row), store.requests.first)
        state.reserve = reserve
        current = state
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            guard state != last || alert else { return }
            last = state
            let ask = alert ? state.request.map {
                AlertConfiguration(title: "\($0.project) needs you", body: "\($0.title)", sound: .default)
            } : nil
            let previous = chain
            // Updates are chained so that they arrive in order.
            chain = Task {
                await previous?.value
                await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: ask)
            }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            problem = "Live Activities are turned off for Agent Watch in System Settings."
            return
        }
        if retry == nil { start(state) }
    }

    private func start(_ state: AgentActivity.ContentState) {
        do {
            activity = try Activity.request(attributes: AgentActivity(), content: ActivityContent(state: state, staleDate: nil))
            last = state
            problem = nil
            log.notice("Live Activity started after \(self.tries) tries")
            letGo()
        } catch ActivityAuthorizationError.visibility where tries < 30 {
            // macOS only takes this from an app with something on screen, and notices a new window after a moment.
            tries += 1
            if foothold == nil { foothold = Self.makeFoothold() }
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.1))
                guard let self, !Task.isCancelled else { return }
                retry = nil
                guard !closing, activity == nil, let current else { return letGo() }
                start(current)
                if problem != nil { onProblem() }
            }
        } catch {
            problem = "Couldn't start the Live Activity: \(error.localizedDescription)"
            log.error("Live Activity failed: \(String(describing: error), privacy: .public)")
            foothold?.orderOut(nil)
            foothold = nil
        }
    }

    private func letGo() {
        retry?.cancel()
        renewal?.cancel()
        foothold?.orderOut(nil)
        (retry, renewal, foothold, tries) = (nil, nil, nil, 0)
    }

    /// A speck of black in the camera's black area, or in the corner of a screen without one.
    private static func makeFoothold() -> NSPanel {
        let screen = NSScreen.screens.first { $0.auxiliaryTopRightArea != nil } ?? NSScreen.screens.first
        let frame = screen?.frame ?? .zero
        let middle = screen.flatMap { s in s.auxiliaryTopLeftArea.flatMap { l in s.auxiliaryTopRightArea.map { (l.maxX + $0.minX) / 2 } } }
        let spot = middle.map { NSRect(x: $0 - 4, y: frame.maxY - 28, width: 8, height: 8) }
            ?? NSRect(x: frame.minX, y: frame.maxY - 1, width: 1, height: 1)
        let panel = NSPanel(contentRect: spot, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.orderFrontRegardless()
        return panel
    }

    /// Opens macOS's island for three seconds. An alert is the only way an app can do that, so send a silent one.
    func open() {
        guard let activity, let state = last, !closing else { return }
        renewal?.cancel()
        // Closing it takes a new Live Activity, which needs this.
        if foothold == nil { foothold = Self.makeFoothold() }
        let previous = chain
        let alert = AlertConfiguration(title: "\(state.count)", body: "\(state.headline)", sound: .named("Silence.caf"))
        chain = Task {
            await previous?.value
            await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: alert)
        }
    }

    /// macOS won't close its island before the three seconds are over. But it turns into a new one at once, so replace it.
    /// The new one has to come first, or the menu bar icons would move. If that fails, macOS closes the old one in time.
    func shut() {
        defer { letGo() }
        guard let old = activity, let state = last, !closing else { return }
        do {
            activity = try Activity.request(attributes: AgentActivity(), content: ActivityContent(state: state, staleDate: nil))
            let previous = chain
            chain = Task {
                await previous?.value
                await old.end(nil, dismissalPolicy: .immediate)
            }
        } catch {
            log.error("Couldn't close the island early: \(String(describing: error), privacy: .public)")
        }
    }

    /// Replaces the closed island with a new one, which macOS puts beside the menu bar icons.
    func renew() {
        // A request may be open right now.
        guard activity != nil, last?.request == nil, foothold == nil, !closing else { return }
        foothold = Self.makeFoothold()
        renewal = Task {
            try? await Task.sleep(for: .seconds(0.4))
            guard !Task.isCancelled else { return }
            // A request that has come in since is open now, and replacing the island would close it.
            if last?.request == nil { shut() } else { letGo() }
        }
    }

    /// Leaves the open island to macOS.
    func leave() { letGo() }

    /// Takes the island down before the app quits. Otherwise it would stay on screen, still counting.
    func close() async {
        closing = true
        end()
        await chain?.value
    }

    private func end() {
        letGo()
        guard let activity else { return }
        self.activity = nil
        last = nil
        let previous = chain
        chain = Task {
            await previous?.value
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func state(_ rows: [AgentActivity.Row], _ first: PermissionRequest?) -> AgentActivity.ContentState {
        let app = rows.first { $0.id == first?.sessionID }?.app
        return .init(
            sessions: SessionStore.pick(rows.filter { $0.id != first?.sessionID }),
            total: rows.count,
            waiting: rows.filter { $0.status == .waiting || $0.status == .question }.count,
            working: rows.filter { $0.status == .working }.count,
            workingSince: rows.filter { $0.status == .working }.map(\.since).min(),
            failed: rows.filter { $0.status == .failed }.count,
            request: first.map {
                .init(id: $0.id, project: String($0.project.prefix(40)), title: String($0.summary.title.prefix(80)), symbol: $0.summary.symbol, app: app,
                      text: String($0.summary.preview.prefix(ToolSummary.inlineLimit)), canAllowHere: $0.summary.canAllowInline)
            })
    }
}
