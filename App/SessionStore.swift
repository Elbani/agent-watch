import Foundation
import Observation

struct Session: Identifiable {
    let id: String
    var folder: String
    var title: String?
    var titleRead = Date.distantPast
    var status: AgentActivity.Status = .working
    var detail = "Started"
    var symbol = "sparkles"
    var since = Date()
    var until: Date?
    var updated = Date()
    var pid: Int32?
    /// Path of the app it runs in.
    var app: String?
    func row(named name: String) -> AgentActivity.Row {
        let icon = switch status {
        case .working: symbol
        case .waiting: "hand.raised.fill"
        case .question: "questionmark"
        case .done: "checkmark"
        }
        return .init(id: id, name: String(name.prefix(40)), status: status, detail: String(detail.prefix(60)), symbol: icon, app: app, since: since, until: until)
    }
    var name: String {
        if ChatTitle.isScratch(folder) { return "Claude chat" }
        return folder.isEmpty ? "Claude" : (folder as NSString).lastPathComponent
    }
}

struct PermissionRequest: Identifiable {
    let id = UUID().uuidString
    let sessionID: String
    let project: String
    let tool: String
    let input: NSDictionary
    let summary: ToolSummary
    let connection: HookConnection
    /// Set when a subagent is asking. It can still be waiting after the main agent stops.
    let subagent: String?
    let asked = Date()
}

@MainActor @Observable
final class SessionStore {
    private(set) var sessions: [Session] = []
    private(set) var requests: [PermissionRequest] = [] {
        didSet {
            // Anything but adding to the end puts a different request where the last one was.
            let old = oldValue.map(\.id)
            if old.isEmpty || Array(requests.map(\.id).prefix(old.count)) != old { moved = Date() }
        }
    }
    @ObservationIgnored private var moved = Date.distantPast
    @ObservationIgnored var requestWait = HookInstaller.requestWait
    @ObservationIgnored var onChange: (_ newRequest: Bool) -> Void = { _ in }

    /// How long a finished session stays in the island.
    static let linger: TimeInterval = 20
    private static let rank: [AgentActivity.Status: Int] = [.waiting: 0, .question: 1, .working: 2, .done: 3]

    /// Every open session: those waiting for you first, finished ones last.
    var sorted: [Session] {
        sessions.sorted { (Self.rank[$0.status]!, $0.since, $0.id) < (Self.rank[$1.status]!, $1.since, $1.id) }
    }

    /// The folder's name, or the chat's title if that wouldn't tell sessions apart.
    func name(of session: Session) -> String {
        let shared = ChatTitle.isScratch(session.folder) || sessions.contains { $0.id != session.id && $0.name == session.name }
        return shared ? session.title ?? session.name : session.name
    }

    func row(for session: Session) -> AgentActivity.Row { session.row(named: name(of: session)) }

    /// What the island shows: sessions that are busy, waiting for you or only just finished.
    func recent(at now: Date = Date()) -> [Session] {
        sorted.filter { $0.status != .done || $0.until.map { now < $0 + Self.linger } == true }
    }

