import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct AgentWidgets: WidgetBundle {
    var body: some Widget { AgentLiveActivity() }
}

struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivity.self) { context in
            details(context.state).padding(18)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { IslandLeading(state: state, expanded: false, size: 12 * IslandDetails.scale) }
                DynamicIslandExpandedRegion(.trailing) { IslandTrailing(state: state, expanded: false, size: 12 * IslandDetails.scale) }
                DynamicIslandExpandedRegion(.bottom) {
                    opened(state).padding(.top, 10).frame(width: (IslandDetails.width - 2 * IslandDetails.margin) * IslandDetails.scale)
                }
            } compactLeading: {
                // At least as wide as the open island, so opening it never covers menu bar icons.
                IslandLeading(state: state, expanded: false).frame(minWidth: state.reserve ? 84 : 58, alignment: .leading)
            } compactTrailing: {
                IslandTrailing(state: state, expanded: false).frame(minWidth: state.reserve ? 84 : 58, alignment: .trailing)
            } minimal: {
                Image(systemName: state.waiting > 0 ? "hand.raised.fill" : state.failed > 0 ? "exclamationmark.triangle.fill" : "terminal.fill").foregroundStyle(state.status.color)
            }
            // The island's corners are very round, so content has to stay well clear of them.
            .contentMargins(.horizontal, IslandDetails.margin * IslandDetails.scale, for: .expanded)
            .contentMargins(.bottom, 22, for: .expanded)
            .widgetURL(AppLink.show.url)
        }
    }

    /// What the open island shows below the camera.
    private func opened(_ state: AgentActivity.ContentState) -> some View {
        let scale = IslandDetails.scale
        return VStack(alignment: .leading, spacing: 14 * scale) {
            if let request = state.request {
                RequestView(request: request, scale: scale) {
                    Button(intent: DecisionIntent(requestID: request.id, allow: false)) { PillLabel(title: "Deny", scale: scale) }
                    if request.canAllowHere {
                        Button(intent: DecisionIntent(requestID: request.id, allow: true)) { PillLabel(title: "Allow Once", prominent: true, scale: scale) }
                    } else {
                        Link(destination: AppLink.show.url) { PillLabel(title: "Review…", prominent: true, scale: scale) }
                    }
                }
            }
            ForEach(state.sessions.prefix(state.request == nil ? 4 : 1)) { row in
                Link(destination: AppLink.open(session: row.id).url) { IslandRow(row: row, large: state.solo != nil) }
            }
            if state.request == nil, state.more(than: state.sessions.count) > 0 {
                Link(destination: AppLink.show.url) { MoreLabel(count: state.more(than: state.sessions.count), scale: scale) }
            }
            if state.canClear { Link(destination: AppLink.clear.url) { PillLabel(title: "Clear Finished", scale: scale) } }
        }
    }

    private func details(_ state: AgentActivity.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let request = state.request {
                RequestView(request: request) {
                    Button(intent: DecisionIntent(requestID: request.id, allow: false)) { PillLabel(title: "Deny") }
                    if request.canAllowHere {
                        Button(intent: DecisionIntent(requestID: request.id, allow: true)) {
                            PillLabel(title: "Allow Once", prominent: true)
                        }
                    } else {
                        Link(destination: AppLink.show.url) { PillLabel(title: "Review…", prominent: true) }
                    }
                }
            }
            if let row = state.solo {
                Link(destination: AppLink.open(session: row.id).url) { SoloView(row: row) }
            } else {
                ForEach(state.sessions.prefix(state.request == nil ? 4 : 1)) { row in
                    Link(destination: AppLink.open(session: row.id).url) { SessionRow(row: row) }
                }
            }
            if state.canClear { Link(destination: AppLink.clear.url) { PillLabel(title: "Clear Finished") } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
