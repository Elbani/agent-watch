import Foundation
import Observation

struct Session: Identifiable, Codable {
    let id: String
    var folder: String
    var title: String?
    var titleRead = Date.distantPast
    var status: AgentActivity.Status = .working
    var detail = "Started"
    var symbol = "sparkles"
    var since = Date()
    /// When it finished or failed.
    var until: Date?
    /// You've been told it ended, so the island needn't show it any more.
    var seen = false
    /// What still goes on after it finished, such as "1 task running".
    var after = ""
    var updated = Date()
    var pid: Int32?
    /// When that process started. Numbers of ended processes are used again.
    var born: Date?
    /// Started by a script with `claude -p`, so nobody is there to answer it.
    var unattended = false
    /// Its process is gone, but you haven't seen the result.
    var ended = false
    /// Path of the app it runs in.
    var app: String?
    func row(named name: String) -> AgentActivity.Row {
        let icon = switch status {
        case .working: symbol
        case .waiting: "hand.raised.fill"
        case .question: "questionmark"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        }
        return .init(id: id, name: String(name.prefix(40)), status: status, detail: String(line(named: name).prefix(80)), symbol: icon, app: app, since: since, until: until)
    }
    /// Once it has ended, when that was. The chat's title comes with it, because that's what terminals name their tabs after.
    private func line(named name: String) -> String {
        guard status.isOver, let until else { return detail }
        let when = Self.time(until)
        if status == .failed { return "\(when) · \(detail)" }
        if !after.isEmpty { return "\(when) · \(after)" }
        if let title, title != name { return "\(when) · \(title)" }
        return "Finished \(Calendar.current.isDateInToday(until) ? "at " : "")\(when)"
    }

