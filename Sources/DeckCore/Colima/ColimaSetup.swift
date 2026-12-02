import Foundation

/// Installs and removes Colima with Homebrew, the way Settings, Components does for other tools.
public struct ColimaSetup: Sendable {
    public static let brewSearchPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    let runner: any CommandRunning
    public let brewPath: String?

    public init(runner: any CommandRunning = ProcessRunner(extraPath: ProcessRunner.homebrewPath),
                isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.runner = runner
        self.brewPath = Self.brewSearchPaths.first(where: isExecutable)
    }

    public var canInstall: Bool { brewPath != nil }

    /// Colima with the commands that go with it: `docker`, `docker compose` (and the old
    /// `docker-compose`) and `docker buildx`. Lima, which Colima runs on, comes as a dependency.
    public static let installArguments = ["install", "colima", "docker", "docker-compose", "docker-buildx"]

    /// Only Colima. The docker commands stay, other tools use them.
    public static let uninstallArguments = ["uninstall", "colima"]

    public func install() async throws {
        let brew = try requireBrew()
        try await runner.run(brew, Self.installArguments).orThrow()
        await linkDockerPlugins()
    }

    /// Where Homebrew puts the docker plugins (`docker compose`, `docker buildx`).
    public static func pluginDirectory(brewPath: String) -> String {
        (brewPath as NSString).deletingLastPathComponent.replacingOccurrences(of: "/bin", with: "/lib/docker/cli-plugins")
    }

    /// Adds `cliPluginsExtraDirs` to `~/.docker/config.json` so `docker compose` finds the Homebrew
    /// plugins. Only when it does not work yet, and every other setting in the file is kept.
    func linkDockerPlugins(home: String = NSHomeDirectory()) async {
        guard let brewPath, let docker = ColimaClient.dockerSearchPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        if let result = try? await runner.run(docker, ["compose", "version"]), result.succeeded { return }
        let directory = Self.pluginDirectory(brewPath: brewPath)
        guard FileManager.default.fileExists(atPath: directory) else { return }
        let file = URL(fileURLWithPath: home + "/.docker/config.json")
        _ = try? Self.addPluginDirectory(directory, toConfigAt: file)
    }

    /// Pure file edit, tested. Returns false when the folder was already listed.
    @discardableResult
    static func addPluginDirectory(_ directory: String, toConfigAt file: URL) throws -> Bool {
        var config: [String: Any] = [:]
        if let data = try? Data(contentsOf: file), !data.isEmpty {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DeckError.parse("the docker config")
            }
            config = existing
        }
        var folders = config["cliPluginsExtraDirs"] as? [String] ?? []
        guard !folders.contains(directory) else { return false }
        folders.append(directory)
        config["cliPluginsExtraDirs"] = folders
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
        return true
    }

    /// Removes Colima. With `deleteVMs` every VM is deleted first (they hold your images and volumes).
    public func uninstall(deleteVMs: Bool, client: ColimaClient) async throws {
        let brew = try requireBrew()
        if deleteVMs {
            for profile in try await client.profiles() { try await client.delete(profile.name) }
        } else {
            for profile in try await client.profiles() where profile.isRunning { try await client.stop(profile.name) }
        }
        try await runner.run(brew, Self.uninstallArguments).orThrow()
    }

    /// `brew upgrade colima`.
    public func upgrade() async throws {
        let brew = try requireBrew()
        try await runner.run(brew, ["upgrade", "colima"]).orThrow()
    }

    private func requireBrew() throws -> String {
        guard let brewPath else {
            throw DeckError.commandFailed("Homebrew is not installed. Install it from brew.sh, then try again.")
        }
        return brewPath
    }
}
