import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct AgentWidgets: WidgetBundle {
    var body: some Widget { AgentLiveActivity() }
}

struct AgentLiveActivity: Widget {
    private static let show = URL(string: "agentwatch://show")!

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivity.self) { context in
            details(context.state).padding(18)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { IslandLeading(state: state, expanded: false, size: 12 * IslandDetails.scale) }
                DynamicIslandExpandedRegion(.trailing) { IslandTrailing(state: state, expanded: false, size: 12 * IslandDetails.scale) }
                DynamicIslandExpandedRegion(.bottom) {
                    if state.small {
                        Color.clear.frame(width: 220, height: 0)
                    } else {
                        opened(state).padding(.top, 10).frame(width: (IslandDetails.width - 2 * IslandDetails.margin) * IslandDetails.scale)
                    }
                }
            } compactLeading: {
                // At least as wide as the open island, so opening it never covers menu bar icons.
                IslandLeading(state: state, expanded: false).frame(minWidth: state.reserve ? 84 : 58, alignment: .leading)
            } compactTrailing: {
                IslandTrailing(state: state, expanded: false).frame(minWidth: state.reserve ? 84 : 58, alignment: .trailing)
            } minimal: {
                Image(systemName: state.waiting > 0 ? "hand.raised.fill" : "terminal.fill").foregroundStyle(state.status.color)
            }
            // The island's corners are very round, so content has to stay well clear of them.
            .contentMargins(.horizontal, IslandDetails.margin * IslandDetails.scale, for: .expanded)
            .contentMargins(.bottom, state.small ? 0 : 22, for: .expanded)
            .widgetURL(Self.show)
        }
    }

    private static func open(_ row: AgentActivity.Row) -> URL {
        URL(string: "agentwatch://open")!.appending(queryItems: [.init(name: "session", value: row.id)])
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
                        Link(destination: Self.show) { PillLabel(title: "Review…", prominent: true, scale: scale) }
                    }
                }
            }
            ForEach(state.sessions.prefix(state.request == nil ? 4 : 1)) { row in
                Link(destination: Self.open(row)) { IslandRow(row: row, large: state.solo != nil) }
            }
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
                        Link(destination: Self.show) { PillLabel(title: "Review…", prominent: true) }
                    }
                }
            }
            if let row = state.solo {
                Link(destination: Self.open(row)) { SoloView(row: row) }
            } else {
                ForEach(state.sessions.prefix(state.request == nil ? 4 : 1)) { row in
                    Link(destination: Self.open(row)) { SessionRow(row: row) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
