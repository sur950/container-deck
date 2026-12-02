import Foundation

/// One answer from the Docker Engine API.
public struct DockerReply: Sendable, Equatable {
    public var status: Int
    public var body: String

    public init(status: Int, body: String) {
        self.status = status
        self.body = body
    }

    public var succeeded: Bool { (200..<300).contains(status) }
}

public extension DockerAPI {
    /// curl arguments for a request that changes something. The status code comes back on the last line.
    static func requestArguments(socket: String, method: String, path: String, hasBody: Bool, timeout: Int) -> [String] {
        var args = [
            "--silent", "--show-error",
            "--connect-timeout", "3",
            "--max-time", String(timeout),
            "--unix-socket", socket,
            "--request", method
        ]
        if hasBody { args += ["--header", "Content-Type: application/json", "--data-binary", "@-"] }
        args += ["--write-out", "\n%{http_code}", "http://localhost" + path]
        return args
    }

    /// Splits curl's output into the body and the status code that `--write-out` appended.
    static func parseReply(_ output: String) -> DockerReply? {
        guard let newline = output.lastIndex(of: "\n"), let status = Int(output[output.index(after: newline)...]) else { return nil }
        return DockerReply(status: status, body: String(output[..<newline]))
    }

    /// POST, DELETE and friends. A 4xx or 5xx answer is returned, not thrown.
    func send(_ method: String, _ path: String, body: String? = nil, timeout: Int = 30) async throws -> DockerReply {
        let args = Self.requestArguments(socket: socketPath, method: method, path: path, hasBody: body != nil, timeout: timeout)
        let result = try await runner.run(Self.curl, args, stdin: body.map { Data($0.utf8) })
        guard result.succeeded, let reply = Self.parseReply(result.stdout) else {
            throw DeckError.commandFailed(result.failureMessage)
        }
        return reply
    }

    func containers() async throws -> [ColimaContainer] {
        try ColimaParser.parseContainers(await get("/containers/json?all=1", timeout: 15))
    }

    func volumes() async throws -> [ColimaVolume] {
        try ColimaParser.parseVolumes(await get("/volumes", timeout: 15))
    }

    func volumeUsage() async -> [String: (size: Int64?, usedBy: Int?)] {
        guard let text = try? await get("/system/df", timeout: 30) else { return [:] }
        return ColimaParser.parseVolumeUsage(text)
    }

    func networks() async throws -> [ColimaNetwork] {
        try ColimaParser.parseNetworks(await get("/networks", timeout: 15))
    }
}

public enum ColimaContainerAction: String, Sendable {
    case start, stop, restart, pause, unpause, kill

    public var verb: String {
        switch self {
        case .start: return "Start"
        case .stop: return "Stop"
        case .restart: return "Restart"
        case .pause: return "Pause"
        case .unpause: return "Resume"
        case .kill: return "Kill"
        }
    }
}

/// Everything the app does with Colima: its VMs (through the `colima` command) and the
/// containers, images, volumes and networks inside them (through the Docker socket).
public struct ColimaClient: Sendable {
    public static let binarySearchPaths = ["/opt/homebrew/bin/colima", "/usr/local/bin/colima"]
    public static let dockerSearchPaths = ["/opt/homebrew/bin/docker", "/usr/local/bin/docker"]

    let runner: any CommandRunning
    public let home: String
    public let colimaPath: String?
    public let dockerPath: String?

    public init(runner: any CommandRunning = ProcessRunner(extraPath: ProcessRunner.homebrewPath), home: String = NSHomeDirectory(),
                isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.runner = runner
        self.home = home
        // Only real installs. A wrapper script in ~/.local/bin is skipped on purpose, same as engine detection.
        self.colimaPath = Self.binarySearchPaths.first(where: isExecutable)
        self.dockerPath = Self.dockerSearchPaths.first(where: isExecutable)
    }

    public var isInstalled: Bool { colimaPath != nil }

    public func api(_ profile: ColimaProfile) -> DockerAPI {
        DockerAPI(socketPath: profile.socketPath(home: home), runner: runner)
    }