    /// Tools that ask you something only the terminal can answer.
    private static let terminalOnly: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    func handle(_ event: [String: Any], pid: Int32?, from connection: HookConnection) {
        guard let id = event["session_id"] as? String, let name = event["hook_event_name"] as? String else {
            return connection.reply()
        }
        let tool = event["tool_name"] as? String ?? ""
        let input = event["tool_input"] as? [String: Any] ?? [:]
        var isRequest = false

        if name == "SessionEnd" {
            connection.reply()
            remove(id)
            return onChange(false)
        }

        let isNew = !sessions.contains { $0.id == id }
        // Not worth listing until it's given something to do. Claude Code also keeps unused ones ready in the background.
        if isNew && name == "SessionStart" { return connection.reply() }

        var session = sessions.first { $0.id == id } ?? Session(id: id, folder: "")
        if let cwd = event["cwd"] as? String, session.folder.isEmpty { session.folder = cwd }
        // Reading it takes a moment, so while there is no title yet, don't look again on every event.
        let look = name == "UserPromptSubmit" || name == "Stop" || session.title == nil && session.titleRead.timeIntervalSinceNow < -10
        if look, let transcript = event["transcript_path"] as? String {
            session.titleRead = Date()
            session.title = ChatTitle.read(transcript) ?? session.title
        }
        if let pid, pid != session.pid || session.app == nil {
            session.pid = pid
            session.app = SessionOpener.app(running: pid)?.bundleURL?.path(percentEncoded: false)
        }
        session.updated = Date()
        let wasDone = session.status == .done
        session.symbol = "sparkles"

        switch name {
        case "SessionStart":
            // Also fires on resume, clear and compaction, which can happen mid-task.
            if event["source"] as? String != "compact" { session.status = .done; session.detail = "Ready" }
        case "UserPromptSubmit":
            dropRequests(of: id, subagents: false)
            session.status = .working; session.detail = "Thinking"
        case "PreToolUse":
            session.status = .working
            let summary = ToolSummary(tool: tool, input: input)
            session.detail = summary.short; session.symbol = summary.symbol
        case "PostToolUse", "PostToolUseFailure":
            // It ran, so it was approved in the terminal. Claude Code doesn't say so any earlier.
            if let i = requests.firstIndex(where: { $0.sessionID == id && $0.tool == tool && $0.input.isEqual(to: input) }) {
                requests.remove(at: i).connection.reply()
            }
            session.status = .working; session.detail = "Thinking"
        case "PermissionRequest" where Self.terminalOnly.contains(tool):
            session.status = .question; session.detail = "Question in terminal"
        case "PermissionRequest":
            isRequest = true
            let request = PermissionRequest(sessionID: id, project: self.name(of: session), tool: tool,
                                            input: input as NSDictionary, summary: ToolSummary(tool: tool, input: input), connection: connection,
                                            subagent: event["agent_id"] as? String)
            connection.onClose = { [weak self] in
                MainActor.assumeIsolated { self?.answeredElsewhere(request.id) }
            }
            requests.append(request)
        case "Stop":
            dropRequests(of: id, subagents: false)
            session.status = .done; session.detail = "Finished"
        case "StopFailure":
            dropRequests(of: id)
            session.status = .done; session.detail = "Stopped by an error"
        case "Interrupt":
            dropRequests(of: id)
            session.status = .done; session.detail = "Interrupted"
        default: break
        }
        // A parallel tool finishing doesn't mean the open question was answered.
        if requests.contains(where: { $0.sessionID == id }) {
            session.status = .waiting; session.detail = "Waiting for you"
        }
        if session.status != .done { session.until = nil } else if !wasDone && !isNew && name != "SessionStart" { session.until = session.updated }
        if wasDone && session.status != .done || name == "UserPromptSubmit" { session.since = Date() }
        if !isRequest { connection.reply() }
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i] = session } else { sessions.append(session) }
        onChange(isRequest)
    }

    /// A click on a button. Ignored just after a request appears or moves up, because a click
    /// that soon was probably meant for whatever was there before.
    func click(_ requestID: String, allow: Bool) {
        guard moved.timeIntervalSinceNow < -1 else { return }
        decide(requestID, allow: allow)
    }

    func decide(_ requestID: String, allow: Bool) {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return }
        let request = requests.remove(at: i)
        var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow { decision["message"] = "The user denied this from Agent Watch." }
        let body: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        request.connection.reply((try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        settle(request.sessionID, allow ? "Allowed" : "Denied")
    }

    /// Hands the question back to the terminal without deciding.
    func leaveToTerminal(_ requestID: String) {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return }
        let request = requests.remove(at: i)
        request.connection.reply()
        if let s = sessions.firstIndex(where: { $0.id == request.sessionID }) {
            sessions[s].status = .question; sessions[s].detail = "Question in terminal"
        }
        onChange(false)
    }

    /// Forgets sessions whose Claude Code process is gone, such as after a closed terminal window.
    func prune() {
        let dead = sessions.filter { s in
            if let pid = s.pid { return kill(pid, 0) != 0 && errno == ESRCH }
            return s.updated.timeIntervalSinceNow < -3600
        }
        dead.forEach { remove($0.id) }
        onChange(false)
    }

    private func answeredElsewhere(_ requestID: String) {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return }
        let request = requests.remove(at: i)
        // The hook gave up waiting, but the terminal is still asking.
        if -request.asked.timeIntervalSinceNow > requestWait * 0.95 {
            settle(request.sessionID, "Question in terminal", .question)
        } else {
            settle(request.sessionID, "Answered in terminal")
        }
    }

    private func settle(_ sessionID: String, _ detail: String, _ status: AgentActivity.Status = .working) {
        if let s = sessions.firstIndex(where: { $0.id == sessionID }), !requests.contains(where: { $0.sessionID == sessionID }) {
            sessions[s].status = status; sessions[s].detail = detail
        }
        onChange(false)
    }

    private func dropRequests(of id: String, subagents: Bool = true) {
        let gone = requests.filter { $0.sessionID == id && (subagents || $0.subagent == nil) }
        guard !gone.isEmpty else { return }
        gone.forEach { $0.connection.reply() }
        requests.removeAll { r in gone.contains { $0.id == r.id } }
    }

    private func remove(_ id: String) {
        dropRequests(of: id)
        sessions.removeAll { $0.id == id }
    }
}
