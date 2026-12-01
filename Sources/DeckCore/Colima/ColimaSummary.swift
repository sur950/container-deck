import Foundation

/// Which runtime the Dashboard shows.
public enum DashboardRuntime: String, Sendable, CaseIterable, Identifiable {
    case all, apple, colima

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .apple: return "Apple"
        case .colima: return "Colima"
        }
    }

    public var showsApple: Bool { self != .colima }
    public var showsColima: Bool { self != .apple }

    /// The filter only matters when Colima is installed. Without it the Dashboard is Apple only.
    public static func effective(_ chosen: DashboardRuntime, colimaInstalled: Bool) -> DashboardRuntime {
        colimaInstalled ? chosen : .apple
    }
}

/// What the Dashboard tiles say about Colima.
public struct ColimaSummary: Sendable, Equatable {
    public var profileTitle: String
    public var isRunning: Bool
    public var cpus: Int
    public var memoryBytes: UInt64
    public var containersRunning: Int
    public var containersTotal: Int
    public var images: Int
    public var volumes: Int
    public var networks: Int
    public var running: [ColimaContainer]

    public static let empty = ColimaSummary(profileTitle: "Colima", isRunning: false, cpus: 0, memoryBytes: 0, containersRunning: 0,
                                            containersTotal: 0, images: 0, volumes: 0, networks: 0, running: [])

    public init(profileTitle: String, isRunning: Bool, cpus: Int, memoryBytes: UInt64, containersRunning: Int, containersTotal: Int,
                images: Int, volumes: Int, networks: Int, running: [ColimaContainer]) {
        self.profileTitle = profileTitle
        self.isRunning = isRunning
        self.cpus = cpus
        self.memoryBytes = memoryBytes
        self.containersRunning = containersRunning
        self.containersTotal = containersTotal
        self.images = images
        self.volumes = volumes
        self.networks = networks
        self.running = running
    }

    /// "2 of 5 running", "5 stopped", or "None yet".
    public var containersSubtitle: String {
        if containersTotal == 0 { return "None yet" }
        if containersRunning == 0 { return containersTotal == 1 ? "1 stopped" : "\(containersTotal) stopped" }
        return "of \(containersTotal) running"
    }

    /// One summary from what Colima reports. Counts the user's own containers, nothing hidden.
    public static func make(profile: ColimaProfile, containers: [ColimaContainer], images: Int, volumes: Int, networks: Int) -> ColimaSummary {
        let running = containers.filter(\.isRunning)
        return ColimaSummary(profileTitle: profile.title, isRunning: profile.isRunning, cpus: profile.cpus, memoryBytes: profile.memoryBytes,
                             containersRunning: running.count, containersTotal: containers.count, images: images, volumes: volumes,
                             networks: networks, running: running.sorted { $0.name < $1.name })
    }
}

public extension ColimaClient {
    /// The first Colima VM (the default one when there is more than one), with counts when it runs.
    /// nil when Colima is not installed or has no VM.
    func summary() async -> ColimaSummary? {
        guard isInstalled, let profiles = try? await profiles(), !profiles.isEmpty else { return nil }
        let profile = profiles.first { $0.name == "default" } ?? profiles[0]
        guard profile.isRunning, profile.hasDockerSocket else {
            return ColimaSummary.make(profile: profile, containers: [], images: 0, volumes: 0, networks: 0)
        }
        async let containers = try? containers(profile)
        async let images = try? images(profile)
        async let volumes = try? api(profile).volumes()
        async let networks = try? api(profile).networks()
        return ColimaSummary.make(profile: profile, containers: await containers ?? [], images: (await images ?? []).count,
                                  volumes: (await volumes ?? []).count, networks: (await networks ?? []).count)
    }
}
