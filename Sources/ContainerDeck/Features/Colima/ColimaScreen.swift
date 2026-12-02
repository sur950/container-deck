import SwiftUI
import DeckCore

/// Colima: a Docker engine in a Linux VM. Shows its VM, containers, images, volumes and networks.
/// Apple's container service has its own screens. This one only talks to Colima.
struct ColimaScreen: View {
    @Environment(AppState.self) private var state
    @State private var store = ColimaStore()
    @State private var search = ""
    @State private var sheet: ColimaSheet?
    @State private var confirm: ColimaConfirm?

    var body: some View {
        content
            .navigationTitle("Colima")
            .toolbar { toolbarContent }
            .task { await store.reload() }
            // The banner at the top of the window hides while a Colima VM runs.
            .onChange(of: store.isRunning) { _, running in state.colimaRunning = running }
            .autoRefresh { if !store.isBusy { await store.reload() } }
            .sheet(item: $sheet) { item in
                sheetView(item)
                    .environment(state)
            }
            .confirmationDialog(confirm?.title ?? "", isPresented: confirmShown, titleVisibility: .visible, presenting: confirm) { item in
                confirmActions(item)
            } message: { item in
                Text(item.message)
            }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let busy = store.busyText {
            LoadingView(busy, style: .logo)
        } else if !store.hasLoaded {
            LoadingView("Looking for Colima", style: .logo)
        } else if !store.isInstalled {
            notInstalled
        } else if store.profiles.isEmpty {
            EmptyState(
                icon: .colima,
                title: "No Colima VM yet",
                message: "Start one to run Docker containers. The first start downloads a small Linux image.",
                actionTitle: "Start Colima"
            ) {
                sheet = .start
            }
        } else {
            VStack(spacing: 0) {
                tabBar
                Divider()
                tabContent
            }
        }
    }

