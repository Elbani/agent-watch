import AppKit

/// Finds and brings forward the app a session runs in, such as a terminal, an editor or the Claude app.
@MainActor
enum SessionOpener {
    /// Returns false if there is no such app, for example because the session runs in a detached tmux.
    static func open(pid: Int32?) -> Bool {
        guard let pid, let app = app(running: pid), let url = app.bundleURL else { return false }
        // Asking the workspace works from an app that isn't active itself, which activate() may not.
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        if let script = tabScripts[app.bundleIdentifier ?? ""], let tty = tty(of: pid) { select(tty, with: script) }
        return true
    }

    /// Terminals that can be asked for the tab with a certain tty. macOS asks once whether Agent Watch may control them;
    /// after a no, clicking a session still brings the terminal forward.
    static let tabScripts = [
        "com.apple.Terminal": """
            on run argv
              tell application id "com.apple.Terminal"
                repeat with w in windows
                  repeat with t in tabs of w
                    if tty of t is item 1 of argv then
                      set selected of t to true
                      set index of w to 1
                      return
                    end if
                  end repeat
                end repeat
              end tell
            end run
            """,
        "com.googlecode.iterm2": """
            on run argv
              tell application id "com.googlecode.iterm2"
                repeat with w in windows
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is item 1 of argv then
                        select w
                        select t
                        select s
                        return
                      end if
                    end repeat
                  end repeat
                end repeat
              end tell
            end run
            """,
    ]

    /// In a process of its own, because it waits while macOS asks for permission.
    private static func select(_ tty: String, with script: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script, tty]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    static func tty(of pid: Int32) -> String? {
        guard let device = info(pid)?.kp_eproc.e_tdev, device != -1, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    static func started(_ pid: Int32) -> Date? {
        guard let time = info(pid)?.kp_proc.p_un.__p_starttime, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(time.tv_sec))
    }

    /// The nearest parent process that is a normal app with a Dock icon.
    static func app(running pid: Int32) -> NSRunningApplication? {
        var pid = pid
        for _ in 0..<20 where pid > 1 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
            pid = parent(of: pid)
        }
        return nil
    }

    private static func parent(of pid: Int32) -> Int32 { info(pid)?.kp_eproc.e_ppid ?? 0 }

    private static func info(_ pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }
}
