import Foundation

/// What can be cleaned up in a Colima VM.
public enum ColimaPruneKind: String, Sendable, CaseIterable, Identifiable {
    case containers, images, volumes, networks, buildCache

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .containers: return "Stopped containers"
        case .images: return "Unused images"
        case .volumes: return "Unused volumes"
        case .networks: return "Unused networks"
        case .buildCache: return "Build cache"
        }
    }

    /// Menu and button text.
    public var action: String {
        switch self {
        case .containers: return "Remove Stopped Containers"
        case .images: return "Remove Unused Images"
        case .volumes: return "Remove Unused Volumes"
        case .networks: return "Remove Unused Networks"
        case .buildCache: return "Clear Build Cache"
        }
    }

    /// What the confirmation says will go.
    public var warning: String {
        switch self {
        case .containers: return "Every stopped container is removed. Running ones stay."
        case .images: return "Every image no container uses is removed, tagged or not. They download again when needed."
        case .volumes: return "Every volume no container uses is removed, and the data in them is lost for good."
        case .networks: return "Networks with no containers are removed. The built in ones stay."
        case .buildCache: return "Cached build layers are removed. The next build starts from scratch."
        }
    }

    /// Docker Engine API path. `all` images and volumes, not only dangling and anonymous ones.
    var path: String {
        switch self {
        case .containers: return "/containers/prune"
        case .images: return "/images/prune?filters=%7B%22dangling%22%3A%5B%22false%22%5D%7D"
        case .volumes: return "/volumes/prune?filters=%7B%22all%22%3A%5B%22true%22%5D%7D"
        case .networks: return "/networks/prune"
        case .buildCache: return "/build/prune?all=true"
        }
    }
}

public struct ColimaPruneResult: Sendable, Equatable {
    public var removed: Int
    public var reclaimedBytes: Int64

    public init(removed: Int = 0, reclaimedBytes: Int64 = 0) {
        self.removed = removed
        self.reclaimedBytes = reclaimedBytes
    }

    public static func + (lhs: ColimaPruneResult, rhs: ColimaPruneResult) -> ColimaPruneResult {
        ColimaPruneResult(removed: lhs.removed + rhs.removed, reclaimedBytes: lhs.reclaimedBytes + rhs.reclaimedBytes)
    }

    /// "Freed 1.2 GB", or "Nothing to remove".
    public var message: String {
        if removed == 0 && reclaimedBytes == 0 { return "Nothing to remove" }
        let size = ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file)
        return reclaimedBytes > 0 ? "Removed \(removed), freed \(size)" : "Removed \(removed)"
    }
}

public extension ColimaParser {
    /// The reply of any prune call. Each one names what it removed under a different key.
    static func parsePrune(_ text: String) -> ColimaPruneResult {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ColimaPruneResult() }
        let keys = ["ContainersDeleted", "ImagesDeleted", "VolumesDeleted", "NetworksDeleted", "CachesDeleted"]
        var removed = 0
        for key in keys {
            guard let items = json[key] as? [Any] else { continue }
            // An image entry is "Untagged" or "Deleted", and one image can have both. Count the deleted ones.
            if key == "ImagesDeleted" {
                removed += items.compactMap { ($0 as? [String: Any])?["Deleted"] }.count
            } else {
                removed += items.count
            }
        }
        let reclaimed = (json["SpaceReclaimed"] as? NSNumber)?.int64Value ?? 0
        return ColimaPruneResult(removed: removed, reclaimedBytes: reclaimed)
    }
}

public extension ColimaClient {
    func prune(_ kind: ColimaPruneKind, in profile: ColimaProfile) async throws -> ColimaPruneResult {
        let reply = try await api(profile).send("POST", kind.path, timeout: 300)
        guard reply.succeeded else { throw failure(reply, "Could not clean up \(kind.title.lowercased())") }
        return ColimaParser.parsePrune(reply.body)
    }

    /// Everything unused, in the order Docker needs: containers first, so their images, volumes
    /// and networks become unused.
    func pruneEverything(in profile: ColimaProfile) async throws -> ColimaPruneResult {
        var total = ColimaPruneResult()
        for kind in [ColimaPruneKind.containers, .networks, .images, .volumes, .buildCache] {
            total = total + (try await prune(kind, in: profile))
        }
        return total
    }
}
