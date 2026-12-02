import XCTest
@testable import DeckCore

/// The setup guide opens by itself once on the very first launch, and later only when
/// something compulsory is broken. A stopped service or an optional check never opens it.
final class SetupGuidePolicyTests: XCTestCase {
    private func report(_ overrides: [CheckID: CheckState] = [:]) -> SetupReport {
        let checks = CheckID.allCases.map { id in SetupCheck(id: id, state: overrides[id] ?? .ok("Fine")) }
        return SetupReport(checks: checks, cliPath: "/usr/local/bin/container", cliVersion: nil, serviceRunning: overrides[.service] == nil)
    }

    func testOpensOnceOnFirstLaunchEvenWhenEverythingIsFine() {
        XCTAssertTrue(SetupReport.shouldAutoOpenGuide(firstLaunch: true, report: report()))
    }

    func testStaysClosedOnLaterLaunchesWhenEverythingIsFine() {
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: report()))
    }

    func testStoppedServiceDoesNotOpenIt() {
        let r = report([.service: .failed("The container service is stopped.")])
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: r))
        XCTAssertTrue(r.blockingIssues.isEmpty)
    }

    func testMissingToolOpensIt() {
        let r = report([.cliInstalled: .missing("Not installed.")])
        XCTAssertTrue(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: r))
        XCTAssertEqual(r.blockingIssues.map(\.id), [.cliInstalled])
    }

    func testOldVersionAndMissingKernelOpenIt() {
        XCTAssertTrue(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: report([.cliVersion: .failed("Too old.")])))
        XCTAssertTrue(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: report([.kernel: .missing("No kernel.")])))
    }

    func testOptionalChecksNeverOpenIt() {
        let r = report([.dns: .missing("No domain."), .rosetta: .missing("Not installed."), .terminalCommand: .missing("Not linked.")])
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: r))
    }

    func testChecksStillRunningDoNotOpenIt() {
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: report([.kernel: .waiting("Checking")])))
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: true, report: .empty), "nothing checked yet")
    }
}

/// Either runtime is enough: a running container service or a running Colima VM means no warning.
final class SetupBannerTests: XCTestCase {
    private func report(serviceRunning: Bool, failing: CheckID? = .service) -> SetupReport {
        let checks = CheckID.allCases.map { id in
            SetupCheck(id: id, state: id == failing ? .failed("Needs attention.") : .ok("Fine"))
        }
        return SetupReport(checks: checks, cliPath: "/usr/local/bin/container", cliVersion: nil, serviceRunning: serviceRunning)
    }

    func testWarnsWhenNeitherRuntimeIsRunning() {
        XCTAssertEqual(report(serviceRunning: false).bannerIssue(colimaRunning: false)?.id, .service)
    }

    func testNoBannerWhenColimaIsRunning() {
        XCTAssertNil(report(serviceRunning: false).bannerIssue(colimaRunning: true))
    }

    func testNoBannerWhenTheContainerServiceIsRunning() {
        XCTAssertNil(report(serviceRunning: true, failing: .kernel).bannerIssue(colimaRunning: false))
    }

    func testNoBannerWithoutChecks() {
        XCTAssertNil(SetupReport.empty.bannerIssue(colimaRunning: false))
    }

    func testGuideStaysClosedWhileColimaRuns() {
        let missing = report(serviceRunning: false, failing: .cliInstalled)
        XCTAssertTrue(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: missing))
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: false, report: missing, colimaRunning: true))
        XCTAssertFalse(SetupReport.shouldAutoOpenGuide(firstLaunch: true, report: missing, colimaRunning: true))
    }
}

final class RuntimeStatusTests: XCTestCase {
    private func status(apple: Bool = true, appleUp: Bool = false, colima: Bool = false, colimaUp: Bool = false, loaded: Bool = true) -> RuntimeStatus {
        RuntimeStatus.make(checksLoaded: loaded, appleInstalled: apple, appleRunning: appleUp, colimaInstalled: colima, colimaRunning: colimaUp)
    }

    func testEitherRuntimeRunningIsRunning() {
        XCTAssertEqual(status(appleUp: true), RuntimeStatus(level: .running, text: "Service running"))
        XCTAssertEqual(status(apple: false, colima: true, colimaUp: true), RuntimeStatus(level: .running, text: "Colima running"))
        XCTAssertEqual(status(appleUp: true, colima: true, colimaUp: true), RuntimeStatus(level: .running, text: "Container and Colima running"))
        XCTAssertTrue(status(colima: true, colimaUp: true).isRunning)
    }

    func testStoppedNamesWhatIsInstalled() {
        XCTAssertEqual(status().text, "Service stopped")
        XCTAssertEqual(status(apple: false, colima: true).text, "Colima stopped")
        XCTAssertEqual(status(colima: true).text, "Services stopped")
        XCTAssertEqual(status().level, .stopped)
    }

    func testNothingInstalledAndStillChecking() {
        XCTAssertEqual(status(apple: false), RuntimeStatus(level: .notSetUp, text: "Not set up yet"))
        XCTAssertEqual(status(loaded: false).level, .checking)
        XCTAssertEqual(status(colima: true, colimaUp: true, loaded: false).level, .checking)
    }
}
