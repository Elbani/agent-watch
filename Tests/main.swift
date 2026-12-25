// Run with ./test.sh. Exercises the real server, hook script and installer, without the UI.
import AppKit

setvbuf(stdout, nil, _IONBF, 0)
let work = URL(filePath: CommandLine.arguments[1])
let hook = work.appending(path: "hook.sh").path
let store = MainActor.assumeIsolated { SessionStore() }
let server = HookServer()
try server.start(path: work.appending(path: "agent.sock").path) { connection, event, pid in
    MainActor.assumeIsolated { store.handle(event, pid: pid, from: connection) }
}

// "serve allow" or "serve deny" answers every request, for trying a real Claude Code session.
if CommandLine.arguments.count > 3 {
    let allow = CommandLine.arguments[3] == "allow"
    MainActor.assumeIsolated {
        store.onChange = { new in
            print("event:", store.sessions.map { "\($0.name) \($0.status.rawValue) \($0.detail)" }, "requests:", store.requests.count)
            if new, let r = store.requests.last, CommandLine.arguments[3] != "hold" {
                print("asked:", r.summary.title, "|", r.summary.full)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.decide(r.id, allow: allow) }
            }
        }
    }
    RunLoop.main.run()
}

var failures = 0
func check(_ name: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", name); if !ok { failures += 1 } }
func spin(_ seconds: Double = 2, until done: () -> Bool) {
    let end = Date() + seconds
    while !done() && Date() < end { RunLoop.main.run(until: Date() + 0.01) }
}
func send(_ event: [String: Any], wait: String = "5", from entrypoint: String = "cli") -> (Process, Pipe) {
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = URL(filePath: hook); p.arguments = [wait]
    p.standardInput = input; p.standardOutput = output
    p.environment = ProcessInfo.processInfo.environment.merging(["CLAUDE_CODE_ENTRYPOINT": entrypoint]) { $1 }
    try! p.run()
    input.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: event))
    try! input.fileHandleForWriting.close()
    return (p, output)
}
func text(_ pipe: Pipe) -> String { String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
func ask(_ tool: String, _ input: [String: Any], session: String = "a") -> [String: Any] {
    ["session_id": session, "cwd": "/tmp/shop", "hook_event_name": "PermissionRequest", "tool_name": tool, "tool_input": input]
}

MainActor.assumeIsolated {
    for allow in [true, false] {
        let (p, out) = send(ask("Bash", ["command": "npm test"]))
        spin { store.requests.count == 1 }
        check("request arrives and session waits", store.requests.count == 1 && store.sessions.first?.status == .waiting)
        store.decide(store.requests[0].id, allow: allow)
        spin { !p.isRunning }
        check("answer is \(allow ? "allow" : "deny")", text(out).contains("\"behavior\":\"\(allow ? "allow" : "deny")\"") && store.requests.isEmpty)
    }
    do {
        let (p, out) = send(ask("Bash", ["command": "x"]), wait: "1")
        spin(3) { !p.isRunning }
        spin { store.requests.isEmpty }
        check("no answer in time means no decision", text(out).isEmpty && p.terminationStatus == 0)
        check("abandoned request disappears", store.requests.isEmpty)
    }
    do {
        let (p, out) = send(ask("Bash", ["command": "first"], session: "a")), (q, out2) = send(ask("Bash", ["command": "second"], session: "b"))
        spin { store.requests.count == 2 }
        store.decide(store.requests.first { $0.sessionID == "b" }!.id, allow: true)
        spin { !q.isRunning }
        check("an answer reaches only its own session", text(out2).contains("allow") && p.isRunning && store.requests.count == 1)
        store.leaveToTerminal(store.requests[0].id)
        spin { !p.isRunning }
        check("leaving it to the terminal makes no decision", text(out).isEmpty)
    }
    do {
        let (p, out) = send(ask("Bash", ["command": "make"], session: "c")), (q, _) = send(ask("Bash", ["command": "other"], session: "c"))
        spin { store.requests.count == 2 }
        let (done, _) = send(["session_id": "c", "hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": ["command": "make"]])
        spin { !p.isRunning && !done.isRunning }
        check("approving in the terminal clears only that request", text(out).isEmpty && q.isRunning && store.requests.count == 1)
        store.leaveToTerminal(store.requests[0].id)
        spin { !q.isRunning }
    }
    do {
        store.requestWait = 1
        let (p, _) = send(ask("Bash", ["command": "slow"], session: "d"), wait: "1")
        spin { store.requests.count == 1 }
        spin(3) { !p.isRunning && store.requests.isEmpty }
        check("a timed-out request still counts as waiting", store.sessions.first { $0.id == "d" }?.status == .question)
        store.requestWait = HookInstaller.requestWait
    }
    do {
        let (p, out) = send(ask("Bash", ["command": "one"], session: "e"))
        spin { store.requests.count == 1 }
        let (q, out2) = send(ask("Bash", ["command": "two"], session: "f"))
        spin { store.requests.count == 2 }
        let second = store.requests[1].id
        spin(1.1) { false }
        store.click(store.requests[0].id, allow: true)
        store.click(second, allow: true)
        spin { !p.isRunning }
        check("a double click answers only one request", text(out).contains("allow") && q.isRunning && store.requests.count == 1)
        spin(1.1) { false }
        store.click(second, allow: false)
        spin { !q.isRunning }
        check("a later click works", text(out2).contains("deny"))
    }
    do {
        var event = ask("Bash", ["command": "sub"], session: "g"); event["agent_id"] = "sub1"
        let (p, _) = send(event), (m, _) = send(ask("Bash", ["command": "main"], session: "g"))
        spin { store.requests.count == 2 }
        let (s, _) = send(["session_id": "g", "hook_event_name": "Stop"])
        spin { !s.isRunning && !m.isRunning }
        check("a subagent's request outlives the main agent", p.isRunning && store.requests.count == 1
              && store.sessions.first { $0.id == "g" }?.status == .waiting)
        store.leaveToTerminal(store.requests[0].id)
        spin { !p.isRunning }
    }
    do {
        func tell(_ id: String, _ name: String) {
            let (p, _) = send(["session_id": id, "cwd": "/tmp/shop", "hook_event_name": name])
            spin { !p.isRunning }
        }
        @MainActor func shown() -> [String] { store.listed.map(\.id).filter { ["idle", "over", "late", "busy"].contains($0) } }
        tell("idle", "SessionStart")
        check("an unused session isn't listed", !store.sessions.contains { $0.id == "idle" })
        tell("over", "UserPromptSubmit"); tell("over", "Stop"); tell("busy", "UserPromptSubmit")
        spin(0.2) { false }
        check("a finished session stays in the island, above busy ones", shown() == ["over", "busy"])
        store.prune()
        check("and isn't taken out by time passing", shown() == ["over", "busy"])
        tell("late", "UserPromptSubmit"); tell("late", "Stop")
        spin(0.2) { false }
        check("the last to finish comes first", shown() == ["late", "over", "busy"])
        store.clearFinished("busy")
        check("going to a busy session keeps it", shown() == ["late", "over", "busy"])
        store.clearFinished("over")
        check("going to a finished one takes only that one out", shown() == ["late", "busy"])
        tell("over", "UserPromptSubmit"); tell("over", "Stop")
        spin(0.2) { false }
        check("it's back after finishing again", shown() == ["over", "late", "busy"])
        store.clearFinished()
        check("clearing takes out every finished one", shown() == ["busy"])
        tell("over", "UserPromptSubmit"); tell("over", "Interrupt")
        spin(0.2) { false }
        check("one you interrupted isn't listed", shown() == ["busy"])
        check("the full list keeps every open session", ["over", "busy"].allSatisfy { id in store.sorted.contains { $0.id == id } })
        ["idle", "over", "late", "busy"].forEach { tell($0, "SessionEnd") }
        spin(0.2) { false }
    }
    do {
        let (p, out) = send(ask("AskUserQuestion", [:]))
        spin { !p.isRunning }
        check("questions stay in the terminal", text(out).isEmpty && store.sessions.first?.status == .question)
    }
    do {
        let (p, _) = send(["session_id": "a", "cwd": "/tmp/shop", "hook_event_name": "PreToolUse", "tool_name": "Write",
                           "tool_input": ["file_path": "/tmp/big.txt", "content": String(repeating: "x", count: 3_000_000)]])
        spin { !p.isRunning }
        spin { store.sessions.first?.detail == "Write big.txt" }
        check("large events arrive", store.sessions.first?.detail == "Write big.txt")
        let (q, _) = send(["session_id": "a", "hook_event_name": "SessionEnd"])
        spin { !q.isRunning }
        spin { !store.sessions.contains { $0.id == "a" } }
        check("ended sessions disappear", !store.sessions.contains { $0.id == "a" })
    }
}

MainActor.assumeIsolated {
    @MainActor func tell(_ id: String, _ name: String, _ more: [String: Any] = [:], from entrypoint: String = "cli") {
        let (p, _) = send(["session_id": id, "cwd": "/tmp/\(id)", "hook_event_name": name].merging(more) { $1 }, from: entrypoint)
        spin { !p.isRunning }
        spin(0.05) { false }
    }
    @MainActor func row(_ id: String) -> AgentActivity.Row? { store.listed.first { $0.id == id }.map(store.row) }
    @MainActor func forget(_ ids: String...) { ids.forEach { tell($0, "SessionEnd") } }

    tell("err", "UserPromptSubmit"); tell("err", "StopFailure", ["error": "rate_limit", "last_assistant_message": "API Error: Rate limit reached"])
    check("an error isn't shown as finished", row("err")?.status == .failed && row("err")?.detail.hasSuffix("· Rate limit reached") == true)
    tell("fine", "UserPromptSubmit"); tell("fine", "Stop")
    check("failed ones come before finished ones", store.listed.map(\.id).filter { ["err", "fine"].contains($0) } == ["err", "fine"])
    forget("fine")
    store.clearFinished("err")
    check("and goes once you've seen it", row("err") == nil)

    tell("bg", "UserPromptSubmit"); tell("bg", "Stop", ["background_tasks": [["type": "subagent"], ["type": "subagent"]]])
    check("waiting for its own agents isn't finished", row("bg")?.status == .working && row("bg")?.detail == "Waiting for 2 agents")
    tell("bg", "Stop", ["background_tasks": [["type": "shell"]]])
    check("a command that goes on is mentioned", row("bg")?.status == .done && row("bg")?.detail.hasSuffix("· 1 task running") == true)
    store.clearFinished("bg"); tell("bg", "Stop", ["background_tasks": []])
    check("and it's news again when that is over", row("bg")?.status == .done)

    tell("first", "Stop")
    check("an unknown session that finishes is listed", row("first")?.status == .done)
    tell("form", "UserPromptSubmit"); tell("form", "Elicitation")
    check("a form waits for you", row("form")?.status == .question)
    tell("form", "ElicitationResult")
    check("until it's filled in", row("form")?.status == .working)
    tell("form", "Notification", ["notification_type": "idle_prompt"])
    check("other notifications change nothing", row("form")?.status == .working)
    tell("form", "Notification", ["notification_type": "permission_prompt"])
    check("a prompt no other hook reports is noticed", row("form")?.status == .question)
    forget("err", "bg", "first", "form")

    tell("script", "UserPromptSubmit", from: "sdk-cli")
    let asked = Date(), (p, out) = send(ask("Bash", ["command": "ls"], session: "script"), from: "sdk-cli")
    spin { !p.isRunning }
    check("a script's request isn't held up", Date().timeIntervalSince(asked) < 1.5 && text(out).isEmpty && store.requests.isEmpty)
    tell("script", "Stop", from: "sdk-cli"); tell("script", "SessionEnd", from: "sdk-cli")
    check("a script's short run leaves nothing behind", row("script") == nil)

    // Restarting: `old` finished, `busy` works, `late` was busy too long ago to be sure.
    let kept = work.appending(path: "sessions.json"), me = ProcessInfo.processInfo.processIdentifier
    @MainActor func session(_ id: String, _ status: AgentActivity.Status, pid: Int32 = me) -> Session {
        var s = Session(id: id, folder: "/tmp/\(id)")
        (s.status, s.pid, s.born, s.until) = (status, pid, SessionOpener.started(pid), status.isOver ? Date() : nil)
        return s
    }
    var recycled = session("recycled", .done); recycled.born = Date(timeIntervalSince1970: 1)
    var run = session("run", .done, pid: 99999999); run.ended = true
    let before = [session("old", .done), session("busy", .working), session("asking", .waiting), session("gone", .done, pid: 99999999), recycled, run]
    try! JSONEncoder().encode(before).write(to: kept)
    let again = SessionStore()
    again.restore(from: kept)
    check("a restart keeps open sessions", Set(again.listed.map(\.id)) == ["old", "busy", "asking", "run"])
    check("and what waited for an answer still does, in the terminal", again.sessions.first { $0.id == "asking" }?.status == .question)
    again.clearFinished()
    check("an ended run is forgotten once seen", !again.sessions.contains { $0.id == "run" } && again.sessions.contains { $0.id == "old" })
    again.save()
    let third = SessionStore()
    third.restore(from: kept)
    check("what you've seen stays out after a restart", !third.listed.contains { $0.id == "old" } && third.sessions.contains { $0.id == "old" })
    let later = SessionStore()
    later.restore(from: kept, now: Date() + 600)
    check("much later, a busy one isn't believed", !later.sessions.contains { $0.id == "busy" } && later.sessions.contains { $0.id == "old" })
    check("only you can read the saved sessions", ((try? FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions]) as? Int) == 0o600)

    func rows(_ busy: Int, _ done: Int) -> [AgentActivity.Row] {
        (0..<done).map { .init(id: "d\($0)", name: "", status: .done, detail: "", symbol: "", since: Date()) }
            + (0..<busy).map { .init(id: "b\($0)", name: "", status: .working, detail: "", symbol: "", since: Date()) }
    }
    check("finished sessions leave room for a busy one", SessionStore.pick(rows(2, 6)).map(\.id) == ["d0", "d1", "d2", "b0"])
    check("and busy ones fill what's left", SessionStore.pick(rows(5, 1)).map(\.id) == ["d0", "b0", "b1", "b2"])
    var state = AgentActivity.ContentState(sessions: SessionStore.pick(rows(2, 6)), total: 8, waiting: 0, working: 2)
    check("the rest are counted", state.more(than: 4) == 4 && state.kinds == 2)
    state.request = .init(id: "", project: "shop", title: "Run a command", symbol: "terminal", text: "ls", canAllowHere: true)
    let short = IslandDetails.height(state)
    state.request?.text = String(repeating: "npm test -- a ", count: 10)
    check("a long command makes the island taller", IslandDetails.height(state) > short + 30)

    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    check("times on other days say so", Session.time(noon, now: noon) != Session.time(noon, now: noon + 86400)
          && Session.time(noon, now: noon + 86400).hasPrefix("Yesterday") && !Session.time(noon, now: noon + 3 * 86400).hasPrefix("Yesterday"))
}

