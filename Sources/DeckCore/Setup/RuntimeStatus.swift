import Foundation

/// One answer to "is a container runtime up?" for the sidebar, Settings and the menu bar.
/// Apple's container service and a Colima VM both count. Either one is enough.
public struct RuntimeStatus: Sendable, Equatable {
    public enum Level: Sendable, Equatable {
        /// The setup checks have not finished.
        case checking
        /// Neither runtime is installed.
        case notSetUp
        /// At least one runtime is running.
        case running
        /// A runtime is installed and none is running.
        case stopped
    }

    public var level: Level
    /// Short words for the sidebar, like "Colima running".
    public var text: String

    public init(level: Level, text: String) {
        self.level = level
        self.text = text
    }

    public var isRunning: Bool { level == .running }

    public static func make(checksLoaded: Bool, appleInstalled: Bool, appleRunning: Bool,
                            colimaInstalled: Bool, colimaRunning: Bool) -> RuntimeStatus {
        guard checksLoaded else { return RuntimeStatus(level: .checking, text: "Checking your Mac") }
        switch (appleRunning, colimaRunning) {
        case (true, true): return RuntimeStatus(level: .running, text: "Container and Colima running")
        case (true, false): return RuntimeStatus(level: .running, text: "Service running")
        case (false, true): return RuntimeStatus(level: .running, text: "Colima running")
        case (false, false): break
        }
        switch (appleInstalled, colimaInstalled) {
        case (false, false): return RuntimeStatus(level: .notSetUp, text: "Not set up yet")
        case (true, true): return RuntimeStatus(level: .stopped, text: "Services stopped")
        case (true, false): return RuntimeStatus(level: .stopped, text: "Service stopped")
        case (false, true): return RuntimeStatus(level: .stopped, text: "Colima stopped")
        }
    }
}
