import XCTest
@testable import DeckCore

final class ColimaTests: XCTestCase {
    private let home = "/Users/test"

    func testParseProfiles() {
        let text = #"{"name":"default","status":"Running","arch":"aarch64","cpus":4,"memory":6442450944,"disk":64424509440,"runtime":"docker"}"# + "\n"
            + #"{"name":"work","status":"Stopped","arch":"aarch64","cpus":2,"memory":2147483648,"disk":107374182400,"runtime":"containerd","address":"192.168.64.3"}"#
        let profiles = ColimaParser.parseProfiles(text)
        XCTAssertEqual(profiles.map(\.name), ["default", "work"])
        XCTAssertTrue(profiles[0].isRunning)
        XCTAssertEqual(profiles[0].memoryBytes, 6_442_450_944)
        XCTAssertEqual(profiles[0].title, "Colima")
        XCTAssertEqual(profiles[0].dockerContext, "colima")
        XCTAssertEqual(profiles[0].socketPath(home: home), "/Users/test/.colima/default/docker.sock")
        XCTAssertFalse(profiles[1].isRunning)
        XCTAssertFalse(profiles[1].hasDockerSocket)
        XCTAssertEqual(profiles[1].title, "Colima (work)")
        XCTAssertEqual(profiles[1].dockerContext, "colima-work")
        XCTAssertEqual(profiles[1].address, "192.168.64.3")
        XCTAssertTrue(ColimaParser.parseProfiles("").isEmpty)
        XCTAssertTrue(ColimaParser.parseProfiles("time=... level=fatal msg=\"no instance\"").isEmpty)
    }

    func testVersion() {
        XCTAssertEqual(ColimaParser.version("colima version 0.10.3\ngit commit: 00f6c29"), ToolVersion("0.10.3"))
        XCTAssertNil(ColimaParser.version("nothing here"))
    }

