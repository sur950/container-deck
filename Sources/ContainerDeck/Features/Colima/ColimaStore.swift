import SwiftUI
import DeckCore

enum ColimaTab: String, CaseIterable, Identifiable {
    case overview, containers, images, volumes, networks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .containers: return "Containers"
        case .images: return "Images"
        case .volumes: return "Volumes"
        case .networks: return "Networks"
        }
    }
}

/// One tag of one image inside Colima.
struct ColimaImageRow: Identifiable, Hashable {
    var id: String { "\(imageID)|\(reference)" }
    var imageID: String
    var reference: String
    var sizeBytes: UInt64
    var createdAt: Date?

    var shortID: String { String(imageID.replacingOccurrences(of: "sha256:", with: "").prefix(12)) }

    static func rows(from entries: [DockerImageEntry]) -> [ColimaImageRow] {
        entries.flatMap { entry -> [ColimaImageRow] in
            let tags = entry.repoTags.isEmpty ? ["<none>"] : entry.repoTags
            return tags.map { ColimaImageRow(imageID: entry.id, reference: $0, sizeBytes: entry.size, createdAt: entry.created) }
        }
        .sorted { $0.reference < $1.reference }
    }
}

/// State and actions for the Colima screen. Talks to Colima through `ColimaClient` only.
@MainActor
@Observable
final class ColimaStore {
    private(set) var client: ColimaClient
    private(set) var version: String?
    private(set) var profiles: [ColimaProfile] = []
    private(set) var containers: [ColimaContainer] = []
    private(set) var images: [ColimaImageRow] = []
    private(set) var volumes: [ColimaVolume] = []
    private(set) var networks: [ColimaNetwork] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var loadError: String?
    /// What is running right now, like "Starting Colima". Shown on the screen while it works.
    private(set) var busyText: String?
    var selectedName = "default"
    var tab: ColimaTab = .overview

    @ObservationIgnored private var sequencer = PollSequencer()
    @ObservationIgnored private let makeClient: () -> ColimaClient

    init(makeClient: @escaping () -> ColimaClient = { ColimaClient() }) {
        self.makeClient = makeClient
        self.client = makeClient()
    }

    var isInstalled: Bool { client.isInstalled }
    var canInstall: Bool { ColimaSetup().canInstall }
    var isBusy: Bool { busyText != nil }

    var profile: ColimaProfile? {
        profiles.first { $0.name == selectedName } ?? profiles.first
    }

    var isRunning: Bool { profile?.isRunning == true }

    /// The profile's Docker socket is up, so lists can be read.
    var canReadResources: Bool { isRunning && profile?.hasDockerSocket == true }

    // MARK: Loading

    func reload() async {
        client = makeClient()
        let token = sequencer.begin()
        isLoading = true
        defer { isLoading = false; hasLoaded = true }
        guard client.isInstalled else {
            guard sequencer.accept(token) else { return }
            version = nil
            profiles = []
            clearResources()
            loadError = nil
            return
        }
        do {
            let list = try await client.profiles()
            let installedVersion = await client.version()
            guard sequencer.accept(token) else { return }
            profiles = list
            version = installedVersion?.description
            if !list.contains(where: { $0.name == selectedName }), let first = list.first { selectedName = first.name }
            loadError = nil
        } catch {
            if !Task.isCancelled, sequencer.accept(token) { loadError = error.localizedDescription }
            return
        }
        await loadResources()
    }

