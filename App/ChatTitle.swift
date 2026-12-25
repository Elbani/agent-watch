import Foundation

/// The Claude app runs chats that have no project in throwaway folders with names like "scratch-2026-12-25-025722".
/// For those, the chat's title says more. Claude keeps it in the session's transcript, and repeats it as it goes.
enum ChatTitle {
    static func isScratch(_ folder: String) -> Bool { folder.contains("/Claude/scratch-workspaces/") }

    static func read(_ transcript: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: transcript), let size = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        try? file.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
        guard let data = try? file.readToEnd() else { return nil }
        var made: String?
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.count < 2000 {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            // A title the person chose beats a generated one.
            if entry["type"] as? String == "custom-title", let title = clean(entry["customTitle"]) { return title }
            if made == nil, entry["type"] as? String == "ai-title" { made = clean(entry["aiTitle"]) }
        }
        return made
    }

    private static func clean(_ value: Any?) -> String? {
        let title = ToolSummary.visible(value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}
