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
            if let app = row.app, let icon = AppIcon.image(app) {
                Image(nsImage: icon).resizable().interpolation(.high).scaleEffect(1.16).frame(width: 44, height: 44)
            } else {
                StatusTile(symbol: row.symbol, status: row.status, size: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: row.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(row.status.color)
                    Text(row.detail).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Runs while the agent works, then stays at how long it took.
struct Clock: View {
    let row: AgentActivity.Row
    var size: CGFloat = 12
    var body: some View {
        if row.status == .working {
            Elapsed(since: row.since, size: size)
        } else if let until = row.until, until.timeIntervalSince(row.since) >= 1 {
            let took = Duration.seconds(max(0, until.timeIntervalSince(row.since).rounded()))
            Text(took.formatted(.time(pattern: took >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond)))
                .font(.system(size: size, weight: .medium).monospacedDigit()).lineLimit(1)
        }
    }
}

/// Counts up by itself. Timer text claims all the width it can get, so hidden digits set the size.
struct Elapsed: View {
    let since: Date
    var size: CGFloat = 12
    var body: some View {
        Text(since.timeIntervalSinceNow < -3500 ? "00:00:00" : "00:00").hidden()
            .overlay(alignment: .trailing) {
                Text(since, style: .timer).multilineTextAlignment(.trailing).minimumScaleFactor(0.6)
            }
            .font(.system(size: size, weight: .medium).monospacedDigit()).lineLimit(1)
    }
}

struct RequestView<Buttons: View>: View {
    let request: AgentActivity.Request
    var scale: CGFloat = 1
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            HStack(spacing: 10 * scale) {
                StatusTile(symbol: request.symbol, status: .waiting, app: request.app, size: 36 * scale)
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.project).font(.system(size: 14 * scale, weight: .semibold))
                    Text("Wants to " + request.title.prefix(1).lowercased() + request.title.dropFirst())
                        .font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            CodeBox(text: request.text, lines: request.canAllowHere ? nil : 2, scale: scale)
            HStack(spacing: 8 * scale) { buttons }.buttonStyle(PressStyle())
        }
    }
}

struct CodeBox: View {
    let text: String
    var lines: Int?
    var scale: CGFloat = 1
    var body: some View {
        Text(text)
            .font(.system(size: 12 * scale, design: .monospaced)).lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10 * scale).padding(.vertical, 8 * scale)
            .background(.primary.opacity(0.1), in: .rect(cornerRadius: 9 * scale, style: .continuous))
    }
}

struct PillLabel: View {
    let title: String
    var prominent = false
    var scale: CGFloat = 1
    var body: some View {
        Text(title)
            .font(.system(size: 13 * scale, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 30 * scale)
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
    var size: CGFloat = 12
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "terminal.fill").foregroundStyle(state.status.color)
            if expanded { Text(state.solo == nil ? "Agents" : "Agent").foregroundStyle(.secondary) } else if state.kinds > 1 {
                if state.total > state.ended { Text("\(state.total - state.ended)") }
                if state.failed > 0 { HStack(spacing: 2) { Image(systemName: "exclamationmark"); Text("\(state.failed)") }.foregroundStyle(.red) }
                if state.finished > 0 { HStack(spacing: 2) { Image(systemName: "checkmark"); Text("\(state.finished)") }.foregroundStyle(.green) }
            } else if state.total > 1 { Text("\(state.total)") }
        }
        .font(.system(size: size, weight: .semibold)).lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([state.count, state.finished > 0 ? "\(state.finished) finished" : nil, state.failed > 0 ? "\(state.failed) stopped by an error" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

struct IslandTrailing: View {
    let state: AgentActivity.ContentState
    let expanded: Bool
    var size: CGFloat = 12
    var body: some View {
        Group {
            if expanded, state.waiting == 0, let row = state.solo {
                Clock(row: row, size: size).foregroundStyle(row.status.color)
            } else if expanded {
                Text(state.headline).foregroundStyle(state.waiting > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            } else if state.waiting > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "hand.raised.fill")
                    if state.waiting > 1 { Text("\(state.waiting)") }
                }
                .foregroundStyle(.orange)
            } else if let since = state.workingSince {
                Elapsed(since: since, size: size).foregroundStyle(.blue)
            } else if state.failed > 0 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
        .font(.system(size: size, weight: .semibold)).lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.headline)
    }
}

/// Measures of macOS's open island. It draws its content at four fifths of the size, so everything in there is made larger.
enum IslandDetails {
    static let scale: CGFloat = 1.25
    /// On screen. macOS allows 326 at most.
    static let width: CGFloat = 326
    static let margin: CGFloat = 22

    @MainActor static func height(_ state: AgentActivity.ContentState) -> CGFloat {
        let button: CGFloat = state.canClear ? 44 : 0
        if state.solo != nil { return 118 + button }
        let rows = min(state.sessions.count, state.request == nil ? 4 : 1)
        let more: CGFloat = state.request == nil && state.more(than: rows) > 0 ? 28 : 0
        return 60 + CGFloat(rows) * 52 + (state.request.map(height) ?? 0) + more + button
    }

    /// A command can take several lines.
    @MainActor static func height(_ request: AgentActivity.Request) -> CGFloat {
        let view = RequestView(request: request, scale: scale) { PillLabel(title: "Deny", scale: scale) }.frame(width: (width - 2 * margin) * scale)
        return (NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1000, height: 5000)).height + 14 * scale) / scale
    }
}

/// Stands for the sessions there's no room for.
struct MoreLabel: View {
    let count: Int
    var scale: CGFloat = 1
    var body: some View {
        Text("\(count) more…").font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).contentShape(.rect)
    }
}

/// An agent in macOS's open island.
struct IslandRow: View {
    let row: AgentActivity.Row
    var large = false

    var body: some View {
        let scale = IslandDetails.scale, side = (large ? 50 : 38) * scale
        HStack(spacing: (large ? 13 : 11) * scale) {
            if let app = row.app, let image = AppIcon.image(app) {
                // Icons come with clear space around them.
                Image(nsImage: image).resizable().interpolation(.high).scaleEffect(1.16).frame(width: side, height: side)
            } else {
                StatusTile(symbol: row.symbol, status: row.status, size: side)
            }
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(row.name).font(.system(size: (large ? 17 : 14) * scale, weight: .semibold))
                HStack(spacing: 5 * scale) {
                    Image(systemName: row.symbol).font(.system(size: (large ? 11 : 10) * scale, weight: .semibold)).foregroundStyle(row.status.color)
                    Text(row.detail).foregroundStyle(.secondary)
                }
                .font(.system(size: (large ? 13 : 12) * scale))
            }
            .lineLimit(1)
            Spacer(minLength: 8 * scale)
            if large {
                Image(systemName: "arrow.up.forward").font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 32 * scale, height: 32 * scale).background(.white.opacity(0.13), in: .circle)
            } else {
                Clock(row: row, size: 12 * scale).foregroundStyle(row.status == .working ? AnyShapeStyle(.secondary) : AnyShapeStyle(row.status.color))
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