    /// Lists for the open profile. Skipped while the VM is stopped.
    func loadResources() async {
        guard canReadResources, let profile else { clearResources(); return }
        do {
            async let containerList = client.containers(profile)
            async let imageList = client.images(profile)
            async let volumeList = client.volumes(profile)
            async let networkList = client.networks(profile)
            let (newContainers, newImages, newVolumes, newNetworks) = try await (containerList, imageList, volumeList, networkList)
            containers = newContainers.sorted { ($0.isRunning ? 0 : 1, $0.name) < ($1.isRunning ? 0 : 1, $1.name) }
            images = ColimaImageRow.rows(from: newImages)
            volumes = newVolumes
            networks = newNetworks
            loadError = nil
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func clearResources() {
        containers = []
        images = []
        volumes = []
        networks = []
    }

    // MARK: VM

    func start(settings: ColimaClient.VMSettings? = nil) async throws {
        let name = profile?.name ?? selectedName
        try await work("Starting \(profile?.title ?? "Colima")") { try await self.client.start(name, settings: settings) }
    }

    /// New CPU, memory and disk for the open VM. It restarts to apply them.
    func resize(to settings: ColimaClient.VMSettings) async throws {
        guard let profile else { return }
        try await work("Resizing \(profile.title)") { try await self.client.resize(profile, to: settings) }
    }

    func stop() async throws {
        guard let profile else { return }
        try await work("Stopping \(profile.title)") { try await self.client.stop(profile.name) }
    }

    func restart() async throws {
        guard let profile else { return }
        try await work("Restarting \(profile.title)") { try await self.client.restart(profile.name) }
    }

    func deleteVM() async throws {
        guard let profile else { return }
        try await work("Deleting \(profile.title)") { try await self.client.delete(profile.name) }
    }

    // MARK: Setup

    func install() async throws {
        try await work("Installing Colima with Homebrew") { try await ColimaSetup().install() }
    }

    func uninstall(deleteVMs: Bool) async throws {
        let client = client
        try await work("Removing Colima") { try await ColimaSetup().uninstall(deleteVMs: deleteVMs, client: client) }
    }

    func upgrade() async throws {
        try await work("Updating Colima") { try await ColimaSetup().upgrade() }
    }

    // MARK: Resources

    func perform(_ action: ColimaContainerAction, on container: ColimaContainer) async throws {
        guard let profile else { return }
        try await client.perform(action, on: container.id, in: profile)
        await loadResources()
    }

    func remove(_ container: ColimaContainer, force: Bool) async throws {
        guard let profile else { return }
        try await client.removeContainer(container.id, in: profile, force: force)
        await loadResources()
    }

    func logs(of container: ColimaContainer) async throws -> String {
        guard let profile else { return "" }
        return try await client.logs(of: container.id, in: profile)
    }

    func remove(_ image: ColimaImageRow) async throws {
        guard let profile else { return }
        try await client.removeImage(image.reference == "<none>" ? image.imageID : image.reference, in: profile)
        await loadResources()
    }

    func pull(_ reference: String) async throws {
        guard let profile else { return }
        try await work("Pulling \(reference)") { try await self.client.pull(reference, in: profile) }
    }

    func createVolume(_ name: String) async throws {
        guard let profile else { return }
        try await client.createVolume(name, in: profile)
        await loadResources()
    }

    func remove(_ volume: ColimaVolume) async throws {
        guard let profile else { return }
        try await client.removeVolume(volume.name, in: profile)
        await loadResources()
    }

    func createNetwork(_ name: String) async throws {
        guard let profile else { return }
        try await client.createNetwork(name, in: profile)
        await loadResources()
    }

    func remove(_ network: ColimaNetwork) async throws {
        guard let profile else { return }
        try await client.removeNetwork(network.id, in: profile)
        await loadResources()
    }

    // MARK: Clean up

    /// Removes one kind of unused thing. Returns what went and the space freed.
    func prune(_ kind: ColimaPruneKind) async throws -> ColimaPruneResult {
        guard let profile else { return ColimaPruneResult() }
        let result = try await client.prune(kind, in: profile)
        await loadResources()
        return result
    }

    /// Stopped containers, then every unused network, image, volume and the build cache.
    func pruneEverything() async throws -> ColimaPruneResult {
        guard let profile else { return ColimaPruneResult() }
        busyText = "Cleaning up Colima"
        defer { busyText = nil }
        do {
            let result = try await client.pruneEverything(in: profile)
            await loadResources()
            return result
        } catch {
            await loadResources()
            throw error
        }
    }

    // MARK: Helpers

    /// Runs a long job with a message on screen, then reloads everything.
    private func work(_ text: String, _ job: @escaping () async throws -> Void) async throws {
        guard !isBusy else { return }
        busyText = text
        defer { busyText = nil }
        do {
            try await job()
        } catch {
            await reload()
            throw error
        }
        await reload()
    }
}
