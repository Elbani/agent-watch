// Run with ./test.sh. Exercises the real server, hook script and installer, without the UI.
import Foundation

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
func send(_ event: [String: Any], wait: String = "5") -> (Process, Pipe) {
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = URL(filePath: hook); p.arguments = [wait]
    p.standardInput = input; p.standardOutput = output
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
        @MainActor func shown(_ later: TimeInterval) -> [String] {
            store.recent(at: Date() + later).map(\.id).filter { ["idle", "over", "busy"].contains($0) }
        }
        tell("idle", "SessionStart")
        check("an unused session isn't listed", !store.sessions.contains { $0.id == "idle" })
        tell("over", "UserPromptSubmit"); tell("over", "Stop"); tell("busy", "UserPromptSubmit")
        spin(0.2) { false }
        check("a session that just finished stays in the island", shown(0) == ["busy", "over"])
        check("then it goes, even while another works", shown(SessionStore.linger + 1) == ["busy"])
        check("the full list keeps every open session", ["over", "busy"].allSatisfy { id in store.sorted.contains { $0.id == id } })
        ["idle", "over", "busy"].forEach { tell($0, "SessionEnd") }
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

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