    static func time(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened), calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return time }
        if days == 1 { return "Yesterday \(time)" }
        return (days < 7 ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.month(.abbreviated).day())) + " " + time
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

    private static let rank: [AgentActivity.Status: Int] = [.waiting: 0, .question: 1, .working: 2, .failed: 3, .done: 4]
    /// A script's run that took less than this isn't worth telling about once it's over.
    private static let notable: TimeInterval = 30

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

    /// What the island shows: sessions that are waiting for you, then failed and finished ones you haven't seen yet, then busy ones.
    var listed: [Session] {
        let open = sorted
        return open.filter { $0.status == .waiting || $0.status == .question }
            + ([.failed, .done] as [AgentActivity.Status]).flatMap { status in
                open.filter { $0.status == status && $0.until != nil && !$0.seen }.sorted { $0.until! > $1.until! }
            }
            + open.filter { $0.status == .working }
    }

    /// The rows there is room for. A busy session is always among them, however many have finished.
    static func pick(_ rows: [AgentActivity.Row], limit: Int = 4) -> [AgentActivity.Row] {
        guard rows.count > limit else { return rows }
        let busy = rows.filter { $0.status == .working }
        let first = rows.filter { $0.status != .working }.prefix(busy.isEmpty ? limit : limit - 1)
        return Array(first) + busy.prefix(limit - first.count)
    }

    /// Takes ended sessions out of the island: the one you went to, or all of them.
    func clearFinished(_ id: String? = nil) {
        for i in sessions.indices where sessions[i].status.isOver && (id == nil || sessions[i].id == id) { sessions[i].seen = true }
        sessions.removeAll { $0.ended && $0.seen }
        changed()
    }

    private func changed(_ newRequest: Bool = false) {
        if file != nil, saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.save() }
            }
        }
        onChange(newRequest)
    }

    /// Where sessions are kept, so that restarting the app doesn't lose the ones you haven't seen.
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var saving: Task<Void, Never>?

    func save() {
        saving?.cancel()
        saving = nil
        guard let file, let data = try? JSONEncoder().encode(sessions) else { return }
        try? data.write(to: file, options: .atomic)
        chmod(file.path(percentEncoded: false), 0o600)
    }

    /// Brings back the sessions that are still open. What was busy may have stopped unnoticed, so that's only
    /// believed just after a restart. Later on, its next event brings it back.
    func restore(from file: URL, now: Date = Date()) {
        self.file = file
        guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode([Session].self, from: data) else { return }
        let saved = (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate] as? Date) ?? .distantPast
        let recent = now.timeIntervalSince(saved) < 120
        sessions = kept.filter { ($0.ended || $0.pid != nil && !Self.isGone($0)) && ($0.status.isOver || recent) }.map {
            var session = $0
            // The hook that was waiting for an answer is gone, but the terminal is still asking.
            if session.status == .waiting { (session.status, session.detail) = (.question, "Question in terminal") }
            return session
        }
        onChange(false)
    }

    private static func isGone(_ s: Session) -> Bool {
        guard let pid = s.pid else { return false }
        if kill(pid, 0) != 0, errno == ESRCH { return true }
        return s.born != nil && s.born != SessionOpener.started(pid)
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
            if let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].unattended, sessions[i].status.isOver, !sessions[i].seen,
               let until = sessions[i].until, until.timeIntervalSince(sessions[i].since) >= Self.notable {
                sessions[i].ended = true
            } else {
                remove(id)
            }
            return changed()
        }

        let isNew = !sessions.contains { $0.id == id }
        // Not worth listing until it's given something to do. Claude Code also keeps unused ones ready in the background.
        if isNew && name == "SessionStart" { return connection.reply() }
        // Of these, only the prompts that no other hook reports matter.
        if name == "Notification", isNew || event["notification_type"] as? String != "permission_prompt" { return connection.reply() }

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
            session.born = SessionOpener.started(pid)
            session.app = SessionOpener.app(running: pid)?.bundleURL?.path(percentEncoded: false)
        }
        session.updated = Date()
        session.unattended = event["entrypoint"] as? String == "sdk-cli"
        let wasOver = session.status.isOver, hadMore = !session.after.isEmpty
        session.after = ""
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
        case "PermissionRequest" where session.unattended:
            // Claude Code would refuse this at once, or ask the program that started it. Don't hold that up.
            break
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
            let running = (event["background_tasks"] as? [[String: Any]] ?? []).map { $0["type"] as? String ?? "" }
            let agents = running.filter { $0 == "subagent" || $0 == "workflow" }.count
            if agents > 0 {
                // It carries on by itself once they're done.
                session.status = .working
                session.detail = agents == 1 ? "Waiting for an agent" : "Waiting for \(agents) agents"; session.symbol = "person.2.fill"
            } else {
                // Others, such as a development server, may never end.
                session.status = .done; session.detail = "Finished"
                if !running.isEmpty {
                    session.after = running.count == 1 ? "1 task running" : "\(running.count) tasks running"
                } else if (event["session_crons"] as? [Any])?.isEmpty == false {
                    session.after = "Continues later"
                }
            }
        case "StopFailure":
            dropRequests(of: id)
            session.status = .failed; session.detail = Self.reason(event["last_assistant_message"] as? String)
        case "Elicitation":
            session.status = .question; session.detail = "Form in terminal"
        case "ElicitationResult":
            session.status = .working; session.detail = "Thinking"
        case "Notification":
            if !session.status.isOver { session.status = .question; session.detail = "Question in terminal" }
        case "Interrupt":
            dropRequests(of: id)
            session.status = .done; session.detail = "Interrupted"
        default: break
        }
        // A parallel tool finishing doesn't mean the open question was answered.
        if requests.contains(where: { $0.sessionID == id }) {
            session.status = .waiting; session.detail = "Waiting for you"
        }
        // Starting over or interrupting takes someone at the keyboard, who doesn't need telling.
        if !session.status.isOver || name == "SessionStart" || name == "Interrupt" {
            (session.until, session.seen) = (nil, false)
        } else if !wasOver || hadMore, !isNew || name == "Stop" || name == "StopFailure" {
            (session.until, session.seen) = (session.updated, false)
        }
        if wasOver && !session.status.isOver || name == "UserPromptSubmit" { session.since = Date() }
        if !isRequest { connection.reply() }
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i] = session } else { sessions.append(session) }
        changed(isRequest)
    }

    /// What went wrong, in a few words, such as "Rate limit reached".
    private static func reason(_ message: String?) -> String {
        var line = ToolSummary.visible(String((message ?? "").split(separator: "\n").first ?? "")).trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("API Error: ") { line = String(line.dropFirst(11)) }
        return line.isEmpty ? "Stopped by an error" : line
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
        changed()
    }

    /// Forgets sessions whose Claude Code process is gone, such as after a closed terminal window.
    func prune() {
        let dead = sessions.filter { s in
            if s.ended { return false }
            return s.pid == nil ? s.updated.timeIntervalSinceNow < -3600 : Self.isGone(s)
        }
        dead.forEach { remove($0.id) }
        // Even without a change here: after midnight, times are written differently.
        if dead.isEmpty { onChange(false) } else { changed() }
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
        changed()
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
