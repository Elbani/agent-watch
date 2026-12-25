import SwiftUI

struct ContentView: View {
    let model: AppModel
    @State private var confirmingConnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent Watch").font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu {
                    Toggle("Keep Island Open", isOn: Bindable(model).keepOpen)
                    if model.coversMenus, let front = model.front { Toggle("Only a Ring in \(front.name)", isOn: Bindable(model).compactInFront) }
                    Toggle("Open at Login", isOn: Bindable(model).openAtLogin)
                    Toggle("Check for Updates", isOn: Bindable(model).checksForUpdates)
                    Button("Claude Settings Folder…") { model.chooseClaudeFolder() }
                    Divider()
                    if model.store.listed.contains(where: { $0.status.isOver }) {
                        Button("Clear Finished from Island") { model.store.clearFinished() }
                    }
                    if model.connected { Button("Disconnect Claude Code") { model.disconnect() } }
                    Button("Quit Agent Watch") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options")
            }

            if let update = model.update {
                Link(destination: update.page) {
                    Label("Version \(update.version) is available", systemImage: "arrow.down.circle.fill").font(.system(size: 12, weight: .medium))
                }
            }

            ForEach(model.store.requests) { RequestCard(request: $0, store: model.store) }

            if model.store.sessions.isEmpty {
                empty
            } else {
                VStack(spacing: 0) {
                    let sessions = model.store.sorted
                    ForEach(sessions) { session in
                        if session.id != sessions.first?.id { Divider().padding(.leading, 50) }
                        Button { model.open(session.id) } label: { SessionRow(row: model.store.row(for: session)).padding(10).contentShape(.rect) }
                            .buttonStyle(PressStyle()).help(session.folder)
                    }
                }
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
                if !model.connected { connect }
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { model.refreshLogin() }
        .alert(model.outdated ? "Update the hooks in Claude Code?" : "Add hooks to Claude Code?", isPresented: $confirmingConnect) {
            Button(model.outdated ? "Update Hooks" : "Add Hooks") { model.connect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.outdated ? "This version also notices forms and network prompts. It edits \(HookInstaller.settingsName), for sessions you start from now on."
                 : "This edits \(HookInstaller.settingsName) and saves a backup beside it. Sessions you start from now on will report to Agent Watch.")
        }
    }

    private var connect: some View {
        Button { confirmingConnect = true } label: { PillLabel(title: model.outdated ? "Update Connection" : "Connect Claude Code", prominent: true) }
            .buttonStyle(PressStyle())
    }

    private var empty: some View {
        VStack(spacing: 6) {
            StatusTile(symbol: "terminal.fill", status: .working, size: 44).padding(.bottom, 4)
            Text("No Claude Code sessions").font(.system(size: 14, weight: .semibold))
            Text(model.connected ? "Start Claude Code on this Mac and it will show up here."
                                 : "Connect Claude Code to see your sessions here.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !model.connected { connect.padding(.top, 8) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16)
    }
}

private struct RequestCard: View {
    let request: PermissionRequest
    let store: SessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                StatusTile(symbol: request.summary.symbol, status: .waiting,
                           app: store.sessions.first { $0.id == request.sessionID }?.app, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.project).font(.system(size: 14, weight: .semibold))
                    Text(request.summary.title).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .vertical) {
                CodeBox(text: request.summary.full)
                ScrollView { CodeBox(text: request.summary.full) }
            }
            .textSelection(.enabled).frame(maxHeight: 240)
            HStack(spacing: 8) {
                Button { store.click(request.id, allow: false) } label: { PillLabel(title: "Deny") }
                Button { store.click(request.id, allow: true) } label: { PillLabel(title: "Allow Once", prominent: true) }
            }
            .buttonStyle(PressStyle())
            Button("Answer in Terminal Instead") { store.leaveToTerminal(request.id) }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
    }
}