    // MARK: VMs

    public func version() async -> ToolVersion? {
        guard let colimaPath, let result = try? await runner.run(colimaPath, ["version"]), result.succeeded else { return nil }
        return ColimaParser.version(result.stdout + "\n" + result.stderr)
    }

    /// A Colima VM is up. False when Colima is not installed or the answer can not be read.
    public func isRunning() async -> Bool {
        guard isInstalled, let list = try? await profiles() else { return false }
        return list.contains { $0.isRunning }
    }

    public func profiles() async throws -> [ColimaProfile] {
        guard let colimaPath else { return [] }
        let result = try await runner.run(colimaPath, ["list", "--json"]).orThrow()
        return ColimaParser.parseProfiles(result.stdout)
    }

    public struct VMSettings: Sendable, Equatable {
        public var cpus: Int
        public var memoryGB: Int
        public var diskGB: Int

        public init(cpus: Int = 4, memoryGB: Int = 6, diskGB: Int = 60) {
            self.cpus = cpus
            self.memoryGB = memoryGB
            self.diskGB = diskGB
        }
    }

    /// `colima start`. A new VM also gets the type. An existing one only takes the sizes: its type is fixed.
    public static func startArguments(profile: String, settings: VMSettings?, isNew: Bool = true) -> [String] {
        var args = ["start", "--profile", profile]
        if let settings {
            if isNew { args += ["--vm-type", "vz"] }
            args += ["--cpus", String(settings.cpus), "--memory", String(settings.memoryGB), "--disk", String(settings.diskGB)]
        }
        return args
    }

    public func start(_ profile: String, settings: VMSettings? = nil, isNew: Bool = true) async throws {
        try await colima(Self.startArguments(profile: profile, settings: settings, isNew: isNew))
    }

    /// The sizes a VM has now, in the units `colima start` takes.
    public static func settings(of profile: ColimaProfile) -> VMSettings {
        VMSettings(cpus: profile.cpus, memoryGB: Int((Double(profile.memoryBytes) / 1_073_741_824).rounded()),
                   diskGB: Int((Double(profile.diskBytes) / 1_073_741_824).rounded()))
    }

    /// Why `settings` can't be applied to `profile`, or nil. The disk can only grow.
    public static func resizeProblem(_ settings: VMSettings, for profile: ColimaProfile) -> String? {
        let current = Self.settings(of: profile)
        if settings.diskGB < current.diskGB { return "The disk can only grow. It is \(current.diskGB) GB now." }
        if settings.cpus < 1 || settings.memoryGB < 1 { return "Use at least 1 CPU and 1 GB of memory." }
        return nil
    }

    /// Applies new sizes: stops the VM when it runs, then starts it again with them.
    public func resize(_ profile: ColimaProfile, to settings: VMSettings) async throws {
        if let problem = Self.resizeProblem(settings, for: profile) { throw DeckError.commandFailed(problem) }
        if profile.isRunning { try await stop(profile.name) }
        try await start(profile.name, settings: settings, isNew: false)
    }

    public func stop(_ profile: String) async throws { try await colima(["stop", "--profile", profile]) }

    public func restart(_ profile: String) async throws { try await colima(["restart", "--profile", profile]) }

    /// Deletes the VM and everything in it. The caller asks first.
    public func delete(_ profile: String) async throws { try await colima(["delete", "--profile", profile, "--force"]) }

    private func colima(_ arguments: [String]) async throws {
        guard let colimaPath else { throw DeckError.commandFailed("Colima is not installed.") }
        try await runner.run(colimaPath, arguments).orThrow()
    }

    // MARK: Containers

    public func containers(_ profile: ColimaProfile) async throws -> [ColimaContainer] {
        try await api(profile).containers()
    }

    public func perform(_ action: ColimaContainerAction, on id: String, in profile: ColimaProfile) async throws {
        let reply = try await api(profile).send("POST", "/containers/\(DockerAPIParser.escapePath(id))/\(action.rawValue)", timeout: 60)
        // 304 means it was already in that state.
        guard reply.succeeded || reply.status == 304 else { throw failure(reply, "\(action.verb) failed") }
    }

