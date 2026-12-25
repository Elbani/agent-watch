import ActivityKit
import Foundation
import os

/// Keeps one Live Activity in step with the store. It appears when an agent starts working
/// and goes away shortly after the last one finishes.
@MainActor
final class ActivityController {
    private let log = Logger(subsystem: "local.agentwatch", category: "activity")
    private var activity: Activity<AgentActivity>?
    private var last: AgentActivity.ContentState?
    private var chain: Task<Void, Never>?
    private var closing = false
    /// How long the island stays once every agent is done.
    private static let linger: TimeInterval = 20
    /// When it should go away. Nil while an agent is active or nothing is showing.
    private(set) var expires: Date?
    private(set) var problem: String?
    /// What should be on screen now, whoever draws it.
    private(set) var current: AgentActivity.ContentState?

    func endLeftovers() {
        let old = Activity<AgentActivity>.activities
        chain = Task { for a in old { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    func sync(_ store: SessionStore, alert: Bool, reserve: Bool) {
        guard !closing else { return }
        let active = store.sessions.contains { $0.status != .done }
        expires = active ? nil : store.sessions.map(\.updated).max()?.addingTimeInterval(Self.linger)
        guard active || expires.map({ $0 > Date() }) == true else {
            (current, expires) = (nil, nil)
            return end()
        }
        var state = Self.state(store)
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
        do {
            activity = try Activity.request(attributes: AgentActivity(), content: ActivityContent(state: state, staleDate: nil))
            last = state
            problem = nil
            log.notice("Live Activity started")
        } catch {
            problem = "Couldn't start the Live Activity: \(error.localizedDescription)"
            log.error("Live Activity failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Takes the island down before the app quits. Otherwise it would stay on screen, still counting.
    func close() async {
        closing = true
        end()
        await chain?.value
    }

    private func end() {
        guard let activity else { return }
        self.activity = nil
        last = nil
        let previous = chain
        chain = Task {
            await previous?.value
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func state(_ store: SessionStore) -> AgentActivity.ContentState {
        let rank: [AgentActivity.Status: Int] = [.waiting: 0, .question: 1, .working: 2, .done: 3]
        let rows = store.sessions.sorted { (rank[$0.status]!, $0.since, $0.id) < (rank[$1.status]!, $1.since, $1.id) }
            .map(\.row)
        let first = store.requests.first
        let app = rows.first { $0.id == first?.sessionID }?.app
        return .init(
            sessions: Array(rows.filter { $0.id != first?.sessionID }.prefix(4)),
            total: rows.count,
            waiting: rows.filter { $0.status == .waiting || $0.status == .question }.count,
            working: rows.filter { $0.status == .working }.count,
            request: first.map {
                .init(id: $0.id, project: String($0.project.prefix(40)), title: String($0.summary.title.prefix(80)), symbol: $0.summary.symbol, app: app,
                      text: String($0.summary.preview.prefix(ToolSummary.inlineLimit)), canAllowHere: $0.summary.canAllowInline)
            })
    }
}
