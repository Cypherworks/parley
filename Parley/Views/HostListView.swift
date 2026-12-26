import SwiftUI

struct HostListView: View {
    @Environment(HostStore.self) private var hosts
    @Environment(DeviceKeyStore.self) private var keys
    @Environment(HostKeyPrompter.self) private var prompter
    @Environment(SessionStore.self) private var sessions
    @State private var editing: Host?
    @State private var showingKey = false
    /// Servers being deleted, whose Claude Code is being stopped first.
    @State private var stopping: Set<Host.ID> = []
    @State private var stillRunning: Host?
    @State private var path: [Host.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(hosts.hosts) { host in
                    NavigationLink(value: host.id) {
                        HostRow(host: host, session: sessions.existing(host.id), isStopping: stopping.contains(host.id))
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash") { Task { await delete(host) } }
                            .tint(.red)
                        Button("Edit", systemImage: "pencil") { editing = host }
                            .tint(.gray)
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = host }
                    }
                }
            }
            .overlay {
                if hosts.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("No Servers", systemImage: "server.rack")
                    } description: {
                        Text("Add a server you reach over SSH, then chat with Claude Code running there.")
                    } actions: {
                        Button("Add Server") { editing = Host() }
                            .buttonStyle(.parleyGlassProminent)
                    }
                }
            }
            .navigationTitle("Parley")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("This Device's Key", systemImage: "key") { showingKey = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Server", systemImage: "plus") { editing = Host() }
                }
            }
            .navigationDestination(for: Host.ID.self) { id in
                if let host = hosts.host(id) {
                    ChatView(session: sessions.session(for: host, store: hosts, keys: keys, prompter: prompter))
                }
            }
            .sheet(item: $editing) { host in
                HostEditorView(host: host)
            }
            .sheet(isPresented: $showingKey) {
                DeviceKeyView()
            }
            .alert(
                "Claude Code May Still Be Running",
                isPresented: Binding(get: { stillRunning != nil }, set: { if !$0 { stillRunning = nil } }),
                presenting: stillRunning
            ) { host in
                Button("Delete Anyway", role: .destructive) { Task { await forget(host) } }
                Button("Cancel", role: .cancel) {}
            } message: { host in
                Text("Parley couldn't stop it on \(host.displayName). If you delete the server, Parley can't stop it later.")
            }
        }
    }

    /// Stops Claude Code on the server before forgetting how to reach it.
    private func delete(_ host: Host) async {
        guard stopping.insert(host.id).inserted else { return }
        defer { stopping.remove(host.id) }
        do {
            try await sessions.session(for: host, store: hosts, keys: keys, prompter: prompter).stopOnServer()
            await forget(host)
        } catch {
            stillRunning = host
        }
    }

    private func forget(_ host: Host) async {
        await sessions.remove(host.id)
        hosts.delete(host.id)
    }
}

private struct HostRow: View {
    let host: Host
    let session: ChatSession?
    let isStopping: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName).font(.headline)
                Text("\(host.username)@\(host.hostname) · \(host.directory)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if isStopping {
                ProgressView()
            } else if let session {
                switch session.phase {
                case .connected:
                    Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.green)
                        .accessibilityLabel("Connected")
                case .connecting:
                    ProgressView()
                default:
                    EmptyView()
                }
            }
        }
        .padding(.vertical, 4)
    }
}