    func testParseContainersMergesIPv6Ports() throws {
        let json = #"""
        [{"Id":"ab8e4bba3a8e7e96539795977c443472419f57bdbe7afc9d663c4983cfdf4429","Names":["/deck-probe"],"Image":"nginx:alpine",
          "Command":"/docker-entrypoint.sh nginx","Created":1796122650,
          "Ports":[{"IP":"0.0.0.0","PrivatePort":80,"PublicPort":18080,"Type":"tcp"},{"IP":"::","PrivatePort":80,"PublicPort":18080,"Type":"tcp"},{"PrivatePort":443,"Type":"tcp"}],
          "Labels":{"com.docker.compose.project":"shop"},"State":"running","Status":"Up 2 minutes"},
         {"Id":"cd01","Names":[],"Image":"redis","State":"exited","Status":"Exited (0) 1 hour ago"}]
        """#
        let list = try ColimaParser.parseContainers(json)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].name, "deck-probe")
        XCTAssertEqual(list[0].state, .running)
        XCTAssertEqual(list[0].ports.map(\.text), ["443/tcp", "18080:80/tcp"])
        XCTAssertEqual(list[0].composeProject, "shop")
        XCTAssertEqual(list[0].shortID, "ab8e4bba3a8e")
        XCTAssertEqual(list[1].name, "cd01")
        XCTAssertEqual(list[1].state, .exited)
        XCTAssertEqual(list[1].state.title, "Stopped")
        XCTAssertTrue(try ColimaParser.parseContainers("null").isEmpty)
        XCTAssertThrowsError(try ColimaParser.parseContainers("not json"))
    }

    func testParseVolumesAndUsage() throws {
        let json = #"{"Volumes":[{"CreatedAt":"2026-12-01T16:27:30+05:30","Driver":"local","Labels":null,"Mountpoint":"/var/lib/docker/volumes/b/_data","Name":"b"},{"Driver":"local","Name":"a"}],"Warnings":null}"#
        let volumes = try ColimaParser.parseVolumes(json)
        XCTAssertEqual(volumes.map(\.name), ["a", "b"])
        XCTAssertNotNil(volumes[1].createdAt)
        let usage = ColimaParser.parseVolumeUsage(#"{"Volumes":[{"Name":"a","UsageData":{"Size":-1,"RefCount":-1}},{"Name":"b","UsageData":{"Size":2048,"RefCount":2}}]}"#)
        XCTAssertNil(usage["a"]?.size)
        XCTAssertNil(usage["a"]?.usedBy)
        XCTAssertEqual(usage["b"]?.size, 2048)
        XCTAssertEqual(usage["b"]?.usedBy, 2)
    }

    func testParseNetworksPutsBuiltInsFirst() throws {
        let json = #"[{"Name":"shop_default","Id":"n2","Driver":"bridge","Scope":"local","Internal":false,"IPAM":{"Config":[{"Subnet":"172.18.0.0/16"}]}},{"Name":"bridge","Id":"n1","Driver":"bridge","Scope":"local"},{"Name":"host","Id":"n3","Driver":"host"}]"#
        let networks = try ColimaParser.parseNetworks(json)
        XCTAssertEqual(networks.map(\.name), ["bridge", "host", "shop_default"])
        XCTAssertTrue(networks[0].isBuiltIn)
        XCTAssertFalse(networks[2].isBuiltIn)
        XCTAssertEqual(networks[2].subnets, ["172.18.0.0/16"])
    }

    func testReplyParsingAndErrors() {
        XCTAssertEqual(DockerAPI.parseReply("{\"message\":\"No such container: x\"}\n404"),
                       DockerReply(status: 404, body: "{\"message\":\"No such container: x\"}"))
        XCTAssertEqual(DockerAPI.parseReply("\n204"), DockerReply(status: 204, body: ""))
        XCTAssertNil(DockerAPI.parseReply("garbage"))
        XCTAssertEqual(ColimaParser.errorMessage("{\"message\":\"conflict\"}"), "conflict")
        XCTAssertNil(ColimaParser.errorMessage("plain text"))
    }

    func testStartArguments() {
        XCTAssertEqual(ColimaClient.startArguments(profile: "default", settings: nil), ["start", "--profile", "default"])
        XCTAssertEqual(ColimaClient.startArguments(profile: "work", settings: .init(cpus: 2, memoryGB: 4, diskGB: 30)),
                       ["start", "--profile", "work", "--vm-type", "vz", "--cpus", "2", "--memory", "4", "--disk", "30"])
        XCTAssertEqual(ColimaClient.startArguments(profile: "work", settings: .init(cpus: 2, memoryGB: 4, diskGB: 30), isNew: false),
                       ["start", "--profile", "work", "--cpus", "2", "--memory", "4", "--disk", "30"])
    }

    func testResizeRules() async throws {
        let profile = ColimaProfile(name: "default", status: "Running", cpus: 4, memoryBytes: 6 << 30, diskBytes: 60 << 30)
        XCTAssertEqual(ColimaClient.settings(of: profile), .init(cpus: 4, memoryGB: 6, diskGB: 60))
        XCTAssertNil(ColimaClient.resizeProblem(.init(cpus: 2, memoryGB: 4, diskGB: 80), for: profile))
        XCTAssertNotNil(ColimaClient.resizeProblem(.init(cpus: 4, memoryGB: 6, diskGB: 40), for: profile))

        let runner = MockRunner()
        runner.responses["stop --profile default"] = CommandResult(exitCode: 0, stdout: "")
        runner.responses["start --profile default --cpus 2 --memory 4 --disk 60"] = CommandResult(exitCode: 0, stdout: "")
        let client = ColimaClient(runner: runner, home: home, isExecutable: { _ in true })
        try await client.resize(profile, to: .init(cpus: 2, memoryGB: 4, diskGB: 60))
        XCTAssertEqual(runner.calls.map { $0.dropFirst().joined(separator: " ") },
                       ["stop --profile default", "start --profile default --cpus 2 --memory 4 --disk 60"])
        do {
            try await client.resize(profile, to: .init(cpus: 4, memoryGB: 6, diskGB: 10))
            XCTFail("a smaller disk must be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("only grow"))
        }
    }

    func testJSONEscape() {
        XCTAssertEqual(ColimaClient.jsonEscape(#"a"b\c"#), #"a\"b\\c"#)
    }

    func testRemoveContainerReportsDockerMessage() async throws {
        let runner = MockRunner()
        let profile = ColimaProfile(name: "default", status: "Running")
        let args = DockerAPI.requestArguments(socket: profile.socketPath(home: home), method: "DELETE",
                                              path: "/containers/web?force=false&v=false", hasBody: false, timeout: 30).joined(separator: " ")
        runner.responses[args] = CommandResult(exitCode: 0, stdout: "{\"message\":\"cannot remove a running container\"}\n409")
        let client = ColimaClient(runner: runner, home: home, isExecutable: { _ in true })
        do {
            try await client.removeContainer("web", in: profile)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual((error as? DeckError), .commandFailed("cannot remove a running container"))
        }
    }

    func testNotInstalledWithoutBinary() async throws {
        let client = ColimaClient(runner: MockRunner(), home: home, isExecutable: { _ in false })
        XCTAssertFalse(client.isInstalled)
        let profiles = try await client.profiles()
        XCTAssertTrue(profiles.isEmpty)
    }

    /// Against the real Colima VM. Only with DECK_REAL_COLIMA=1. Uses `deck-test-colima-*` names.
    func testLiveVolumeAndNetworkRoundTrip() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DECK_REAL_COLIMA"] == "1", "Set DECK_REAL_COLIMA=1 to run against Colima")
        let client = ColimaClient()
        try XCTSkipUnless(client.isInstalled, "Colima not installed")
        guard let profile = try await client.profiles().first(where: { $0.isRunning && $0.hasDockerSocket }) else {
            throw XCTSkip("No running Colima VM")
        }
        let volume = "deck-test-colima-vol", network = "deck-test-colima-net"
        try await client.createVolume(volume, in: profile)
        try await client.createNetwork(network, in: profile)
        let volumes = try await client.volumes(profile)
        let networks = try await client.networks(profile)
        XCTAssertTrue(volumes.contains { $0.name == volume })
        XCTAssertTrue(networks.contains { $0.name == network })
        try await client.removeVolume(volume, in: profile)
        if let id = networks.first(where: { $0.name == network })?.id { try await client.removeNetwork(id, in: profile) }
        let after = try await client.volumes(profile)
        XCTAssertFalse(after.contains { $0.name == volume })
        let containers = try await client.containers(profile)
        XCTAssertNotNil(containers)
    }
}

final class ColimaSetupTests: XCTestCase {
    func testInstallRunsBrew() async throws {
        let runner = MockRunner()
        runner.responses["install colima docker docker-compose docker-buildx"] = CommandResult(exitCode: 0, stdout: "")
        let setup = ColimaSetup(runner: runner, isExecutable: { $0 == "/opt/homebrew/bin/brew" })
        XCTAssertTrue(setup.canInstall)
        try await setup.install()
        XCTAssertEqual(runner.calls.first, ["/opt/homebrew/bin/brew", "install", "colima", "docker", "docker-compose", "docker-buildx"])
    }

    func testUninstallStopsRunningVMsFirstAndKeepsDocker() async throws {
        let runner = MockRunner()
        runner.responses["list --json"] = CommandResult(exitCode: 0, stdout: #"{"name":"default","status":"Running","runtime":"docker"}"#)
        runner.responses["stop --profile default"] = CommandResult(exitCode: 0, stdout: "")
        runner.responses["uninstall colima"] = CommandResult(exitCode: 0, stdout: "")
        let isExecutable: (String) -> Bool = { $0 == "/opt/homebrew/bin/brew" || $0 == "/opt/homebrew/bin/colima" }
        let client = ColimaClient(runner: runner, home: "/Users/test", isExecutable: isExecutable)
        try await ColimaSetup(runner: runner, isExecutable: isExecutable).uninstall(deleteVMs: false, client: client)
        XCTAssertEqual(runner.calls.map { $0.dropFirst().joined(separator: " ") }, ["list --json", "stop --profile default", "uninstall colima"])
    }

    func testUninstallCanDeleteVMs() async throws {
        let runner = MockRunner()
        runner.responses["list --json"] = CommandResult(exitCode: 0, stdout: #"{"name":"work","status":"Stopped","runtime":"docker"}"#)
        runner.responses["delete --profile work --force"] = CommandResult(exitCode: 0, stdout: "")
        runner.responses["uninstall colima"] = CommandResult(exitCode: 0, stdout: "")
        let isExecutable: (String) -> Bool = { _ in true }
        let client = ColimaClient(runner: runner, home: "/Users/test", isExecutable: isExecutable)
        try await ColimaSetup(runner: runner, isExecutable: isExecutable).uninstall(deleteVMs: true, client: client)
        XCTAssertTrue(runner.calls.contains { $0.dropFirst().joined(separator: " ") == "delete --profile work --force" })
    }

    func testInstallBringsTheDockerCommandsAlong() {
        XCTAssertEqual(ColimaSetup.installArguments, ["install", "colima", "docker", "docker-compose", "docker-buildx"])
        // Uninstall removes Colima alone.
        XCTAssertEqual(ColimaSetup.uninstallArguments, ["uninstall", "colima"])
    }

    func testPluginDirectoryFollowsTheBrewPrefix() {
        XCTAssertEqual(ColimaSetup.pluginDirectory(brewPath: "/opt/homebrew/bin/brew"), "/opt/homebrew/lib/docker/cli-plugins")
        XCTAssertEqual(ColimaSetup.pluginDirectory(brewPath: "/usr/local/bin/brew"), "/usr/local/lib/docker/cli-plugins")
    }

    func testPluginFolderIsAddedAndOtherSettingsStay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deck-docker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"credsStore":"osxkeychain","currentContext":"colima","auths":{"ghcr.io":{}}}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(try ColimaSetup.addPluginDirectory("/opt/homebrew/lib/docker/cli-plugins", toConfigAt: file))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(json["cliPluginsExtraDirs"] as? [String], ["/opt/homebrew/lib/docker/cli-plugins"])
        XCTAssertEqual(json["credsStore"] as? String, "osxkeychain")
        XCTAssertEqual(json["currentContext"] as? String, "colima")
        XCTAssertNotNil(json["auths"])
        // A second run changes nothing.
        XCTAssertFalse(try ColimaSetup.addPluginDirectory("/opt/homebrew/lib/docker/cli-plugins", toConfigAt: file))
    }

    func testPluginFolderCreatesAMissingConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deck-docker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(".docker/config.json")
        XCTAssertTrue(try ColimaSetup.addPluginDirectory("/x", toConfigAt: file))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testBrokenConfigIsNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deck-docker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("config.json")
        try "[1,2]".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ColimaSetup.addPluginDirectory("/x", toConfigAt: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "[1,2]")
    }

    func testNoHomebrewGivesAClearError() async {
        let setup = ColimaSetup(runner: MockRunner(), isExecutable: { _ in false })
        XCTAssertFalse(setup.canInstall)
        do {
            try await setup.install()
            XCTFail("should throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Homebrew"))
        }
    }
}

final class ColimaSummaryTests: XCTestCase {
    func testFilterVisibility() {
        XCTAssertTrue(DashboardRuntime.all.showsApple && DashboardRuntime.all.showsColima)
        XCTAssertTrue(DashboardRuntime.apple.showsApple && !DashboardRuntime.apple.showsColima)
        XCTAssertTrue(!DashboardRuntime.colima.showsApple && DashboardRuntime.colima.showsColima)
    }

    func testFilterIgnoredWithoutColima() {
        XCTAssertEqual(DashboardRuntime.effective(.colima, colimaInstalled: false), .apple)
        XCTAssertEqual(DashboardRuntime.effective(.all, colimaInstalled: false), .apple)
        XCTAssertEqual(DashboardRuntime.effective(.colima, colimaInstalled: true), .colima)
    }

    func testSummaryCounts() {
        let profile = ColimaProfile(name: "default", status: "Running", cpus: 4, memoryBytes: 6 << 30)
        let list = [
            ColimaContainer(id: "a", name: "web", image: "nginx", state: .running),
            ColimaContainer(id: "b", name: "db", image: "postgres", state: .running),
            ColimaContainer(id: "c", name: "old", image: "redis", state: .exited)
        ]
        let summary = ColimaSummary.make(profile: profile, containers: list, images: 3, volumes: 2, networks: 4)
        XCTAssertEqual(summary.containersRunning, 2)
        XCTAssertEqual(summary.containersTotal, 3)
        XCTAssertEqual(summary.containersSubtitle, "of 3 running")
        XCTAssertEqual(summary.running.map(\.name), ["db", "web"])
        XCTAssertEqual(summary.profileTitle, "Colima")
    }

    func testSubtitles() {
        var summary = ColimaSummary.empty
        XCTAssertEqual(summary.containersSubtitle, "None yet")
        summary.containersTotal = 1
        XCTAssertEqual(summary.containersSubtitle, "1 stopped")
        summary.containersTotal = 4
        XCTAssertEqual(summary.containersSubtitle, "4 stopped")
    }

    func testSummaryWithoutColimaIsNil() async {
        let client = ColimaClient(runner: MockRunner(), home: "/Users/test", isExecutable: { _ in false })
        let summary = await client.summary()
        XCTAssertNil(summary)
    }

    func testStoppedVMNeedsNoSocketCalls() async {
        let runner = MockRunner()
        runner.responses["list --json"] = CommandResult(exitCode: 0, stdout: #"{"name":"default","status":"Stopped","runtime":"docker"}"#)
        let client = ColimaClient(runner: runner, home: "/Users/test", isExecutable: { _ in true })
        let summary = await client.summary()
        XCTAssertEqual(summary?.isRunning, false)
        XCTAssertEqual(runner.calls.count, 1)
    }
}

final class ColimaPruneTests: XCTestCase {
    func testParsePruneReplies() {
        XCTAssertEqual(ColimaParser.parsePrune(#"{"ContainersDeleted":["a","b"],"SpaceReclaimed":1000}"#), .init(removed: 2, reclaimedBytes: 1000))
        // One image can be untagged and deleted. It counts once.
        XCTAssertEqual(ColimaParser.parsePrune(#"{"ImagesDeleted":[{"Untagged":"nginx:alpine"},{"Deleted":"sha256:1"},{"Deleted":"sha256:2"}],"SpaceReclaimed":5000}"#),
                       .init(removed: 2, reclaimedBytes: 5000))
        XCTAssertEqual(ColimaParser.parsePrune(#"{"VolumesDeleted":null,"SpaceReclaimed":0}"#), .init())
        XCTAssertEqual(ColimaParser.parsePrune(#"{"NetworksDeleted":["n"]}"#), .init(removed: 1, reclaimedBytes: 0))
        XCTAssertEqual(ColimaParser.parsePrune("not json"), .init())
    }

    func testMessages() {
        XCTAssertEqual(ColimaPruneResult().message, "Nothing to remove")
        XCTAssertEqual(ColimaPruneResult(removed: 2).message, "Removed 2")
        XCTAssertTrue(ColimaPruneResult(removed: 2, reclaimedBytes: 2_000_000).message.hasPrefix("Removed 2, freed"))
    }

    func testPruneEverythingRunsInOrder() async throws {
        let runner = MockRunner()
        let profile = ColimaProfile(name: "default", status: "Running")
        let socket = profile.socketPath(home: "/Users/test")
        for kind in ColimaPruneKind.allCases {
            let key = DockerAPI.requestArguments(socket: socket, method: "POST", path: kind.path, hasBody: false, timeout: 300).joined(separator: " ")
            runner.responses[key] = CommandResult(exitCode: 0, stdout: "{\"SpaceReclaimed\":100}\n200")
        }
        let client = ColimaClient(runner: runner, home: "/Users/test", isExecutable: { _ in true })
        let total = try await client.pruneEverything(in: profile)
        XCTAssertEqual(total.reclaimedBytes, 500)
        let paths = runner.calls.compactMap { $0.last }.map { $0.replacingOccurrences(of: "http://localhost", with: "") }
        XCTAssertEqual(paths, ColimaPruneKind.allCases.sorted { order($0) < order($1) }.map(\.path))
    }

    private func order(_ kind: ColimaPruneKind) -> Int {
        [ColimaPruneKind.containers, .networks, .images, .volumes, .buildCache].firstIndex(of: kind) ?? 0
    }

    func testPruneFailureShowsDockerMessage() async {
        let runner = MockRunner()
        let profile = ColimaProfile(name: "default", status: "Running")
        let key = DockerAPI.requestArguments(socket: profile.socketPath(home: "/Users/test"), method: "POST", path: ColimaPruneKind.images.path, hasBody: false, timeout: 300).joined(separator: " ")
        runner.responses[key] = CommandResult(exitCode: 0, stdout: "{\"message\":\"prune already running\"}\n409")
        let client = ColimaClient(runner: runner, home: "/Users/test", isExecutable: { _ in true })
        do {
            _ = try await client.prune(.images, in: profile)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual((error as? DeckError), .commandFailed("prune already running"))
        }
    }

    /// Against the real VM, with things made just for this test. Only with DECK_REAL_COLIMA=1.
    func testLivePruneRemovesAnUnusedVolume() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DECK_REAL_COLIMA"] == "1", "Set DECK_REAL_COLIMA=1 to run against Colima")
        let client = ColimaClient()
        guard let profile = try await client.profiles().first(where: { $0.isRunning && $0.hasDockerSocket }) else { throw XCTSkip("No running Colima VM") }
        // Prune takes every unused volume, so only run when none belong to the person.
        let before = try await client.volumes(profile)
        try XCTSkipUnless(before.isEmpty, "The VM has volumes that are not ours")
        try await client.createVolume("deck-test-prune-vol", in: profile)
        let result = try await client.prune(.volumes, in: profile)
        XCTAssertEqual(result.removed, 1)
        let after = try await client.volumes(profile)
        XCTAssertTrue(after.isEmpty)
    }
}

final class ProcessRunnerPathTests: XCTestCase {
    func testAddsHomebrewToAShortPath() {
        let env = ProcessRunner.environment(base: ["PATH": "/usr/bin:/bin", "HOME": "/Users/test"], extraPath: ProcessRunner.homebrewPath)
        XCTAssertEqual(env["PATH"], "/usr/bin:/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin")
        XCTAssertEqual(env["HOME"], "/Users/test")
    }

    func testKeepsOrderAndSkipsFoldersAlreadyThere() {
        let env = ProcessRunner.environment(base: ["PATH": "/opt/homebrew/bin:/usr/bin"], extraPath: ["/opt/homebrew/bin", "/usr/local/bin"])
        XCTAssertEqual(env["PATH"], "/opt/homebrew/bin:/usr/bin:/usr/local/bin")
    }

    func testNoExtraPathLeavesTheEnvironmentAlone() {
        XCTAssertEqual(ProcessRunner.environment(base: ["PATH": "/usr/bin"], extraPath: []), ["PATH": "/usr/bin"])
    }

    func testMissingPathGetsTheSystemDefaultsFirst() {
        XCTAssertEqual(ProcessRunner.environment(base: [:], extraPath: ["/opt/homebrew/bin"])["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin")
    }

    /// The real bug: a process that starts with a short PATH must still find tools in /opt/homebrew/bin.
    func testRunnerFindsHomebrewToolsFromAShortPath() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/limactl"), "limactl not installed")
        // `env` run by a runner whose own PATH is short prints the PATH the child gets.
        let result = try await ProcessRunner(extraPath: ProcessRunner.homebrewPath).run("/usr/bin/env", ["sh", "-c", "command -v limactl"])
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "/opt/homebrew/bin/limactl")
    }
}