    private var notInstalled: some View {
        EmptyState(
            icon: .colima,
            title: "Colima is not installed",
            message: store.canInstall
                ? "Colima runs Docker containers in a Linux VM. Container Deck installs it with Homebrew, together with docker, docker compose and buildx."
                : "Colima needs Homebrew. Install Homebrew from brew.sh, then come back.",
            actionTitle: store.canInstall ? "Install Colima" : nil
        ) {
            run { try await store.install() }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 12) {
            Picker("Section", selection: $store.tab) {
                ForEach(ColimaTab.allCases) { tab in Text(tab.title).tag(tab) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 460)
            Spacer()
            if let profile = store.profile {
                StateChip(profile: profile)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var tabContent: some View {
        if store.tab == .overview {
            ColimaOverview(store: store, resizeVM: { sheet = .resize }, ask: { confirm = $0 }, cleanUp: askCleanEverything)
        } else if !store.canReadResources {
            EmptyState(
                icon: .colima,
                title: "\(store.profile?.title ?? "Colima") is stopped",
                message: store.profile?.hasDockerSocket == false
                    ? "This VM uses the \(store.profile?.runtime ?? "other") runtime, which has no Docker socket to read."
                    : "Start the VM to see its \(store.tab.title.lowercased()).",
                actionTitle: store.profile?.hasDockerSocket == false ? nil : "Start"
            ) {
                run { try await store.start() }
            }
        } else {
            switch store.tab {
            case .containers: ColimaContainersTab(store: store, search: search, sheet: $sheet, confirm: $confirm, run: run, askPrune: askPrune)
            case .images: ColimaImagesTab(store: store, search: search, sheet: $sheet, confirm: $confirm, run: run, askPrune: askPrune)
            case .volumes: ColimaVolumesTab(store: store, search: search, sheet: $sheet, confirm: $confirm, run: run, askPrune: askPrune)
            case .networks: ColimaNetworksTab(store: store, search: search, sheet: $sheet, confirm: $confirm, run: run, askPrune: askPrune)
            case .overview: EmptyView()
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if store.profiles.count > 1 {
                Picker("VM", selection: $store.selectedName) {
                    ForEach(store.profiles) { profile in Text(profile.title).tag(profile.name) }
                }
                .onChange(of: store.selectedName) { _, _ in Task { await store.loadResources() } }
            }
            if store.isInstalled, let profile = store.profile {
                if profile.isRunning {
                    Button { run { try await store.restart() } } label: { DeckLabel("Restart", icon: .restart) }
                        .help("Restart the VM")
                    Button { run { try await store.stop() } } label: { DeckLabel("Stop", icon: .stop) }
                        .help("Stop the VM. Containers stop with it.")
                } else {
                    Button { run { try await store.start() } } label: { DeckLabel("Start", icon: .play) }
                        .help("Start the VM")
                }
            }
            if store.canReadResources {
                Menu {
                    ForEach(ColimaPruneKind.allCases) { kind in
                        Button(kind.action) { askPrune(kind) }
                    }
                    Divider()
                    Button("Clean Up Everything…") { askCleanEverything() }
                } label: {
                    DeckLabel("Clean Up", icon: .prune)
                }
                .help("Remove what nothing uses")
                .disabled(store.isBusy)
            }
            RefreshButton(help: "Refresh Colima", isBusy: store.isLoading) { await store.reload() }
        }
    }

    // MARK: Helpers

    private var confirmShown: Binding<Bool> {
        Binding(get: { confirm != nil }, set: { shown in if !shown { confirm = nil } })
    }

    @ViewBuilder
    private func confirmActions(_ item: ColimaConfirm) -> some View {
        ForEach(item.buttons) { button in
            Button(button.title, role: button.destructive ? .destructive : nil) {
                run(button.action)
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder
    private func sheetView(_ item: ColimaSheet) -> some View {
        switch item {
        case .start:
            ColimaStartSheet { settings in try await store.start(settings: settings) }
        case .resize:
            if let profile = store.profile {
                ColimaResizeSheet(profile: profile) { settings in try await store.resize(to: settings) }
            }
        case .pull:
            ColimaNameSheet(title: "Pull Image", subtitle: "Downloads an image into Colima.", icon: .pull, prompt: "nginx:alpine", action: "Pull") { name in
                try await store.pull(name)
            }
        case .createVolume:
            ColimaNameSheet(title: "Create Volume", subtitle: "A named volume that containers can share.", icon: .volumes, prompt: "data", action: "Create") { name in
                try await store.createVolume(name)
            }
        case .createNetwork:
            ColimaNameSheet(title: "Create Network", subtitle: "Containers on the same network can reach each other.", icon: .networks, prompt: "backend", action: "Create") { name in
                try await store.createNetwork(name)
            }
        case .logs(let container):
            ColimaLogsSheet(container: container, load: { try await store.logs(of: container) })
        }
    }

    /// Asks first, then removes one kind of unused thing and says what was freed.
    func askPrune(_ kind: ColimaPruneKind) {
        confirm = ColimaConfirm(
            title: "\(kind.action)?",
            message: kind.warning,
            buttons: [.init(title: kind.action) {
                let result = try await store.prune(kind)
                state.showToast(result.message, style: .success)
            }]
        )
    }

    func askCleanEverything() {
        confirm = ColimaConfirm(
            title: "Clean up everything?",
            message: "Removes stopped containers, unused networks, images and volumes, and the build cache. Running containers and what they use stay. Data in unused volumes is lost for good.",
            buttons: [.init(title: "Clean Up Everything") {
                let result = try await store.pruneEverything()
                state.showToast(result.message, style: .success)
            }]
        )
    }

    /// Runs an action and reports a failure the same way every other screen does.
    func run(_ job: @escaping () async throws -> Void) {
        Task {
            do { try await job() } catch { state.showError(error) }
        }
    }
}

enum ColimaSheet: Identifiable {
    case start, resize, pull, createVolume, createNetwork
    case logs(ColimaContainer)

    var id: String {
        switch self {
        case .start: return "start"
        case .resize: return "resize"
        case .pull: return "pull"
        case .createVolume: return "createVolume"
        case .createNetwork: return "createNetwork"
        case .logs(let container): return "logs-\(container.id)"
        }
    }
}

struct ColimaConfirm {
    struct Button: Identifiable {
        var id: String { title }
        var title: String
        var destructive = true
        var action: () async throws -> Void
    }

    var title: String
    var message: String
    var buttons: [Button]
}

/// Dot and word for the VM state, beside the tabs.
private struct StateChip: View {
    let profile: ColimaProfile

    var body: some View {
        HStack(spacing: 8) {
            Pill(profile.isRunning ? "Running" : profile.status, tint: profile.isRunning ? DS.running : DS.stopped)
            Text("\(profile.cpus) CPU, \(ByteCountFormatter.string(fromByteCount: Int64(profile.memoryBytes), countStyle: .binary)) memory")
                .font(.caption)
                .foregroundStyle(DS.textSecondary)
        }
    }
}

// MARK: - Overview

private struct ColimaOverview: View {
    let store: ColimaStore
    let resizeVM: () -> Void
    let ask: (ColimaConfirm) -> Void
    let cleanUp: () -> Void
    @Environment(AppState.self) private var state

    var body: some View {
        DeckPage {
            if let profile = store.profile {
                Card(profile.title, icon: .colima) {
                    VStack(alignment: .leading, spacing: 10) {
                        KeyValueRow("Status") { Pill(profile.isRunning ? "Running" : profile.status, tint: profile.isRunning ? DS.running : DS.stopped) }
                        KeyValueRow("Runtime") { Text(profile.runtime) }
                        KeyValueRow("CPUs") { Text("\(profile.cpus)") }
                        KeyValueRow("Memory") { Text(ByteCountFormatter.string(fromByteCount: Int64(profile.memoryBytes), countStyle: .binary)) }
                        KeyValueRow("Disk") { Text(ByteCountFormatter.string(fromByteCount: Int64(profile.diskBytes), countStyle: .binary)) }
                        KeyValueRow("Architecture") { Text(profile.arch) }
                        HStack {
                            Spacer()
                            Button { resizeVM() } label: { DeckLabel("Resize…", icon: .edit) }
                                .help("Change CPUs, memory and disk. The VM restarts.")
                                .disabled(store.isBusy || !profile.hasDockerSocket)
                        }
                        if profile.hasDockerSocket {
                            KeyValueRow("Docker socket") {
                                Text(profile.socketPath(home: NSHomeDirectory()).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(.callout.monospaced())
                                    .textSelection(.enabled)
                            }
                            KeyValueRow("Docker context") { Text(profile.dockerContext).font(.callout.monospaced()) }
                        }
                    }
                }
                if store.canReadResources {
                    HStack(spacing: 14) {
                        MetricTile(title: "Containers", value: "\(store.containers.filter(\.isRunning).count)", subtitle: "of \(store.containers.count) running", icon: .containers)
                        MetricTile(title: "Images", value: "\(store.images.count)", icon: .images)
                        MetricTile(title: "Volumes", value: "\(store.volumes.count)", icon: .volumes)
                        MetricTile(title: "Networks", value: "\(store.networks.count)", icon: .networks)
                    }
                }
            }
            if store.canReadResources {
                Card("Disk space", icon: .disk) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Remove what nothing uses: stopped containers, unused networks, images and volumes, and the build cache.")
                            .font(.callout)
                            .foregroundStyle(DS.textSecondary)
                        HStack {
                            Button { cleanUp() } label: { DeckLabel("Clean Up Everything…", icon: .prune) }
                                .disabled(store.isBusy)
                            Spacer()
                            CommandHint("docker system prune -a --volumes")
                                .frame(maxWidth: 360)
                        }
                    }
                }
            }
            Card("Colima", icon: .settings) {
                VStack(alignment: .leading, spacing: 10) {
                    KeyValueRow("Version") { Text(store.version ?? "Unknown") }
                    KeyValueRow("Installed at") {
                        Text(store.client.colimaPath ?? "").font(.callout.monospaced()).textSelection(.enabled)
                    }
                    HStack {
                        Button {
                            Task { await update() }
                        } label: { DeckLabel("Update", icon: .download) }
                        .help("Runs brew upgrade colima")
                        .disabled(store.isBusy || !store.canInstall)
                        Spacer()
                        Button(role: .destructive) {
                            ask(uninstallConfirm)
                        } label: { DeckLabel("Uninstall…", icon: .trash) }
                    }
                }
            }
            CommandHint("colima status")
        }
    }

    private func update() async {
        do {
            try await store.upgrade()
            state.showToast("Colima is up to date", style: .success)
        } catch {
            state.showError(error)
        }
    }

    private var uninstallConfirm: ColimaConfirm {
        ColimaConfirm(
            title: "Uninstall Colima?",
            message: "Keeping the VMs lets you reinstall later and find your images and volumes again. Deleting them frees the disk space.",
            buttons: [
                .init(title: "Uninstall and Keep VMs", destructive: false) { try await store.uninstall(deleteVMs: false) },
                .init(title: "Uninstall and Delete VMs") { try await store.uninstall(deleteVMs: true) }
            ]
        )
    }
}

// MARK: - Containers

private struct ColimaContainersTab: View {
    let store: ColimaStore
    let search: String
    @Binding var sheet: ColimaSheet?
    @Binding var confirm: ColimaConfirm?
    let run: (@escaping () async throws -> Void) -> Void
    let askPrune: (ColimaPruneKind) -> Void
    @State private var selection: ColimaContainer.ID?
    @State private var sortOrder = [KeyPathComparator(\ColimaContainer.name)]

    private var visible: [ColimaContainer] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = query.isEmpty ? store.containers : store.containers.filter {
            $0.name.lowercased().contains(query) || $0.image.lowercased().contains(query) || ($0.composeProject ?? "").lowercased().contains(query)
        }
        return list.sorted(using: sortOrder)
    }

    private var selected: ColimaContainer? { store.containers.first { $0.id == selection } }

    var body: some View {
        if store.containers.isEmpty {
            EmptyState(icon: .containers, title: "No containers", message: "Run one with docker run or docker compose up. It shows up here.")
        } else {
            VStack(spacing: 0) {
                Table(visible, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Name", value: \.name) { container in
                        HStack(spacing: 8) {
                            DeckIcon(.containers, size: 14, color: container.isRunning ? DS.accent : DS.textSecondary)
                            Text(container.name).fontWeight(.medium)
                            if let project = container.composeProject { Pill(project, tint: DS.stopped) }
                        }
                    }
                    .width(min: 160, ideal: 240)
                    TableColumn("Image", value: \.image) { container in
                        Text(container.image).deckRowText(.primary).lineLimit(1)
                    }
                    .width(min: 120, ideal: 180)
                    TableColumn("State") { container in
                        Pill(container.state.title, tint: tint(container.state))
                    }
                    .width(min: 80, ideal: 100)
                    TableColumn("Ports") { container in
                        Text(container.ports.isEmpty ? "None" : container.ports.map(\.text).joined(separator: ", "))
                            .font(.callout.monospaced())
                            .deckRowText(container.ports.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                    }
                    .width(min: 100, ideal: 180)
                    TableColumn("Status", value: \.status) { container in
                        Text(container.status).deckSecondaryText().lineLimit(1)
                    }
                    .width(min: 100, ideal: 160)
                }
                .contextMenu(forSelectionType: ColimaContainer.ID.self) { ids in
                    if let id = ids.first, let container = store.containers.first(where: { $0.id == id }) { menu(container) }
                }
                ListStatusBar(statusText) {
                    Button { askPrune(.containers) } label: { DeckLabel("Remove Stopped", icon: .prune) }.controlSize(.small)
                    if let container = selected {
                        controls(container)
                    } else {
                        CommandHint("docker ps -a")
                            .fixedSize()
                    }
                }
            }
        }
    }

    private var statusText: String {
        let running = store.containers.filter(\.isRunning).count
        return "\(store.containers.count) containers, \(running) running"
    }

    private func tint(_ state: ColimaRunState) -> Color {
        switch state {
        case .running: return DS.running
        case .paused, .restarting: return DS.warning
        default: return DS.stopped
        }
    }

    @ViewBuilder
    private func controls(_ container: ColimaContainer) -> some View {
        if container.isRunning {
            Button { act(.stop, container) } label: { DeckLabel("Stop", icon: .stop) }.controlSize(.small)
            Button { act(.restart, container) } label: { DeckLabel("Restart", icon: .restart) }.controlSize(.small)
        } else {
            Button { act(.start, container) } label: { DeckLabel("Start", icon: .play) }.controlSize(.small)
        }
        Button { sheet = .logs(container) } label: { DeckLabel("Logs", icon: .logs) }.controlSize(.small)
        Button(role: .destructive) { askRemove(container) } label: { DeckLabel("Remove", icon: .trash) }.controlSize(.small)
    }

    @ViewBuilder
    private func menu(_ container: ColimaContainer) -> some View {
        if container.isRunning {
            Button { act(.stop, container) } label: { DeckLabel("Stop", icon: .stop) }
            Button { act(.restart, container) } label: { DeckLabel("Restart", icon: .restart) }
            Button { act(.pause, container) } label: { DeckLabel("Pause", icon: .stop) }
        } else {
            Button { act(.start, container) } label: { DeckLabel("Start", icon: .play) }
        }
        Button { sheet = .logs(container) } label: { DeckLabel("Logs", icon: .logs) }
        Divider()
        Button { ResourceUsage.copyToPasteboard(container.id) } label: { DeckLabel("Copy ID", icon: .copy) }
        Button { ResourceUsage.copyToPasteboard(container.name) } label: { DeckLabel("Copy Name", icon: .copy) }
        Divider()
        Button(role: .destructive) { askRemove(container) } label: { DeckLabel("Remove…", icon: .trash) }
    }

    private func act(_ action: ColimaContainerAction, _ container: ColimaContainer) {
        run { try await store.perform(action, on: container) }
    }

    private func askRemove(_ container: ColimaContainer) {
        confirm = ColimaConfirm(
            title: "Remove \(container.name)?",
            message: container.isRunning ? "It is running. It stops first, and its writable layer is lost." : "Its writable layer is lost. Volumes stay.",
            buttons: [.init(title: "Remove") { try await store.remove(container, force: container.isRunning) }]
        )
    }
}

// MARK: - Images

private struct ColimaImagesTab: View {
    let store: ColimaStore
    let search: String
    @Binding var sheet: ColimaSheet?
    @Binding var confirm: ColimaConfirm?
    let run: (@escaping () async throws -> Void) -> Void
    let askPrune: (ColimaPruneKind) -> Void
    @State private var selection: ColimaImageRow.ID?
    @State private var sortOrder = [KeyPathComparator(\ColimaImageRow.reference)]

    private var visible: [ColimaImageRow] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = query.isEmpty ? store.images : store.images.filter { $0.reference.lowercased().contains(query) || $0.shortID.contains(query) }
        return list.sorted(using: sortOrder)
    }

    private var selected: ColimaImageRow? { store.images.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            if store.images.isEmpty {
                EmptyState(icon: .images, title: "No images", message: "Pull one, or run a container and Docker pulls it for you.", actionTitle: "Pull Image") {
                    sheet = .pull
                }
            } else {
                Table(visible, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Image", value: \.reference) { image in
                        HStack(spacing: 8) {
                            DeckIcon(.images, size: 14, color: DS.accent)
                            Text(image.reference).fontWeight(.medium)
                        }
                    }
                    .width(min: 180, ideal: 300)
                    TableColumn("ID", value: \.shortID) { image in
                        Text(image.shortID).font(.callout.monospaced()).deckSecondaryText()
                    }
                    .width(min: 100, ideal: 120)
                    TableColumn("Size", value: \.sizeBytes) { image in
                        Text(ByteCountFormatter.string(fromByteCount: Int64(image.sizeBytes), countStyle: .file)).deckRowText(.primary)
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Created") { image in
                        Text(image.createdAt.map { $0.formatted(.relative(presentation: .named)) } ?? "").deckSecondaryText()
                    }
                    .width(min: 90, ideal: 130)
                }
                .contextMenu(forSelectionType: ColimaImageRow.ID.self) { ids in
                    if let id = ids.first, let image = store.images.first(where: { $0.id == id }) {
                        Button { ResourceUsage.copyToPasteboard(image.reference) } label: { DeckLabel("Copy Name", icon: .copy) }
                        Divider()
                        Button(role: .destructive) { askRemove(image) } label: { DeckLabel("Remove…", icon: .trash) }
                    }
                }
            }
            ListStatusBar("\(store.images.count) images") {
                Button { askPrune(.images) } label: { DeckLabel("Remove Unused", icon: .prune) }.controlSize(.small)
                Button { sheet = .pull } label: { DeckLabel("Pull", icon: .pull) }.controlSize(.small)
                if let image = selected {
                    Button(role: .destructive) { askRemove(image) } label: { DeckLabel("Remove", icon: .trash) }.controlSize(.small)
                }
            }
        }
    }

    private func askRemove(_ image: ColimaImageRow) {
        confirm = ColimaConfirm(
            title: "Remove \(image.reference)?",
            message: "Containers that use it must be removed first.",
            buttons: [.init(title: "Remove") { try await store.remove(image) }]
        )
    }
}

// MARK: - Volumes

private struct ColimaVolumesTab: View {
    let store: ColimaStore
    let search: String
    @Binding var sheet: ColimaSheet?
    @Binding var confirm: ColimaConfirm?
    let run: (@escaping () async throws -> Void) -> Void
    let askPrune: (ColimaPruneKind) -> Void
    @State private var selection: ColimaVolume.ID?

    private var visible: [ColimaVolume] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? store.volumes : store.volumes.filter { $0.name.lowercased().contains(query) }
    }

    private var selected: ColimaVolume? { store.volumes.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            if store.volumes.isEmpty {
                EmptyState(icon: .volumes, title: "No volumes", message: "Volumes keep data when a container is removed.", actionTitle: "Create Volume") {
                    sheet = .createVolume
                }
            } else {
                Table(visible, selection: $selection) {
                    TableColumn("Name") { volume in
                        HStack(spacing: 8) {
                            DeckIcon(.volumes, size: 14, color: DS.accent)
                            Text(volume.name).fontWeight(.medium).lineLimit(1)
                        }
                    }
                    .width(min: 180, ideal: 320)
                    TableColumn("Driver") { volume in Text(volume.driver).deckSecondaryText() }
                        .width(min: 60, ideal: 80)
                    TableColumn("Size") { volume in
                        Text(volume.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unknown")
                            .deckRowText(volume.sizeBytes == nil ? .secondary : .primary)
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Used by") { volume in
                        Text(volume.usedBy.map { $0 == 0 ? "No containers" : "\($0) container\($0 == 1 ? "" : "s")" } ?? "Unknown")
                            .deckSecondaryText()
                    }
                    .width(min: 90, ideal: 120)
                    TableColumn("Created") { volume in
                        Text(volume.createdAt.map { $0.formatted(.relative(presentation: .named)) } ?? "").deckSecondaryText()
                    }
                    .width(min: 90, ideal: 130)
                }
                .contextMenu(forSelectionType: ColimaVolume.ID.self) { ids in
                    if let id = ids.first, let volume = store.volumes.first(where: { $0.id == id }) {
                        Button { ResourceUsage.copyToPasteboard(volume.name) } label: { DeckLabel("Copy Name", icon: .copy) }
                        Divider()
                        Button(role: .destructive) { askRemove(volume) } label: { DeckLabel("Remove…", icon: .trash) }
                    }
                }
            }
            ListStatusBar("\(store.volumes.count) volumes") {
                Button { askPrune(.volumes) } label: { DeckLabel("Remove Unused", icon: .prune) }.controlSize(.small)
                Button { sheet = .createVolume } label: { DeckLabel("Create", icon: .add) }.controlSize(.small)
                if let volume = selected {
                    Button(role: .destructive) { askRemove(volume) } label: { DeckLabel("Remove", icon: .trash) }.controlSize(.small)
                }
            }
        }
    }

    private func askRemove(_ volume: ColimaVolume) {
        confirm = ColimaConfirm(
            title: "Remove \(volume.name)?",
            message: "The data in this volume is deleted for good.",
            buttons: [.init(title: "Remove") { try await store.remove(volume) }]
        )
    }
}

// MARK: - Networks

private struct ColimaNetworksTab: View {
    let store: ColimaStore
    let search: String
    @Binding var sheet: ColimaSheet?
    @Binding var confirm: ColimaConfirm?
    let run: (@escaping () async throws -> Void) -> Void
    let askPrune: (ColimaPruneKind) -> Void
    @State private var selection: ColimaNetwork.ID?

    private var visible: [ColimaNetwork] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? store.networks : store.networks.filter { $0.name.lowercased().contains(query) }
    }

    private var selected: ColimaNetwork? { store.networks.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            Table(visible, selection: $selection) {
                TableColumn("Name") { network in
                    HStack(spacing: 8) {
                        DeckIcon(.networks, size: 14, color: DS.accent)
                        Text(network.name).fontWeight(.medium)
                        if network.isBuiltIn { Pill("Built in", tint: DS.stopped) }
                    }
                }
                .width(min: 160, ideal: 240)
                TableColumn("Driver") { network in Text(network.driver).deckSecondaryText() }
                    .width(min: 70, ideal: 90)
                TableColumn("Subnet") { network in
                    Text(network.subnets.isEmpty ? "Auto" : network.subnets.joined(separator: ", "))
                        .font(.callout.monospaced())
                        .deckRowText(network.subnets.isEmpty ? .secondary : .primary)
                }
                .width(min: 110, ideal: 170)
                TableColumn("Access") { network in
                    if network.isInternal {
                        Pill("Host only", tint: DS.warning)
                    } else {
                        Pill("Internet", tint: DS.running)
                    }
                }
                .width(min: 80, ideal: 100)
            }
            .contextMenu(forSelectionType: ColimaNetwork.ID.self) { ids in
                if let id = ids.first, let network = store.networks.first(where: { $0.id == id }) {
                    Button { ResourceUsage.copyToPasteboard(network.name) } label: { DeckLabel("Copy Name", icon: .copy) }
                    Divider()
                    Button(role: .destructive) { askRemove(network) } label: { DeckLabel("Remove…", icon: .trash) }
                        .disabled(network.isBuiltIn)
                }
            }
            ListStatusBar("\(store.networks.count) networks") {
                Button { askPrune(.networks) } label: { DeckLabel("Remove Unused", icon: .prune) }.controlSize(.small)
                Button { sheet = .createNetwork } label: { DeckLabel("Create", icon: .add) }.controlSize(.small)
                if let network = selected {
                    Button(role: .destructive) { askRemove(network) } label: { DeckLabel("Remove", icon: .trash) }
                        .controlSize(.small)
                        .disabled(network.isBuiltIn)
                        .help(network.isBuiltIn ? "Built in networks cannot be removed." : "Remove this network")
                }
            }
        }
    }

