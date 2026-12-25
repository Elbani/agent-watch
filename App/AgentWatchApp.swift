import SwiftUI

@main
struct AgentWatchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            ContentView(model: delegate.model)
        } label: {
            Image(systemName: delegate.model.store.requests.isEmpty ? "terminal" : "hand.raised.fill")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor @Observable
final class AppModel {
    let store = SessionStore()
    private(set) var connected = HookInstaller.isInstalled
    private var listenError: String?
    private var settingsError: String?
    private var activityProblem: String?
    var message: String? { listenError ?? settingsError ?? activityProblem }
    @ObservationIgnored private let activity = ActivityController()
    @ObservationIgnored private let server = HookServer()
    @ObservationIgnored private let island = FallbackIsland()
    @ObservationIgnored private var restricted = false
    /// Apple's island can't be pinned open, so while this is on Agent Watch draws the island itself.
    var keepOpen = UserDefaults.standard.object(forKey: "keepOpen") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepOpen, forKey: "keepOpen")
            changed(false)
        }
    }
    @ObservationIgnored var review: () -> Void = {}
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var expiry: Timer?

    func start() {
        activity.endLeftovers()
        DecisionRouter.shared.decide = { [store] id, allow in store.click(id, allow: allow) }
        island.decide = { [store] id, allow in store.click(id, allow: allow) }
        island.unpin = { [weak self] in self?.keepOpen = false }
        island.open = { [weak self] in self?.open($0) }
        island.review = { [weak self] in self?.review() }
        MenuBarRestrictionObserve { [weak self] restricted in
            MainActor.assumeIsolated {
                self?.restricted = restricted
                self?.updateIsland()
            }
        }
        store.onChange = { [weak self] alert in self?.changed(alert) }
        do {
            try HookInstaller.prepare()
            try server.start(path: HookInstaller.socket) { [store] connection, event, pid in
                MainActor.assumeIsolated { store.handle(event, pid: pid, from: connection) }
            }
        } catch {
            listenError = "Agent Watch can't listen for Claude Code: \(error.localizedDescription)"
        }
        timer = .scheduledTimer(withTimeInterval: 15, repeats: true) { [store] _ in
            MainActor.assumeIsolated { store.prune() }
        }
    }

    /// Brings forward the app a session runs in, or this app's window if that can't be found.
    func open(_ sessionID: String) {
        if !SessionOpener.open(pid: store.sessions.first { $0.id == sessionID }?.pid) { review() }
    }

    func connect() { edit { try HookInstaller.install() } }
    func disconnect() { edit { try HookInstaller.uninstall() } }

    private func edit(_ work: () throws -> Void) {
        do { try work(); settingsError = nil } catch { settingsError = error.localizedDescription }
        connected = HookInstaller.isInstalled
    }

    private func changed(_ alert: Bool) {
        // When Agent Watch draws the island, Apple's alert would be hidden or in the way, so only play a sound.
        let ours = drawsIsland
        activity.sync(store, alert: alert && !ours, reserve: keepOpen)
        if alert && ours { NSSound(named: "Glass")?.play() }
        if activityProblem != activity.problem { activityProblem = activity.problem }
        updateIsland()
        expiry?.invalidate()
        expiry = activity.expires.map { date in
            .scheduledTimer(withTimeInterval: max(0, date.timeIntervalSinceNow) + 0.1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed(false) }
            }
        }
    }

    private func updateIsland() {
        island.show(drawsIsland ? activity.current : nil, pinned: keepOpen,
                    detached: keepOpen && !restricted && activity.problem == nil)
    }

    private var drawsIsland: Bool { keepOpen || restricted || activity.problem != nil }

    func close() async {
        island.show(nil)
        await activity.close()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
        guard twins.count < 2 else { return NSApp.terminate(nil) }
        model.review = { [weak self] in self?.show() }
        model.start()
        if !model.connected { show() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var replied = false
        func quit() { if !replied { replied = true; sender.reply(toApplicationShouldTerminate: true) } }
        Task { await model.close(); quit() }
        Task { try? await Task.sleep(for: .seconds(2)); quit() }  // never hold up a logout
        return .terminateLater
    }

    /// agentwatch://show opens the window, agentwatch://open?session=ID the app that session runs in.
    /// A link can never approve anything.
    func application(_ application: NSApplication, open urls: [URL]) {
        let link = urls.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        if link?.host == "open", let id = link?.queryItems?.first(where: { $0.name == "session" })?.value {
            model.open(id)
        } else {
            show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    private func show() {
        if window == nil {
            let controller = NSHostingController(rootView: ScrollView { ContentView(model: model) })
            controller.sizingOptions = []  // sizing the window to its content sends AppKit into a layout loop
            let w = NSWindow(contentViewController: controller)
            w.title = "Agent Watch"
            w.styleMask = [.titled, .closable, .resizable]
            w.setContentSize(NSSize(width: 420, height: 420))
            w.contentMinSize = NSSize(width: 420, height: 240)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
