import Foundation

/// Turns a tool call into text a person can judge.
struct ToolSummary {
    var title: String      // "Run a command"
    var short: String      // for status rows
    var symbol: String
    var full: String       // everything being approved
    var canAllowInline: Bool
    /// What the island shows: everything if it can be allowed there, otherwise the gist.
    var preview: String

    static let inlineLimit = 140

    init(tool: String, input: [String: Any]) {
        func text(_ key: String) -> String? { input[key] as? String }
        let everything = Self.visible(Self.pretty(input))
        switch tool {
        case "Bash":
            let command = text("command") ?? ""
            full = Self.visible(command)
            title = "Run a command"
            // The agent's own description is fine for a status row, never for an approval.
            short = text("description") ?? "Running \(command.split(separator: " ").first.map(String.init) ?? "a command")"
            // Only what fits in the island, and nothing hidden, may be approved there.
            let background = input["dangerouslyDisableSandbox"] as? Bool == true
            canAllowInline = !command.isEmpty && !background && full == command
                && command.count <= Self.inlineLimit && !command.contains("\n")
            if background { title = "Run a command outside the sandbox" }
        case "Read", "Edit", "Write", "NotebookEdit":
            let path = text("file_path") ?? text("notebook_path") ?? ""
            let verb = tool == "Read" ? "Read" : tool == "Write" ? "Write" : "Edit"
            title = "\(verb) a file"
            short = "\(verb) \((path as NSString).lastPathComponent)"
            full = tool == "Read" ? Self.visible(path) : everything
            canAllowInline = tool == "Read" && !path.isEmpty && full == path && path.count <= Self.inlineLimit
        default:
            title = "Use \(tool)"
            short = tool.hasPrefix("mcp__") ? (tool.components(separatedBy: "__").last ?? tool) : tool
            full = everything
            canAllowInline = false
        }
        short = Self.visible(short)
        symbol = Self.symbol(tool)
        let path = text("file_path") ?? text("notebook_path")
        preview = canAllowInline ? full : path.map { Self.visible(($0 as NSString).abbreviatingWithTildeInPath) } ?? full
    }

    private static func symbol(_ tool: String) -> String {
        switch tool {
        case "Bash", "Monitor": "terminal.fill"
        case "Read": "doc.text.fill"
        case "Edit", "Write", "NotebookEdit": "pencil"
        case "Grep", "Glob", "WebSearch": "magnifyingglass"
        case "WebFetch": "globe"
        case "Agent", "Task": "person.2.fill"
        default: tool.hasPrefix("mcp__") ? "puzzlepiece.extension.fill" : "wrench.adjustable.fill"
        }
    }

    private static func pretty(_ input: [String: Any]) -> String {
        input.keys.sorted().map { key in
            if let s = input[key] as? String { return "\(key):\n\(s)" }
            let data = try? JSONSerialization.data(withJSONObject: input[key]!, options: [.prettyPrinted, .fragmentsAllowed, .sortedKeys])
            return "\(key):\n\(data.map { String(decoding: $0, as: UTF8.self) } ?? "?")"
        }.joined(separator: "\n\n")
    }

    /// Spells out invisible and direction-changing characters, which could make text look different from what runs.
    static func visible(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            // Fillers such as U+3164 count as letters but draw nothing, and U+2800 is a blank symbol.
            if scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}" {
                out += spelled(scalar)
                continue
            }
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t",
                 .spaceSeparator where scalar != " ",
                 .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out += spelled(scalar)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func spelled(_ scalar: Unicode.Scalar) -> String {
        "<U+" + String(scalar.value, radix: 16, uppercase: true) + ">"
    }
}
