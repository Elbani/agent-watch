import AppKit

/// Finds and brings forward the app a session runs in, such as a terminal, an editor or the Claude app.
@MainActor
enum SessionOpener {
    /// Returns false if there is no such app, for example because the session runs in a detached tmux.
    static func open(pid: Int32?) -> Bool {
        guard let pid, let url = app(running: pid)?.bundleURL else { return false }
        // Asking the workspace works from an app that isn't active itself, which activate() may not.
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        return true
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

    private static func parent(of pid: Int32) -> Int32 {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }
}