    private func askRemove(_ network: ColimaNetwork) {
        confirm = ColimaConfirm(
            title: "Remove \(network.name)?",
            message: "Containers can no longer join this network.",
            buttons: [.init(title: "Remove") { try await store.remove(network) }]
        )
    }
}

// MARK: - Sheets

/// One name field, used to pull an image or create a volume or network.
private struct ColimaNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let subtitle: String
    let icon: DeckIconName
    let prompt: String
    let action: String
    let perform: (String) async throws -> Void
    @State private var name = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(title: String, subtitle: String, icon: DeckIconName, prompt: String, action: String,
         perform: @escaping (String) async throws -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.prompt = prompt
        self.action = action
        self.perform = perform
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        SheetScaffold(title, subtitle: subtitle, icon: icon, width: 480) {
            DeckFormGroup {
                DeckFormRow("Name") {
                    TextField("Name", text: $name, prompt: Text(prompt))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit(submit)
                }
            }
            if let errorMessage { ResourceErrorText(errorMessage) }
        } footer: {
            if isWorking { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(action, action: submit)
                .deckPrimary()
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || isWorking)
        }
        .frame(height: 280)
    }

    private func submit() {
        guard !trimmed.isEmpty, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await perform(trimmed)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// CPU, memory and disk for a new VM. They apply when the VM is created.
private struct ColimaStartSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    let start: (ColimaClient.VMSettings) async throws -> Void
    @State private var settings = ColimaClient.VMSettings()
    @State private var isWorking = false

    init(start: @escaping (ColimaClient.VMSettings) async throws -> Void) {
        self.start = start
    }

    var body: some View {
        SheetScaffold("Start Colima", subtitle: "These sizes are used when the VM is created.", icon: .colima, width: 480) {
            DeckFormGroup {
                DeckFormRow("CPUs") { Stepper("\(settings.cpus)", value: $settings.cpus, in: 1...16) }
                DeckFormRow("Memory") { Stepper("\(settings.memoryGB) GB", value: $settings.memoryGB, in: 1...64) }
                DeckFormRow("Disk") { Stepper("\(settings.diskGB) GB", value: $settings.diskGB, in: 10...500, step: 10) }
            }
            DeckFormNote("To resize a VM later, run colima stop, then colima start --edit.")
        } footer: {
            if isWorking { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Start") {
                isWorking = true
                Task {
                    dismiss()
                    do { try await start(settings) } catch { state.showError(error) }
                }
            }
            .deckPrimary()
            .keyboardShortcut(.defaultAction)
            .disabled(isWorking)
        }
        .frame(height: 340)
    }
}

