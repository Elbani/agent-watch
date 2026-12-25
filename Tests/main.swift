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
    let folder = "/Users/me/Library/Application Support/Claude/scratch-workspaces/a/b/scratch-2026-12-25-025722"
    let (p, _) = send(["session_id": "h", "cwd": folder, "transcript_path": transcript.path, "hook_event_name": "UserPromptSubmit"])
    spin { !p.isRunning && store.sessions.contains { $0.id == "h" } }
    check("a chat without a project shows its title", store.sessions.first { $0.id == "h" }?.name == "Soda prices")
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

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
