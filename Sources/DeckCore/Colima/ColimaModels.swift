import Foundation

/// One Colima VM (`colima list`). Colima calls it a profile.
public struct ColimaProfile: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var status: String
    public var arch: String
    public var cpus: Int
    public var memoryBytes: UInt64
    public var diskBytes: UInt64
    /// "docker", "containerd" or "incus".
    public var runtime: String
    public var address: String?

    public init(name: String, status: String, arch: String = "", cpus: Int = 0, memoryBytes: UInt64 = 0,
                diskBytes: UInt64 = 0, runtime: String = "docker", address: String? = nil) {
        self.name = name
        self.status = status
        self.arch = arch
        self.cpus = cpus
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
        self.runtime = runtime
        self.address = address
    }

    public var isRunning: Bool { status.lowercased() == "running" }

    /// "Colima" for the default profile, "Colima (work)" for others.
    public var title: String { name == "default" ? "Colima" : "Colima (\(name))" }

    /// Only the docker runtime has a Docker socket we can read.
    public var hasDockerSocket: Bool { runtime == "docker" }

    /// Docker context name: "colima" or "colima-work".
    public var dockerContext: String { name == "default" ? "colima" : "colima-\(name)" }

    public func socketPath(home: String) -> String { "\(home)/.colima/\(name)/docker.sock" }
}

public enum ColimaRunState: String, Sendable, Hashable {
    case running, paused, restarting, exited, created, dead, other

    public init(dockerState: String) {
        self = ColimaRunState(rawValue: dockerState.lowercased()) ?? .other
    }

    public var title: String {
        switch self {
        case .running: return "Running"
        case .paused: return "Paused"
        case .restarting: return "Restarting"
        case .exited: return "Stopped"
        case .created: return "Created"
        case .dead: return "Dead"
        case .other: return "Unknown"
        }
    }
}

public struct ColimaPort: Sendable, Hashable {
    public var hostAddress: String?
    public var hostPort: Int?
    public var containerPort: Int
    public var proto: String

    public init(hostAddress: String? = nil, hostPort: Int? = nil, containerPort: Int, proto: String = "tcp") {
        self.hostAddress = hostAddress
        self.hostPort = hostPort
        self.containerPort = containerPort
        self.proto = proto
    }

    /// "8080:80/tcp" when published, "80/tcp" when not.
    public var text: String {
        guard let hostPort else { return "\(containerPort)/\(proto)" }
        return "\(hostPort):\(containerPort)/\(proto)"
    }
}

public struct ColimaContainer: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var image: String
    public var state: ColimaRunState
    /// Docker's own words, like "Up 3 minutes".
    public var status: String
    public var ports: [ColimaPort]
    public var createdAt: Date?
    public var labels: [String: String]
    public var command: String

    public init(id: String, name: String, image: String, state: ColimaRunState, status: String = "",
                ports: [ColimaPort] = [], createdAt: Date? = nil, labels: [String: String] = [:], command: String = "") {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
        self.ports = ports
        self.createdAt = createdAt
        self.labels = labels
        self.command = command
    }

    public var isRunning: Bool { state == .running }

    /// The Docker Compose project this container belongs to, if any.
    public var composeProject: String? { labels["com.docker.compose.project"] }

    public var shortID: String { String(id.prefix(12)) }
}

public struct ColimaVolume: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var driver: String
    public var mountpoint: String
    public var createdAt: Date?
    public var labels: [String: String]
    /// Bytes on disk and how many containers use it. Docker only reports these on request.
    public var sizeBytes: Int64?
    public var usedBy: Int?

    public init(name: String, driver: String = "local", mountpoint: String = "", createdAt: Date? = nil,
                labels: [String: String] = [:], sizeBytes: Int64? = nil, usedBy: Int? = nil) {
        self.name = name
        self.driver = driver
        self.mountpoint = mountpoint
        self.createdAt = createdAt
        self.labels = labels
        self.sizeBytes = sizeBytes
        self.usedBy = usedBy
    }
}

public struct ColimaNetwork: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var driver: String
    public var scope: String
    public var isInternal: Bool
    public var subnets: [String]
    public var createdAt: Date?

    public init(id: String, name: String, driver: String = "bridge", scope: String = "local", isInternal: Bool = false,
                subnets: [String] = [], createdAt: Date? = nil) {
        self.id = id
        self.name = name
        self.driver = driver
        self.scope = scope
        self.isInternal = isInternal
        self.subnets = subnets
        self.createdAt = createdAt
    }

    /// Docker's three built in networks can not be removed.
    public var isBuiltIn: Bool { ["bridge", "host", "none"].contains(name) }
}
