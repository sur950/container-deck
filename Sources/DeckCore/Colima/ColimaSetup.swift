import Foundation

/// Installs and removes Colima with Homebrew, the way Settings, Components does for other tools.
public struct ColimaSetup: Sendable {
    public static let brewSearchPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    let runner: any CommandRunning
    public let brewPath: String?

    public init(runner: any CommandRunning = ProcessRunner(),
                isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.runner = runner
        self.brewPath = Self.brewSearchPaths.first(where: isExecutable)
    }

    public var canInstall: Bool { brewPath != nil }

    /// Colima plus the docker command it needs. Both are small.
    public static let installArguments = ["install", "colima", "docker"]

    /// Only Colima. The docker command stays, other tools use it.
    public static let uninstallArguments = ["uninstall", "colima"]

    public func install() async throws {
        let brew = try requireBrew()
        try await runner.run(brew, Self.installArguments).orThrow()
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