/// New CPU, memory and disk for an existing VM. The VM restarts to apply them.
private struct ColimaResizeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    let profile: ColimaProfile
    let apply: (ColimaClient.VMSettings) async throws -> Void
    @State private var settings: ColimaClient.VMSettings

    init(profile: ColimaProfile, apply: @escaping (ColimaClient.VMSettings) async throws -> Void) {
        self.profile = profile
        self.apply = apply
        _settings = State(initialValue: ColimaClient.settings(of: profile))
    }

    private var current: ColimaClient.VMSettings { ColimaClient.settings(of: profile) }
    private var changed: Bool { settings != current }

    var body: some View {
        SheetScaffold("Resize \(profile.title)", subtitle: "The VM restarts, and containers in it stop for a moment.", icon: .colima, width: 480) {
            DeckFormGroup {
                DeckFormRow("CPUs") { Stepper("\(settings.cpus)", value: $settings.cpus, in: 1...16) }
                DeckFormRow("Memory") { Stepper("\(settings.memoryGB) GB", value: $settings.memoryGB, in: 1...64) }
                DeckFormRow("Disk") {
                    Stepper("\(settings.diskGB) GB", value: $settings.diskGB, in: current.diskGB...1000, step: 10)
                    DeckFormNote("The disk can only grow, up from \(current.diskGB) GB.")
                }
            }
        } footer: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Restart and Apply") {
                let chosen = settings
                dismiss()
                Task {
                    do { try await apply(chosen) } catch { state.showError(error) }
                }
            }
            .deckPrimary()
            .keyboardShortcut(.defaultAction)
            .disabled(!changed)
        }
        .frame(height: 360)
    }
}

/// The last lines of a container's log.
private struct ColimaLogsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let container: ColimaContainer
    let load: () async throws -> String
    @State private var text = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold("Logs", subtitle: container.name, icon: .logs, width: 760) {
            if let errorMessage {
                ResourceErrorText(errorMessage)
            } else if isLoading {
                ProgressView().controlSize(.small)
            } else {
                ScrollView {
                    Text(text.isEmpty ? "No output yet." : text)
                        .font(.caption.monospaced())
                        .foregroundStyle(text.isEmpty ? DS.textSecondary : DS.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 320)
                .background(DS.surfaceSunken, in: RoundedRectangle(cornerRadius: 8))
            }
        } footer: {
            Button("Copy") { ResourceUsage.copyToPasteboard(text) }.disabled(text.isEmpty)
            Button("Close") { dismiss() }.keyboardShortcut(.defaultAction).deckPrimary()
        }
        .frame(height: 520)
        .task {
            do { text = try await load() } catch { errorMessage = error.localizedDescription }
            isLoading = false
        }
    }
}