for link in [AppLink.show, .clear, .open(session: "a b&c=1/é")] { check("a link survives the trip: \(link)", AppLink(link.url) == link) }
check("an unknown link only opens the window", AppLink(URL(string: "agentwatch://allow?request=1")) == .show)

check("versions compare by number", UpdateCheck.isNewer("1.0.10", than: "1.0.9") && UpdateCheck.isNewer("1.1", than: "1.0.9")
      && !UpdateCheck.isNewer("1.0", than: "1.0.0") && !UpdateCheck.isNewer("1.0.2", than: "1.0.3") && !UpdateCheck.isNewer("beta", than: "1.0"))
func release(_ page: String) -> UpdateCheck.Release? {
    UpdateCheck.release(in: Data(#"{"tag_name":"v9.0","html_url":"\#(page)"}"#.utf8), newerThan: "1.0")
}
check("an update only leads to GitHub", release("https://github.com/a/b")?.version == "9.0" && release("https://example.com/") == nil && release("file:///tmp/x") == nil)
check("so does its notification", UpdateCheck.page("https://github.com/a/b") != nil && UpdateCheck.page("http://github.com/a") == nil && UpdateCheck.page(nil) == nil)

func inline(_ tool: String, _ input: [String: Any]) -> Bool { ToolSummary(tool: tool, input: input).canAllowInline }
check("short command can be allowed in the island", inline("Bash", ["command": "npm test -- payments"]))
check("long command needs review", !inline("Bash", ["command": String(repeating: "a", count: 141)]))
check("multi-line command needs review", !inline("Bash", ["command": "ls\nrm -rf ~"]))
check("hidden characters need review", !inline("Bash", ["command": "ls \u{202E}fr mr"]))
for blank in ["\u{3164}", "\u{2800}", "\u{FE0F}", "\u{2003}"] {
    check("blank character needs review", !inline("Bash", ["command": "ls \(blank) x"]))
}
check("unsandboxed command needs review", !inline("Bash", ["command": "ls", "dangerouslyDisableSandbox": true]))
check("edits need review", !inline("Edit", ["file_path": "/a", "old_string": "x", "new_string": "y"]))
check("hidden characters are spelled out", ToolSummary(tool: "Bash", input: ["command": "a\u{202E}b"]).full == "a<U+202E>b")

let transcript = work.appending(path: "chat.jsonl")
try Data(#"{"type":"custom-title","customTitle":"Soda prices"}\#n{"type":"ai-title","aiTitle":"Generated"}\#n{"type":"user"}\#n"#.utf8).write(to: transcript)
check("a chosen title beats a generated one", ChatTitle.read(transcript.path) == "Soda prices")
MainActor.assumeIsolated {
    for id in ["i", "j"] {
        let (p, _) = send(["session_id": id, "cwd": "/tmp/same", "transcript_path": id == "i" ? transcript.path : "", "hook_event_name": "UserPromptSubmit"])
        spin { !p.isRunning && store.sessions.contains { $0.id == id } }
        if id == "i" { check("a session on its own shows its folder", store.sessions.last.map(store.name) == "same") }
    }
    check("sessions sharing a folder show their titles", store.sessions.first { $0.id == "i" }.map(store.name) == "Soda prices")
}
MainActor.assumeIsolated {
    let folder = "/Users/me/Library/Application Support/Claude/scratch-workspaces/a/b/scratch-2026-12-25-025722"
    let (p, _) = send(["session_id": "h", "cwd": folder, "transcript_path": transcript.path, "hook_event_name": "UserPromptSubmit"])
    spin { !p.isRunning && store.sessions.contains { $0.id == "h" } }
    check("a chat without a project shows its title", store.sessions.first { $0.id == "h" }.map(store.name) == "Soda prices")
}

let settings = work.appending(path: "settings.json")
HookInstaller.settings = settings
let original = #"{"zeta":1,"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"alpha":{"b":1,"a":2}}"#
func read() -> String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
func compact(_ s: String) -> String { s.filter { !$0.isWhitespace } }
try Data(original.utf8).write(to: settings)
try HookInstaller.install()
let once = read()
check("hooks install beside existing ones", HookInstaller.isInstalled && once.contains("say done"))
try HookInstaller.install()
check("installing twice changes nothing", read() == once)
try HookInstaller.uninstall()
check("uninstall restores the file, order included", compact(read()) == compact(original) && !HookInstaller.isInstalled)
try Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\#(HookInstaller.script.path(percentEncoded: false))"}]}]}}"#.utf8).write(to: settings)
check("an earlier version's connection can be updated", HookInstaller.isOutdated && !HookInstaller.isInstalled)
try HookInstaller.install()
check("which completes it", HookInstaller.isInstalled && !HookInstaller.isOutdated)
try Data(original.utf8).write(to: settings)
try HookInstaller.install(); try HookInstaller.install(); try HookInstaller.uninstall()
check("the backup is the file from before connecting", (try? String(contentsOf: work.appending(path: "settings.json.agent-watch-backup"), encoding: .utf8)) == original)
check("another settings folder can be used", HookInstaller.settings(in: "/tmp/other").path == "/tmp/other/settings.json" || HookInstaller.settings(in: "/tmp/other").path == "/private/tmp/other/settings.json")
func mode(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0 }
let odd = #"{"hooks":{"Stop":[{"matcher":""}]}}"#
try Data(odd.utf8).write(to: settings)
chmod(settings.path, 0o600)
try HookInstaller.install()
check("a private file stays private, and so does its backup", mode(settings) == 0o600
      && mode(work.appending(path: "settings.json.agent-watch-backup")) == 0o600)
try HookInstaller.uninstall()
check("entries without hooks are kept", compact(read()) == odd)
try Data("{ broken".utf8).write(to: settings)
check("a broken settings file is left alone", (try? HookInstaller.install()) == nil && read() == "{ broken")

var clicks = ClickGuard()
let shown = Date()
clicks.moved(to: "below the menu bar", at: shown)
check("a click just after the card appears is ignored", !clicks.accepts(at: shown + 0.9) && clicks.accepts(at: shown + 1.1))
clicks.moved(to: "below the menu bar", at: shown + 5)
check("an update that moves nothing doesn't block clicks", clicks.accepts(at: shown + 5.1))
clicks.moved(to: nil, at: shown + 6)
check("a hidden card takes no clicks", !clicks.accepts(at: shown + 9))
clicks.moved(to: "below the menu bar", at: shown + 10)
check("a card that comes back waits again", !clicks.accepts(at: shown + 10.5) && clicks.accepts(at: shown + 11.1))

try MainActor.assumeIsolated {
    let late = work.appending(path: "late.jsonl")
    try Data(#"{"type":"user"}\#n"#.utf8).write(to: late)
    func tell(_ name: String) {
        let (p, _) = send(["session_id": "late", "hook_event_name": name, "cwd": "/tmp/late", "transcript_path": late.path, "tool_name": "Read"])
        spin { !p.isRunning }
    }
    @MainActor func title() -> String? { store.sessions.first { $0.id == "late" }?.title }
    tell("UserPromptSubmit")
    try Data(#"{"type":"ai-title","aiTitle":"Late title"}\#n"#.utf8).write(to: late)
    tell("PreToolUse")
    let listed = store.sessions.contains { $0.id == "late" }, early = title()
    check("a missing title isn't looked for on every event", listed && early == nil)
    tell("Stop")
    let found = title()
    check("a late title is found when the agent stops", found == "Late title")
}

let choices = UserDefaults(suiteName: "local.agentwatch.tests")!
choices.removePersistentDomain(forName: "local.agentwatch.tests")
check("only apps with many menus start with a ring", CompactApps.contains("com.jetbrains.intellij", in: choices)
      && !CompactApps.contains("com.apple.finder", in: choices))
CompactApps.set("com.jetbrains.intellij", false, in: choices)
CompactApps.set("com.apple.finder", true, in: choices)
check("the choice for an app is kept", !CompactApps.contains("com.jetbrains.intellij", in: choices)
      && CompactApps.contains("com.jetbrains.goland", in: choices) && CompactApps.contains("com.apple.finder", in: choices))
choices.removePersistentDomain(forName: "local.agentwatch.tests")

var rest = PointerRest()
func look(_ seconds: Double, island: Bool = true, card: Bool = true, pressed: Bool = false) -> Bool {
    rest.look(onIsland: island, onCard: card, pressed: pressed, at: shown + seconds)
}
check("passing over the island doesn't open it", !look(0) && !look(0.06) && !look(0.12, island: false, card: false) && !look(0.2))
check("resting on it does", look(0.32) && look(5))
check("it stays open on the card, and through a slip off the edge", look(6, island: false) && look(6.1, island: false, card: false) && look(6.2, island: false) && look(6.5, island: false, card: false))
check("it closes once the pointer has gone", !look(6.8, island: false, card: false))
check("a click is left to macOS until the pointer has gone", !look(7) && look(7.2) && !look(7.3, pressed: true) && !look(9)
      && !look(9.1, island: false, card: false) && !look(9.2) && look(9.4))

let beside = NSRect(x: 1148, y: 1050, width: 16, height: 30)
check("on a monitor, the island is to the left of the marker", IslandMarker.island(marker: beside, learned: nil) == NSRect(x: 1032.5, y: 1050, width: 108, height: 30))
check("or where a card has shown it to be", IslandMarker.island(marker: beside, learned: -120).midX == 1028)
check("the marker only moves if the island was elsewhere", !IslandMarker.isElsewhere(-61.5) && !IslandMarker.isElsewhere(-66) && IslandMarker.isElsewhere(-136))
check("a small camera cutout is an island", NSScreen.isIsland(cutout: 59, width: 1512) && NSScreen.isIsland(cutout: 78, width: 2000))
check("a notch or none isn't, at any scale", !NSScreen.isIsland(cutout: 185, width: 1512) && !NSScreen.isIsland(cutout: 125, width: 1024) && !NSScreen.isIsland(cutout: 0, width: 1920))
var sound = SoundStart()
check("a short sound isn't something playing", !sound.look(playing: true, at: shown) && !sound.look(playing: true, at: shown + 2) && !sound.look(playing: false, at: shown + 3) && !sound.look(playing: true, at: shown + 4))
check("a longer one is, once", sound.look(playing: true, at: shown + 7.5) && !sound.look(playing: true, at: shown + 9))

let risky = RiskyStart(defaults: choices, system: "test")
check("a start that crashed is tried once more, then left out", risky.begin() && risky.begin() && !risky.begin())
check("until macOS changes", RiskyStart(defaults: choices, system: "next").begin())
RiskyStart(defaults: choices, system: "next").survived()
check("surviving resets it", risky.begin())
choices.removePersistentDomain(forName: "local.agentwatch.tests")

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
