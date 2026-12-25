import SwiftUI

// One look for the Live Activity, the stand-in island and the menu bar window.

/// The icon of the app an agent runs in, with its status as a badge. A colored tile if the app isn't known.
struct StatusTile: View {
    let symbol: String
    let status: AgentActivity.Status
    var app: String?
    var size: CGFloat = 30
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let app, let icon = AppIcon.image(app) {
                Image(nsImage: icon).resizable().interpolation(.high)
                    .frame(width: size * 1.16, height: size * 1.16)  // icons come with clear space around them
                    .frame(width: size, height: size)
                    .overlay(alignment: .bottomTrailing) { badge.offset(x: size * 0.13, y: size * 0.13) }
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(status.color.gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    private var badge: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.23, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size * 0.46, height: size * 0.46)
            .background(status.color, in: .circle)
            .padding(1.5)
            .background(colorScheme == .dark ? .black : .white, in: .circle)
    }
}

struct SessionRow: View {
    let row: AgentActivity.Row

    var body: some View {
        HStack(spacing: 10) {
            StatusTile(symbol: row.symbol, status: row.status, app: row.app)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.system(size: 13, weight: .semibold))
                Text(row.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Clock(row: row).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One agent on its own, big enough to fill the island.
struct SoloView: View {
    let row: AgentActivity.Row

    var body: some View {
        HStack(spacing: 12) {
            StatusTile(symbol: row.symbol, status: row.status, app: row.app, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(row.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Runs while the agent works, then stays at how long it took.
struct Clock: View {
    let row: AgentActivity.Row
    var body: some View {
        if row.status == .working {
            Elapsed(since: row.since)
        } else if let until = row.until {
            let took = Duration.seconds(max(0, until.timeIntervalSince(row.since).rounded()))
            Text(took.formatted(.time(pattern: took >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond)))
                .font(.system(size: 12, weight: .medium).monospacedDigit()).lineLimit(1)
        }
    }
}

/// Counts up by itself. Timer text claims all the width it can get, so hidden digits set the size.
struct Elapsed: View {
    let since: Date
    var body: some View {
        Text(since.timeIntervalSinceNow < -3500 ? "00:00:00" : "00:00").hidden()
            .overlay(alignment: .trailing) {
                Text(since, style: .timer).multilineTextAlignment(.trailing).minimumScaleFactor(0.6)
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit()).lineLimit(1)
    }
}

struct RequestView<Buttons: View>: View {
    let request: AgentActivity.Request
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                StatusTile(symbol: request.symbol, status: .waiting, app: request.app, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.project).font(.system(size: 14, weight: .semibold))
                    Text("Wants to " + request.title.prefix(1).lowercased() + request.title.dropFirst())
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            CodeBox(text: request.text, lines: request.canAllowHere ? nil : 2)
            HStack(spacing: 8) { buttons }.buttonStyle(PressStyle())
        }
    }
}

struct CodeBox: View {
    let text: String
    var lines: Int?
    var body: some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced)).lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(.primary.opacity(0.1), in: .rect(cornerRadius: 9, style: .continuous))
    }
}

struct PillLabel: View {
    let title: String
    var prominent = false
    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(prominent ? AnyShapeStyle(Color.blue) : AnyShapeStyle(.primary.opacity(0.16)), in: .capsule)
            .contentShape(.capsule)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// What sits left and right of the camera.
struct IslandLeading: View {
    let state: AgentActivity.ContentState
    let expanded: Bool
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "terminal.fill").foregroundStyle(state.status.color)
            if expanded { Text(state.solo == nil ? "Agents" : "Agent").foregroundStyle(.secondary) } else if state.total > 1 { Text("\(state.total)") }
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
        .accessibilityElement(children: .ignore).accessibilityLabel(state.count)
    }
}

struct IslandTrailing: View {
    let state: AgentActivity.ContentState
    let expanded: Bool
    var body: some View {
        Group {
            if expanded, state.waiting == 0, let row = state.solo {
                Clock(row: row).foregroundStyle(row.status.color)
            } else if expanded {
                Text(state.headline).foregroundStyle(state.waiting > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            } else if state.waiting > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "hand.raised.fill")
                    if state.waiting > 1 { Text("\(state.waiting)") }
                }
                .foregroundStyle(.orange)
            } else if let since = state.workingSince {
                Elapsed(since: since).foregroundStyle(.blue)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.waiting > 0 ? state.headline : state.status == .working ? "Working" : "Done")
    }
}
