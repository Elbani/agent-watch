import Foundation

/// Adds and removes Agent Watch's hooks in ~/.claude/settings.json. Edits go through the jq that
/// ships with macOS, which keeps the order of everything else in the file.
enum HookInstaller {
    static let folder = URL.applicationSupportDirectory.appending(path: "AgentWatch")
    static let socket = folder.appending(path: "agent.sock").path(percentEncoded: false)
    static let script = folder.appending(path: "agent-watch-hook.sh")
    static var settings = URL.homeDirectory.appending(path: ".claude/settings.json").resolvingSymlinksInPath()

    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                         "PermissionRequest", "Stop", "StopFailure", "Interrupt", "SessionEnd"]

    /// Seconds a permission request waits for an answer. The hook's own timeout is a little longer.
    static let requestWait = 590.0

    /// Copied out of the app so that moving the app doesn't break the hooks.
    static func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        let source = Bundle.main.url(forResource: "agent-watch-hook", withExtension: "sh")!
        try Data(contentsOf: source).write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path(percentEncoded: false))
    }

    static var isInstalled: Bool {
        guard let data = try? Data(contentsOf: settings),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { event in
            (hooks[event] as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    $0["command"] as? String == script.path(percentEncoded: false)
                }
            }
        }
    }

    private static let removeFilter = """
        if .hooks then
          .hooks |= (with_entries(.value |= map(
                       if any(.hooks[]?; .command? == $cmd)
                       then .hooks |= map(select(.command? != $cmd)) | select(.hooks | length > 0) else . end))
                     | with_entries(select(.value | length > 0)))
          | if .hooks == {} then del(.hooks) else . end
        else . end
        """

    static func install() throws {
        // Only a permission request may wait. Everything else gives up after a second.
        try rewrite(removeFilter + """
             | reduce ($events | split(" "))[] as $e (.;
                .hooks[$e] += [{hooks: [{type: "command", command: $cmd,
                  args: [if $e == "PermissionRequest" then "\(Int(requestWait))" else "1" end],
                  timeout: (if $e == "PermissionRequest" then 600 else 5 end)}]}])
            """)
    }

    static func uninstall() throws { try rewrite(removeFilter) }

    private static func rewrite(_ filter: String) throws {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: settings.path(percentEncoded: false))
        let old = exists ? try Data(contentsOf: settings) : Data("{}".utf8)
        let jq = Process()
        jq.executableURL = URL(filePath: "/usr/bin/jq")
        jq.arguments = ["--arg", "cmd", script.path(percentEncoded: false), "--arg", "events", events.joined(separator: " "), filter]
        let input = folder.appending(path: "settings-input.json")
        try old.write(to: input, options: .atomic)
        defer { try? fm.removeItem(at: input) }
        let output = Pipe()
        jq.standardInput = try FileHandle(forReadingFrom: input)
        jq.standardOutput = output
        jq.standardError = FileHandle.nullDevice
        try jq.run()
        let new = output.fileHandleForReading.readDataToEndOfFile()
        jq.waitUntilExit()
        guard jq.terminationStatus == 0, (try? JSONSerialization.jsonObject(with: new)) is [String: Any] else {
            throw Problem.unreadable
        }
        if exists {
            // Copied rather than written, so that a private file gets a private backup.
            let backup = settings.deletingLastPathComponent().appending(path: "settings.json.agent-watch-backup")
            if fm.fileExists(atPath: backup.path(percentEncoded: false)) { try fm.removeItem(at: backup) }
            try fm.copyItem(at: settings, to: backup)
        } else {
            try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try new.write(to: settings, options: .atomic)
    }

    enum Problem: LocalizedError {
        case unreadable
        var errorDescription: String? { "~/.claude/settings.json couldn't be read as JSON, so it was left unchanged." }
    }
}
