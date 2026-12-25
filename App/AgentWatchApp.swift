import ServiceManagement
import SwiftUI
import os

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
    private(set) var outdated = HookInstaller.isOutdated
    private(set) var update: UpdateCheck.Release?
    var checksForUpdates = UserDefaults.standard.object(forKey: "checkForUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(checksForUpdates, forKey: "checkForUpdates")
            if checksForUpdates { checkForUpdate() } else { update = nil }
        }
    }
    @ObservationIgnored private var nextCheck = Date.distantPast
    @ObservationIgnored let notice = UpdateNotice()
    private var listenError: String?
    private var settingsError: String?
    private var activityProblem: String?
    var message: String? { listenError ?? settingsError ?? activityProblem }
    @ObservationIgnored private let activity = ActivityController()
    @ObservationIgnored private let server = HookServer()
    @ObservationIgnored private let island = FallbackIsland()
    @ObservationIgnored private let indicator = IndicatorMonitor()
    @ObservationIgnored private let hover = IslandHover()
    /// A menu bar hider is on, so macOS draws no Live Activities.
    private var restricted = false
    /// Agent Watch's own island is around the camera, where it can cover an app's menus.
    var coversMenus: Bool { restricted || activityProblem != nil }
    @ObservationIgnored private let risky = RiskyStart()
    @ObservationIgnored private var riskyStarted = false
    /// The app whose menus are in the menu bar.
    private(set) var front: (id: String, name: String)?
    var compactInFront = false {
        didSet {
            island.compact = compactInFront
            if let front, CompactApps.contains(front.id) != compactInFront { CompactApps.set(front.id, compactInFront) }
        }
    }
    /// Apple's island can't be pinned open, so while this is on Agent Watch draws the island itself.
    var keepOpen = UserDefaults.standard.object(forKey: "keepOpen") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(keepOpen, forKey: "keepOpen")
            changed(false)
        }
    }
    var openAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard openAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                settingsError = nil
            } catch {
                settingsError = "Couldn't change Open at Login: \(error.localizedDescription)"
            }
            if openAtLogin, SMAppService.mainApp.status == .requiresApproval {
                settingsError = Self.approveLogin
                SMAppService.openSystemSettingsLoginItems()
            }
            // It can also be switched off in System Settings, which wins.
            let actual = SMAppService.mainApp.status == .enabled
            if openAtLogin != actual { openAtLogin = actual }
        }
    }
    private static let approveLogin = "To open Agent Watch at login, turn it on under Login Items in System Settings."
    /// It may have been changed in System Settings since.
    func refreshLogin() {
        let actual = SMAppService.mainApp.status == .enabled
        if openAtLogin != actual { openAtLogin = actual }
        if actual, settingsError == Self.approveLogin { settingsError = nil }
    }
    @ObservationIgnored var review: () -> Void = {}
    @ObservationIgnored private var timer: Timer?

    func start() {
        activity.endLeftovers()
        activity.onProblem = { [weak self] in self?.changed(false) }
        DecisionRouter.shared.decide = { [store] id, allow in store.click(id, allow: allow) }
        island.clearFinished = { [store] in store.clearFinished() }
        island.decide = { [store] id, allow in store.click(id, allow: allow) }
        island.unpin = { [weak self] in self?.keepOpen = false }
        island.open = { [weak self] in self?.open($0) }
        island.review = { [weak self] in self?.review() }
        riskyStarted = risky.begin()
        if riskyStarted {
            MenuBarRestrictionObserve { [weak self] restricted in
                MainActor.assumeIsolated {
                    self?.restricted = restricted
                    self?.updateIsland()
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.survivedStart()
            }
        }
        indicator.onChange = { [weak self] in
            self?.island.indicator = $0
            self?.hover.indicator = $0
        }
        hover.onOpen = { [activity] in activity.open() }
        hover.onClose = { [activity] now in now ? activity.shut() : activity.leave() }
        hover.onMoved = { [activity] in activity.renew() }
        indicator.start()
        noticeFront(NSWorkspace.shared.menuBarOwningApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.noticeFront(app) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.keepOpen == true { self?.changed(false) } }
        }
        store.onChange = { [weak self] alert in self?.changed(alert) }
        do {
            try HookInstaller.prepare()
            store.restore(from: HookInstaller.sessions)
            try server.start(path: HookInstaller.socket) { [store] connection, event, pid in
                MainActor.assumeIsolated { store.handle(event, pid: pid, from: connection) }
            }
        } catch {
            listenError = "Agent Watch can't listen for Claude Code: \(error.localizedDescription)"
        }
        timer = .scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.prune()
                self?.checkForUpdate()
            }
        }
    }

    private func survivedStart() {
        if riskyStarted { risky.survived() }
        riskyStarted = false
    }

    private func checkForUpdate() {
        guard checksForUpdates, Date() > nextCheck else { return }
        nextCheck = Date() + 86400
        Task { [weak self] in
            do {
                let found = try await UpdateCheck.newer()
                guard let self, checksForUpdates else { return }
                update = found
                await notice.tell(found)
            } catch {
                // Probably offline, so try again sooner.
                self?.nextCheck = Date() + 3600
            }
        }
    }

    private func noticeFront(_ app: NSRunningApplication?) {
        // Apps without a Dock icon, such as this one, leave the other app's menus where they are.
        guard let app, app.activationPolicy == .regular, let id = app.bundleIdentifier else { return }
        front = (id, app.localizedName ?? "This App")
        compactInFront = CompactApps.contains(id)
    }

    /// Brings forward the app a session runs in, or this app's window if that can't be found.
    /// A finished session has then been seen, unless there was nowhere to go.
    func open(_ sessionID: String) {
        guard let session = store.sessions.first(where: { $0.id == sessionID }) else { return review() }
        let found = !session.ended && SessionOpener.open(pid: session.pid)
        if !found { review() }
        if found || session.ended { store.clearFinished(sessionID) }
    }

    func connect() { edit { try HookInstaller.install() } }
    func disconnect() { edit { try HookInstaller.uninstall() } }

    private func edit(_ work: () throws -> Void) {
        do { try work(); settingsError = nil } catch { settingsError = error.localizedDescription }
        refreshConnection()
    }

    private func refreshConnection() {
        connected = HookInstaller.isInstalled
        outdated = HookInstaller.isOutdated
    }

    /// For people who set CLAUDE_CONFIG_DIR.
    func chooseClaudeFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.showsHiddenFiles) = (true, false, true)
        panel.directoryURL = HookInstaller.settings.deletingLastPathComponent()
        panel.message = "Choose the folder Claude Code keeps its settings in. That's .claude in your home folder, unless you set CLAUDE_CONFIG_DIR."
        panel.prompt = "Use Folder"
        NSApp.activate()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        HookInstaller.use(folder: folder)
        settingsError = nil
        refreshConnection()
        review()
    }

    private func changed(_ alert: Bool) {
        // When Agent Watch draws the island, Apple's alert would be hidden or in the way, so only play a sound.
        let ours = drawsIsland
        activity.sync(store, alert: alert && !ours, reserve: staysOpen)
        if alert && ours { NSSound(named: "Glass")?.play() }
        if activityProblem != activity.problem { activityProblem = activity.problem }
        updateIsland()
    }

    private func updateIsland() {
        island.show(drawsIsland ? activity.current : nil, pinned: staysOpen,
                    detached: staysOpen && !restricted && activity.problem == nil)
        hover.watch(drawsIsland ? nil : activity.current)
    }

    private var drawsIsland: Bool { staysOpen || restricted || activity.problem != nil }

    /// On a monitor the card would cover other windows for good, so macOS's island is used there, which opens on hover.
    private var staysOpen: Bool { keepOpen && NSScreen.screens.contains { $0.auxiliaryTopLeftArea != nil } }

    func close() async {
        store.save()
        survivedStart()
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
        model.notice.start()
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

    func application(_ application: NSApplication, open urls: [URL]) {
        switch AppLink(urls.first) {
        case .open(let id): model.open(id)
        case .clear:
            model.store.clearFinished()
            // Opening a link made this app the active one, so go back to the one before.
            if window?.isVisible != true { NSApp.hide(nil); NSApp.unhideWithoutActivation() }
        case .show: show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // To run the Allow and Deny buttons, macOS's linkd reopens the app, which nobody should notice.
        let sender = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        var path = [CChar](repeating: 0, count: 4096)
        if let sender { proc_pidpath(sender, &path, UInt32(path.count)) }
        let program = String(cString: path)
        Logger(subsystem: "local.agentwatch", category: "app").notice("Reopened by \(program, privacy: .public)")
        if program != "/usr/libexec/linkd" { show() }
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
