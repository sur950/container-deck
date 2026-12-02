import Foundation

/// Output of one finished command.
public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }

    /// Best message to show a person when the command failed.
    public var failureMessage: String {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "The command exited with code \(exitCode)." : out
    }
}

/// Runs a program and returns its output. Swapped for a mock in tests.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], stdin: Data?) async throws -> CommandResult
}

public extension CommandRunning {
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        try await run(executable, arguments, stdin: nil)
    }
}

/// Real runner built on Foundation's Process.
public struct ProcessRunner: CommandRunning {
    /// Folders added to the end of PATH for every command this runner starts.
    public let extraPath: [String]

    /// Where Homebrew puts tools. An app opened from Finder or the Dock gets a short PATH
    /// without them, so tools that start other tools (Colima starts `limactl`) fail to find them.
    public static let homebrewPath = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin"]

    public init(extraPath: [String] = []) {
        self.extraPath = extraPath
    }

    /// `base` with `extraPath` folders appended to PATH when they are not in it yet. Pure, tested.
    public static func environment(base: [String: String], extraPath: [String]) -> [String: String] {
        guard !extraPath.isEmpty else { return base }
        var environment = base
        let current = (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        let missing = extraPath.filter { !current.contains($0) }
        environment["PATH"] = (current + missing).joined(separator: ":")
        return environment
    }

    public func run(_ executable: String, _ arguments: [String], stdin: Data?) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if !extraPath.isEmpty {
                    process.environment = Self.environment(base: ProcessInfo.processInfo.environment, extraPath: extraPath)
                }

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                // Never let a command wait on a prompt we cannot answer.
                let inPipe = Pipe()
                if stdin != nil {
                    process.standardInput = inPipe
                } else {
                    process.standardInput = FileHandle.nullDevice
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: DeckError.launchFailed(executable, error.localizedDescription))
                    return
                }

                if let stdin {
                    inPipe.fileHandleForWriting.write(stdin)
                    try? inPipe.fileHandleForWriting.close()
                }

                // Read both pipes at the same time so a full buffer never blocks the process.
                let errBox = DataBox()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()

                continuation.resume(returning: CommandResult(
                    exitCode: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errBox.data, as: UTF8.self)
                ))
            }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
