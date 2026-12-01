import Foundation

/// Reads the output of `colima` and the Docker Engine API. Pure and tested.
public enum ColimaParser {
    private struct ProfileJSON: Decodable {
        var name: String
        var status: String?
        var arch: String?
        var cpus: Int?
        var memory: UInt64?
        var disk: UInt64?
        var runtime: String?
        var address: String?
    }

    /// `colima list --json` prints one JSON object per line. Nothing at all when there is no VM.
    public static func parseProfiles(_ text: String) -> [ColimaProfile] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("{"), let item = try? JSONDecoder().decode(ProfileJSON.self, from: Data(line.utf8)) else {
                return nil
            }
            let address = (item.address ?? "").isEmpty ? nil : item.address
            return ColimaProfile(
                name: item.name, status: item.status ?? "Unknown", arch: item.arch ?? "", cpus: item.cpus ?? 0,
                memoryBytes: item.memory ?? 0, diskBytes: item.disk ?? 0, runtime: item.runtime ?? "docker", address: address
            )
        }
    }

    /// `colima version`: "colima version 0.10.3".
    public static func version(_ text: String) -> ToolVersion? {
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count >= 3, words[0] == "colima", words[1] == "version" { return ToolVersion(String(words[2])) }
        }
        return ToolVersion.firstMatch(in: text)
    }

    // MARK: Docker Engine API

    private struct ContainerJSON: Decodable {
        struct PortJSON: Decodable {
            var IP: String?
            var PrivatePort: Int
            var PublicPort: Int?
            var `Type`: String?
        }
        var Id: String
        var Names: [String]?
        var Image: String?
        var Command: String?
        var Created: Double?
        var Ports: [PortJSON]?
        var Labels: [String: String]?
        var State: String?
        var Status: String?
    }

    public static func parseContainers(_ text: String) throws -> [ColimaContainer] {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty || body == "null" { return [] }
        guard let list = try? JSONDecoder().decode([ContainerJSON].self, from: Data(body.utf8)) else {
            throw DeckError.parse("the Colima container list")
        }
        return list.map { item in
            let name = String((item.Names?.first ?? "").drop(while: { $0 == "/" }))
            // Docker lists IPv4 and IPv6 bindings as two entries. Show each mapping once.
            var seen = Set<String>()
            var ports: [ColimaPort] = []
            for port in item.Ports ?? [] {
                let mapped = ColimaPort(hostAddress: port.IP, hostPort: port.PublicPort, containerPort: port.PrivatePort, proto: port.Type ?? "tcp")
                if seen.insert(mapped.text).inserted { ports.append(mapped) }
            }
            ports.sort { ($0.hostPort ?? 0, $0.containerPort) < ($1.hostPort ?? 0, $1.containerPort) }
            return ColimaContainer(
                id: item.Id, name: name.isEmpty ? String(item.Id.prefix(12)) : name, image: item.Image ?? "",
                state: ColimaRunState(dockerState: item.State ?? ""), status: item.Status ?? "", ports: ports,
                createdAt: item.Created.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
                labels: item.Labels ?? [:], command: item.Command ?? ""
            )
        }
    }

    private struct VolumesJSON: Decodable {
        struct VolumeJSON: Decodable {
            var Name: String
            var Driver: String?
            var Mountpoint: String?
            var CreatedAt: String?
            var Labels: [String: String]?
        }
        var Volumes: [VolumeJSON]?
    }

    public static func parseVolumes(_ text: String) throws -> [ColimaVolume] {
        guard let json = try? JSONDecoder().decode(VolumesJSON.self, from: Data(text.utf8)) else {
            throw DeckError.parse("the Colima volume list")
        }
        return (json.Volumes ?? []).map {
            ColimaVolume(name: $0.Name, driver: $0.Driver ?? "local", mountpoint: $0.Mountpoint ?? "",
                         createdAt: $0.CreatedAt.flatMap(parseDate), labels: $0.Labels ?? [:])
        }.sorted { $0.name < $1.name }
    }

    private struct DiskUsageJSON: Decodable {
        struct VolumeJSON: Decodable {
            struct Usage: Decodable { var Size: Int64?; var RefCount: Int? }
            var Name: String
            var UsageData: Usage?
        }
        var Volumes: [VolumeJSON]?
    }

    /// `/system/df`: size and user count per volume, by name. Docker uses -1 for "not known".
    public static func parseVolumeUsage(_ text: String) -> [String: (size: Int64?, usedBy: Int?)] {
        guard let json = try? JSONDecoder().decode(DiskUsageJSON.self, from: Data(text.utf8)) else { return [:] }
        var result: [String: (size: Int64?, usedBy: Int?)] = [:]
        for volume in json.Volumes ?? [] {
            let size = volume.UsageData?.Size.flatMap { $0 >= 0 ? $0 : nil }
            let users = volume.UsageData?.RefCount.flatMap { $0 >= 0 ? $0 : nil }
            result[volume.Name] = (size, users)
        }
        return result
    }

    private struct NetworkJSON: Decodable {
        struct IPAMJSON: Decodable {
            struct ConfigJSON: Decodable { var Subnet: String? }
            var Config: [ConfigJSON]?
        }
        var Id: String
        var Name: String
        var Driver: String?
        var Scope: String?
        var Created: String?
        var Internal: Bool?
        var IPAM: IPAMJSON?
    }

    public static func parseNetworks(_ text: String) throws -> [ColimaNetwork] {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty || body == "null" { return [] }
        guard let list = try? JSONDecoder().decode([NetworkJSON].self, from: Data(body.utf8)) else {
            throw DeckError.parse("the Colima network list")
        }
        return list.map {
            ColimaNetwork(id: $0.Id, name: $0.Name, driver: $0.Driver ?? "bridge", scope: $0.Scope ?? "local",
                          isInternal: $0.Internal ?? false, subnets: ($0.IPAM?.Config ?? []).compactMap(\.Subnet),
                          createdAt: $0.Created.flatMap(parseDate))
        }.sorted { ($0.isBuiltIn ? 0 : 1, $0.name) < ($1.isBuiltIn ? 0 : 1, $1.name) }
    }

    /// The `message` Docker puts in an error body, like `{"message":"No such container: x"}`.
    public static func errorMessage(_ body: String) -> String? {
        struct Failure: Decodable { var message: String? }
        guard let failure = try? JSONDecoder().decode(Failure.self, from: Data(body.utf8)),
              let message = failure.message, !message.isEmpty else { return nil }
        return message
    }

    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