    public func removeContainer(_ id: String, in profile: ColimaProfile, force: Bool = false) async throws {
        let reply = try await api(profile).send("DELETE", "/containers/\(DockerAPIParser.escapePath(id))?force=\(force)&v=false")
        guard reply.succeeded else { throw failure(reply, "Could not remove the container") }
    }

    /// The last lines of a container's log, from the Docker command (the API stream is framed binary).
    public func logs(of id: String, in profile: ColimaProfile, tail: Int = 500) async throws -> String {
        guard let dockerPath else { throw DeckError.commandFailed("The docker command is not installed.") }
        let args = ["--host", "unix://" + profile.socketPath(home: home), "logs", "--tail", String(tail), "--timestamps", id]
        let result = try await runner.run(dockerPath, args).orThrow()
        // docker writes the container's stderr to its own stderr.
        return [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Images

    public func images(_ profile: ColimaProfile) async throws -> [DockerImageEntry] {
        try await api(profile).images()
    }

    public func removeImage(_ id: String, in profile: ColimaProfile, force: Bool = false) async throws {
        let reply = try await api(profile).send("DELETE", "/images/\(DockerAPIParser.escapePath(id))?force=\(force)")
        guard reply.succeeded else { throw failure(reply, "Could not remove the image") }
    }

    /// `docker pull`, so the progress and registry logins behave like they do in a terminal.
    public func pull(_ reference: String, in profile: ColimaProfile) async throws {
        guard let dockerPath else { throw DeckError.commandFailed("The docker command is not installed.") }
        try await runner.run(dockerPath, ["--host", "unix://" + profile.socketPath(home: home), "pull", reference]).orThrow()
    }

    // MARK: Volumes

    public func volumes(_ profile: ColimaProfile) async throws -> [ColimaVolume] {
        let api = api(profile)
        var volumes = try await api.volumes()
        let usage = await api.volumeUsage()
        for index in volumes.indices {
            if let item = usage[volumes[index].name] {
                volumes[index].sizeBytes = item.size
                volumes[index].usedBy = item.usedBy
            }
        }
        return volumes
    }

    public func createVolume(_ name: String, in profile: ColimaProfile) async throws {
        let body = #"{"Name":"\#(Self.jsonEscape(name))"}"#
        let reply = try await api(profile).send("POST", "/volumes/create", body: body)
        guard reply.succeeded else { throw failure(reply, "Could not create the volume") }
    }

    public func removeVolume(_ name: String, in profile: ColimaProfile, force: Bool = false) async throws {
        let reply = try await api(profile).send("DELETE", "/volumes/\(DockerAPIParser.escapeQuery(name))?force=\(force)")
        guard reply.succeeded else { throw failure(reply, "Could not remove the volume") }
    }

    // MARK: Networks

    public func networks(_ profile: ColimaProfile) async throws -> [ColimaNetwork] {
        try await api(profile).networks()
    }

    public func createNetwork(_ name: String, in profile: ColimaProfile) async throws {
        let body = #"{"Name":"\#(Self.jsonEscape(name))","Driver":"bridge"}"#
        let reply = try await api(profile).send("POST", "/networks/create", body: body)
        guard reply.succeeded else { throw failure(reply, "Could not create the network") }
    }

    public func removeNetwork(_ id: String, in profile: ColimaProfile) async throws {
        let reply = try await api(profile).send("DELETE", "/networks/\(DockerAPIParser.escapeQuery(id))")
        guard reply.succeeded else { throw failure(reply, "Could not remove the network") }
    }

    // MARK: Helpers

    func failure(_ reply: DockerReply, _ fallback: String) -> DeckError {
        .commandFailed(ColimaParser.errorMessage(reply.body) ?? "\(fallback) (status \(reply.status)).")
    }

    static func jsonEscape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default:
                result += scalar.value < 0x20 ? String(format: "\\u%04x", scalar.value) : String(scalar)
            }
        }
        return result
    }
}
