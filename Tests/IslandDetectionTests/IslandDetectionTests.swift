import AppKit
import Foundation
import IslandCore
import XCTest
@testable import IslandDetection

private final class StubProcessQuery: SystemProcessQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private var desktopApps: [ObservedDesktopApp]
    private var cliProcesses: [ObservedProcess]
    private var argumentsByPID: [Int32: [String]]
    private var processArgumentLookups: [Int32: Int] = [:]

    init(
        desktopApps: [ObservedDesktopApp] = [],
        cliProcesses: [ObservedProcess] = [],
        argumentsByPID: [Int32: [String]] = [:]
    ) {
        self.desktopApps = desktopApps
        self.cliProcesses = cliProcesses
        self.argumentsByPID = argumentsByPID
    }

    func update(
        desktopApps: [ObservedDesktopApp]? = nil,
        cliProcesses: [ObservedProcess]? = nil,
        argumentsByPID: [Int32: [String]]? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        if let desktopApps {
            self.desktopApps = desktopApps
        }
        if let cliProcesses {
            self.cliProcesses = cliProcesses
        }
        if let argumentsByPID {
            self.argumentsByPID = argumentsByPID
        }
    }

    func runningDesktopApps() -> [ObservedDesktopApp] {
        lock.lock()
        defer { lock.unlock() }
        return desktopApps
    }

    func runningCLIProcesses() -> [ObservedProcess] {
        lock.lock()
        defer { lock.unlock() }
        return cliProcesses
    }

    func processArguments(forPID pid: Int32) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        processArgumentLookups[pid, default: 0] += 1
        return argumentsByPID[pid] ?? []
    }

    func argumentLookupCount(forPID pid: Int32) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return processArgumentLookups[pid] ?? 0
    }
}

final class IslandDetectionTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("island-detection-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    func testModuleVersion() {
        XCTAssertEqual(IslandDetectionModule.version, "0.1.0")
    }

    func testDetectorExcludesNonAIAndNonRunningApps() {
        let query = StubProcessQuery(
            desktopApps: [
                ObservedDesktopApp(
                    processIdentifier: 101,
                    bundleIdentifier: "com.apple.Safari",
                    localizedName: "Safari",
                    executableName: "Safari"
                ),
                ObservedDesktopApp(
                    processIdentifier: 102,
                    bundleIdentifier: "com.apple.dt.Xcode",
                    localizedName: "Xcode",
                    executableName: "Xcode"
                ),
                ObservedDesktopApp(
                    processIdentifier: 103,
                    bundleIdentifier: "com.apple.finder",
                    localizedName: "Finder",
                    executableName: "Finder"
                )
            ],
            cliProcesses: [
                ObservedProcess(pid: 201, executableName: "zsh", executablePath: "/bin/zsh"),
                ObservedProcess(pid: 202, executableName: "git", executablePath: "/usr/bin/git")
            ]
        )

        let detector = RunningAIDetector(query: query)
        XCTAssertTrue(detector.detectRunningDesktopAgents().isEmpty)
        XCTAssertTrue(detector.detectRunningCLIAgents().isEmpty)
    }

    func testDetectorMapsRunningDesktopAIAppsWithDeduplication() {
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let query = StubProcessQuery(
            desktopApps: [
                ObservedDesktopApp(
                    processIdentifier: 500,
                    bundleIdentifier: "com.example.unrecognized",
                    localizedName: "ChatGPT",
                    executableName: "ChatGPT"
                ),
                ObservedDesktopApp(
                    processIdentifier: 300,
                    bundleIdentifier: "com.openai.chat",
                    localizedName: "ChatGPT",
                    executableName: "ChatGPT"
                ),
                ObservedDesktopApp(
                    processIdentifier: 301,
                    bundleIdentifier: "com.google.antigravity",
                    localizedName: "Antigravity",
                    executableName: "Antigravity"
                ),
                ObservedDesktopApp(
                    processIdentifier: 302,
                    bundleIdentifier: "com.google.Gemini",
                    localizedName: "Gemini",
                    executableName: "Gemini"
                ),
                ObservedDesktopApp(
                    processIdentifier: 303,
                    bundleIdentifier: "com.apple.Safari",
                    localizedName: "Safari",
                    executableName: "Safari"
                ),
                ObservedDesktopApp(
                    processIdentifier: 304,
                    bundleIdentifier: "com.anthropic.claudefordesktop",
                    localizedName: "Claude",
                    executableName: "Claude"
                ),
                ObservedDesktopApp(
                    processIdentifier: 305,
                    bundleIdentifier: "com.todesktop.230313mzl4w4u92",
                    localizedName: "Cursor",
                    executableName: "Cursor"
                ),
                ObservedDesktopApp(
                    processIdentifier: 306,
                    bundleIdentifier: "com.electron.ollama",
                    localizedName: "Ollama",
                    executableName: "Ollama"
                )
            ]
        )

        let agents = RunningAIDetector(query: query).detectRunningDesktopAgents(now: fixedDate)
        XCTAssertEqual(agents.count, 6)

        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        let antigravity = byID["desktop:antigravity"]
        XCTAssertEqual(antigravity?.company, .google)
        XCTAssertEqual(antigravity?.source, .macApp)
        XCTAssertEqual(antigravity?.status, .active)
        XCTAssertTrue(antigravity?.status.isLiveRunning == true)
        XCTAssertFalse(antigravity?.status.isWorking ?? true)
        XCTAssertEqual(antigravity?.quickActionLabel, "切换窗口")
        XCTAssertEqual(antigravity?.lastUpdated, fixedDate)

        let chatGPT = byID["desktop:chatgpt"]
        XCTAssertEqual(chatGPT?.company, .openai)
        XCTAssertEqual(chatGPT?.processIdentifier, 300)
        XCTAssertEqual(chatGPT?.bundleIdentifier, "com.openai.chat")
        XCTAssertEqual(chatGPT?.status, .active)

        XCTAssertEqual(byID["desktop:gemini"]?.company, .google)
        XCTAssertEqual(byID["desktop:claude"]?.company, .anthropic)
        XCTAssertEqual(byID["desktop:cursor"]?.company, .custom("Cursor"))
        XCTAssertEqual(byID["desktop:ollama"]?.company, .ollama)
    }

    func testDetectorMapsCLIAgentsAndExcludesSelfAndAppBinaries() {
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_123)
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 400,
                    executableName: "AIDynamicIsland",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/AIDynamicIsland"
                ),
                ObservedProcess(
                    pid: 401,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/usr/local/bin/aidi-hook-bridge"
                ),
                ObservedProcess(
                    pid: 402,
                    executableName: "agy",
                    executablePath: "/usr/local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island"
                ),
                ObservedProcess(
                    pid: 403,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex"],
                    workingDirectory: "/Users/dev/workspace/repo-a"
                ),
                ObservedProcess(
                    pid: 404,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex"],
                    workingDirectory: "/Users/dev/workspace/repo-b"
                ),
                ObservedProcess(
                    pid: 405,
                    executableName: "ollama",
                    executablePath: "/opt/homebrew/bin/ollama"
                ),
                ObservedProcess(
                    pid: 408,
                    executableName: "ollama",
                    executablePath: "/opt/homebrew/bin/ollama"
                ),
                ObservedProcess(
                    pid: 406,
                    executableName: "Claude",
                    executablePath: "/Applications/Claude.app/Contents/MacOS/Claude"
                ),
                ObservedProcess(
                    pid: 407,
                    executableName: "Ollama",
                    executablePath: "/Applications/Ollama.app/Contents/MacOS/Ollama"
                )
            ]
        )

        let agents = RunningAIDetector(query: query).detectRunningCLIAgents(now: fixedDate)
        XCTAssertEqual(agents.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        let agy = byID["cli:agy:402"]
        XCTAssertEqual(agy?.company, .google)
        XCTAssertEqual(agy?.source, .agyCLI)
        XCTAssertEqual(agy?.status, .active)
        XCTAssertFalse(agy?.status.isWorking ?? true)
        XCTAssertFalse(agy?.isDeepIntegrated ?? true)
        XCTAssertEqual(agy?.workspacePath, "/Users/dev/workspace/ai-dynamic-island")
        XCTAssertTrue(agy?.subtitle.contains("ai-dynamic-island") == true)
        XCTAssertEqual(agy?.lastUpdated, fixedDate)

        let codexA = byID["cli:codex:403"]
        let codexB = byID["cli:codex:404"]
        XCTAssertEqual(codexA?.company, .openai)
        XCTAssertEqual(codexA?.source, .cliProcess)
        XCTAssertEqual(codexA?.status, .active)
        XCTAssertEqual(codexA?.processIdentifier, 403)
        XCTAssertTrue(codexA?.subtitle.contains("repo-a") == true)
        XCTAssertEqual(codexB?.processIdentifier, 404)
        XCTAssertTrue(codexB?.subtitle.contains("repo-b") == true)

        let ollama = byID["cli:ollama"]
        XCTAssertEqual(ollama?.company, .ollama)
        XCTAssertEqual(ollama?.source, .cliProcess)
        XCTAssertEqual(ollama?.status, .active)
        XCTAssertFalse(ollama?.status.isWorking ?? true)
        XCTAssertEqual(ollama?.quickActionLabel, "查看")
        XCTAssertTrue(ollama?.subtitle.contains("2 个进程") == true)

        XCTAssertNil(byID["cli:claude:406"])
    }

    func testDetectorCountsMultipleInteractiveAgySessionsIncludingAgentViewAndSkipsDaemons() {
        let query = StubProcessQuery(
            desktopApps: [
                ObservedDesktopApp(
                    processIdentifier: 87203,
                    bundleIdentifier: "com.google.Gemini",
                    localizedName: "Gemini",
                    executableName: "Gemini"
                )
            ],
            cliProcesses: [
                ObservedProcess(
                    pid: 34222,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island"
                ),
                ObservedProcess(
                    pid: 84605,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/python-exe"
                ),
                ObservedProcess(
                    pid: 95762,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "agentview"],
                    workingDirectory: "/Users/dev/workspace/agentview-app"
                ),
                ObservedProcess(
                    pid: 95809,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"],
                    workingDirectory: "/Users/dev"
                ),
                ObservedProcess(
                    pid: 95810,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "acp", "--stdio"],
                    workingDirectory: "/Users/dev"
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        let desktop = detector.detectRunningDesktopAgents()
        let cli = detector.detectRunningCLIAgents()

        XCTAssertEqual(desktop.count, 1)
        XCTAssertEqual(cli.count, 3)
        XCTAssertEqual(desktop.count + cli.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: cli.map { ($0.id, $0) })
        XCTAssertEqual(Set(byID.keys), ["cli:agy:34222", "cli:agy:84605", "cli:agy:95762"])
        XCTAssertEqual(byID["cli:agy:34222"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:84605"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:95762"]?.isAgentViewSession, true)
        XCTAssertTrue(byID["cli:agy:34222"]?.subtitle.contains("ai-dynamic-island") == true)
        XCTAssertTrue(byID["cli:agy:84605"]?.subtitle.contains("python-exe") == true)
        XCTAssertTrue(byID["cli:agy:95762"]?.subtitle.contains("agentview-app") == true)
    }

    func testDetectorFlagValueAwareAgySubcommandParsing() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 7001,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--agent", "agent"],
                    workingDirectory: "/Users/dev/workspace/a"
                ),
                ObservedProcess(
                    pid: 7002,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--project", "help"],
                    workingDirectory: "/Users/dev/workspace/b"
                ),
                ObservedProcess(
                    pid: 7003,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "-p", "update"],
                    workingDirectory: "/Users/dev/workspace/c"
                ),
                ObservedProcess(
                    pid: 7004,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--model", "models"],
                    workingDirectory: "/Users/dev/workspace/d"
                ),
                ObservedProcess(
                    pid: 7005,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--log-file", "/tmp/cli.log", "server", "run"],
                    workingDirectory: "/Users/dev/workspace/e"
                ),
                ObservedProcess(
                    pid: 7006,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--model", "pro", "agentview"],
                    workingDirectory: "/Users/dev/workspace/f"
                )
            ]
        )

        let cli = RunningAIDetector(query: query).detectRunningCLIAgents()
        let byID = Dictionary(uniqueKeysWithValues: cli.map { ($0.id, $0) })

        XCTAssertEqual(
            Set(byID.keys),
            ["cli:agy:7001", "cli:agy:7002", "cli:agy:7003", "cli:agy:7004", "cli:agy:7006"]
        )
        XCTAssertNil(byID["cli:agy:7005"])
        XCTAssertEqual(byID["cli:agy:7001"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:7002"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:7003"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:7004"]?.isAgentViewSession, false)
        XCTAssertEqual(byID["cli:agy:7006"]?.isAgentViewSession, true)
    }

    func testDetectorExcludesCodexDaemonsAndHelpersWhileKeepingInteractiveSessions() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 5001,
                    executableName: "codex",
                    executablePath: "/Users/dev/.codex/packages/app-server-daemon/releases/1.0.0/bin/codex",
                    arguments: ["codex", "app-server", "daemon", "pid-update-loop"]
                ),
                ObservedProcess(
                    pid: 5002,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "app-server", "--listen", "unix://", "--analytics-default-enabled", "--managed-daemon"]
                ),
                ObservedProcess(
                    pid: 5003,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "mcp-server"]
                ),
                ObservedProcess(
                    pid: 5004,
                    executableName: "codex",
                    executablePath: "/Users/dev/.codex/packages/app-server-daemon/releases/1.0.0/bin/codex",
                    arguments: ["codex"]
                ),
                ObservedProcess(
                    pid: 5005,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "--daemon"]
                ),
                ObservedProcess(
                    pid: 5006,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "--managed-daemon"]
                ),
                ObservedProcess(
                    pid: 5101,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex"],
                    workingDirectory: "/Users/dev/workspace/repo-a"
                ),
                ObservedProcess(
                    pid: 5102,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "--model", "o3"],
                    workingDirectory: "/Users/dev/workspace/repo-b"
                ),
                ObservedProcess(
                    pid: 5103,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex", "fix bug"],
                    workingDirectory: "/Users/dev/workspace/repo-c"
                )
            ]
        )

        let cli = RunningAIDetector(query: query).detectRunningCLIAgents()
        XCTAssertEqual(Set(cli.map(\.id)), ["cli:codex:5101", "cli:codex:5102", "cli:codex:5103"])
    }

    func testDetectorExcludesNonSessionClaudeGeminiAndOpenAIProcesses() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 6001,
                    executableName: "claude",
                    executablePath: "/opt/homebrew/bin/claude",
                    arguments: ["claude", "mcp"]
                ),
                ObservedProcess(
                    pid: 6002,
                    executableName: "gemini",
                    executablePath: "/opt/homebrew/bin/gemini",
                    arguments: ["gemini", "help"]
                ),
                ObservedProcess(
                    pid: 6003,
                    executableName: "claude",
                    executablePath: "/opt/homebrew/bin/claude",
                    arguments: ["claude", "--daemon"]
                ),
                ObservedProcess(
                    pid: 6004,
                    executableName: "gemini",
                    executablePath: "/opt/homebrew/bin/gemini",
                    arguments: ["gemini", "--managed-daemon"]
                ),
                ObservedProcess(
                    pid: 6005,
                    executableName: "openai",
                    executablePath: "/opt/homebrew/bin/openai",
                    arguments: ["openai", "server"]
                ),
                ObservedProcess(
                    pid: 6101,
                    executableName: "claude",
                    executablePath: "/opt/homebrew/bin/claude",
                    arguments: ["claude", "-p", "hello"],
                    workingDirectory: "/Users/dev/workspace/repo-a"
                ),
                ObservedProcess(
                    pid: 6102,
                    executableName: "gemini",
                    executablePath: "/opt/homebrew/bin/gemini",
                    arguments: ["gemini"],
                    workingDirectory: "/Users/dev/workspace/repo-b"
                )
            ]
        )

        let cli = RunningAIDetector(query: query).detectRunningCLIAgents()
        XCTAssertEqual(Set(cli.map(\.id)), ["cli:claude:6101", "cli:gemini:6102"])
    }

    func testDeepIntegratedAgySocketSessionTakesPrecedenceOverFallback() {
        var state = IslandState()
        let deepSession = AgentInstance(
            id: "cli:agy",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "Active socket session",
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(deepSession)

        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(pid: 900, executableName: "agy", executablePath: "/usr/local/bin/agy")
            ]
        )
        let fallbackAgents = RunningAIDetector(query: query).detectRunningCLIAgents()
        state.replaceDetectedAgents(fromSource: .cliProcess, agents: fallbackAgents)

        XCTAssertEqual(state.allAgents["cli:agy"]?.isDeepIntegrated, true)
        XCTAssertEqual(state.allAgents["cli:agy"]?.status, .thinking)
        XCTAssertEqual(state.allAgents["cli:agy"]?.subtitle, "Active socket session")
    }

    func testMacOSSystemProcessQueryReturnsCurrentProcessWithoutSubprocess() {
        let processes = MacOSSystemProcessQuery().runningCLIProcesses()
        let currentPID = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(processes.isEmpty)
        XCTAssertTrue(processes.contains(where: { $0.pid == currentPID }))
    }

    func testCatalogDiscoveryHelpers() throws {
        let appsDir = try makeTempDirectory()
        let binDir = try makeTempDirectory()
        let fm = FileManager.default

        try fm.createDirectory(at: appsDir.appendingPathComponent("ChatGPT.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appsDir.appendingPathComponent("Antigravity.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: appsDir.appendingPathComponent("Safari.app"), withIntermediateDirectories: true)

        let agyBin = binDir.appendingPathComponent("agy")
        try "#!/bin/sh\n".write(to: agyBin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agyBin.path)

        let codexBin = binDir.appendingPathComponent("codex")
        try "#!/bin/sh\n".write(to: codexBin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codexBin.path)

        let nonExecOllama = binDir.appendingPathComponent("ollama")
        try "not executable".write(to: nonExecOllama, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecOllama.path)

        let randomBin = binDir.appendingPathComponent("my-tool")
        try "#!/bin/sh\n".write(to: randomBin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: randomBin.path)

        let discoveredApps = InstalledAICatalog.installedApplicationNames(in: [appsDir.path])
        XCTAssertEqual(discoveredApps, Set(["ChatGPT", "Antigravity"]))

        let discoveredCLIs = InstalledAICatalog.installedCLINames(in: [binDir.path])
        XCTAssertEqual(discoveredCLIs, Set(["agy", "codex"]))
    }

    func testAgyHookConfigInstallOnNonExistentFile() throws {
        let dir = try makeTempDirectory()
        let configURL = dir.appendingPathComponent("nested/hooks.json")
        let manager = AgyHookConfigManager(configURL: configURL)
        let bridgePath = "/Applications/AI Dynamic Island's/aidi-hook-bridge"

        XCTAssertFalse(manager.isInstalled())
        let backupURL = try manager.install(hookBridgePath: bridgePath)
        XCTAssertNil(backupURL)
        XCTAssertTrue(manager.isInstalled())

        let data = try Data(contentsOf: configURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try XCTUnwrap(root["ai-dynamic-island"] as? [String: Any])
        XCTAssertEqual(entry["enabled"] as? Bool, true)

        let expectedQuoted = "'/Applications/AI Dynamic Island'\\''s/aidi-hook-bridge'"

        for event in ["SessionStart", "PreInvocation", "PostInvocation", "Stop"] {
            let list = try XCTUnwrap(entry[event] as? [[String: Any]])
            XCTAssertEqual(list.count, 1)
            XCTAssertEqual(list[0]["type"] as? String, "command")
            XCTAssertEqual(list[0]["command"] as? String, "\(expectedQuoted) agy-hook --event \(event)")
            XCTAssertEqual(list[0]["timeout"] as? Int, 5)
        }

        let preToolUse = try XCTUnwrap(entry["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(preToolUse.count, 1)
        XCTAssertEqual(preToolUse[0]["matcher"] as? String, "*")
        let preHooks = try XCTUnwrap(preToolUse[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(preHooks[0]["type"] as? String, "command")
        XCTAssertEqual(preHooks[0]["command"] as? String, "\(expectedQuoted) agy-hook --event PreToolUse --timeout 115 --mode notify-only")
        XCTAssertEqual(preHooks[0]["timeout"] as? Int, 120)
        XCTAssertTrue(manager.hasUniversalPreToolUseMatcher())
        XCTAssertEqual(manager.currentApprovalMode(), .notifyOnly)

        let postToolUse = try XCTUnwrap(entry["PostToolUse"] as? [[String: Any]])
        XCTAssertEqual(postToolUse.count, 1)
        XCTAssertEqual(postToolUse[0]["matcher"] as? String, "*")
        let postHooks = try XCTUnwrap(postToolUse[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(postHooks[0]["type"] as? String, "command")
        XCTAssertEqual(postHooks[0]["command"] as? String, "\(expectedQuoted) agy-hook --event PostToolUse")
        XCTAssertEqual(postHooks[0]["timeout"] as? Int, 5)
    }

    func testAgyHookConfigMergeBackupAndUninstallPreservesSiblings() throws {
        let dir = try makeTempDirectory()
        let configURL = dir.appendingPathComponent("hooks.json")
        let originalJSON = """
        {
          "custom-sibling": {
            "enabled": true,
            "Stop": [
              { "type": "command", "command": "echo done", "timeout": 3 }
            ]
          }
        }
        """
        try originalJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let manager = AgyHookConfigManager(configURL: configURL)
        XCTAssertFalse(manager.isInstalled())

        let preview = try manager.previewMergedJSON(hookBridgePath: "/usr/local/bin/aidi-hook-bridge")
        let previewRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any]
        )
        XCTAssertNotNil(previewRoot["custom-sibling"])
        XCTAssertNotNil(previewRoot["ai-dynamic-island"])
        XCTAssertFalse(manager.isInstalled())

        let backupURL = try XCTUnwrap(manager.install(hookBridgePath: "/usr/local/bin/aidi-hook-bridge"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertTrue(backupURL.lastPathComponent.hasSuffix(".bak"))
        XCTAssertEqual(try String(contentsOf: backupURL, encoding: .utf8), originalJSON)
        XCTAssertTrue(manager.isInstalled())

        let secondBackupURL = try XCTUnwrap(manager.install(hookBridgePath: "/opt/bin/aidi-hook-bridge"))
        XCTAssertNotEqual(backupURL, secondBackupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondBackupURL.path))

        try manager.uninstall()
        XCTAssertFalse(manager.isInstalled())

        let afterData = try Data(contentsOf: configURL)
        let afterRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: afterData) as? [String: Any])
        XCTAssertNil(afterRoot["ai-dynamic-island"])
        let sibling = try XCTUnwrap(afterRoot["custom-sibling"] as? [String: Any])
        XCTAssertEqual(sibling["enabled"] as? Bool, true)
    }

    func testAgyHookConfigErrorHandlingAndDisabledState() throws {
        let dir = try makeTempDirectory()
        let configURL = dir.appendingPathComponent("hooks.json")
        let manager = AgyHookConfigManager(configURL: configURL)

        XCTAssertNoThrow(try manager.uninstall())
        XCTAssertThrowsError(try manager.install(hookBridgePath: "   ")) { error in
            XCTAssertEqual(error as? AgyHookConfigError, .invalidHookBridgePath)
        }

        try "{not-valid-json".write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(manager.isInstalled())
        XCTAssertThrowsError(try manager.install(hookBridgePath: "/usr/local/bin/aidi-hook-bridge")) { error in
            XCTAssertEqual(error as? AgyHookConfigError, .invalidExistingJSON(configURL))
        }
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), "{not-valid-json")

        let disabledJSON = #"{"ai-dynamic-island": {"enabled": false}}"#
        try disabledJSON.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(manager.isInstalled())
    }

    @MainActor
    func testRunningMacAIMonitorEventDrivenAndSleepWake() {
        let center = NotificationCenter()
        let query = StubProcessQuery(
            desktopApps: [
                ObservedDesktopApp(
                    processIdentifier: 1001,
                    bundleIdentifier: "com.openai.chat",
                    localizedName: "ChatGPT",
                    executableName: "ChatGPT"
                )
            ],
            cliProcesses: [
                ObservedProcess(pid: 2001, executableName: "codex", executablePath: "/opt/homebrew/bin/codex")
            ]
        )

        let monitor = RunningMacAIMonitor(
            detector: RunningAIDetector(query: query),
            cliScanInterval: 60.0,
            notificationCenter: center
        )

        var desktopUpdates: [[AgentInstance]] = []
        var cliUpdates: [[AgentInstance]] = []
        monitor.onDesktopAgentsChanged = { desktopUpdates.append($0) }
        monitor.onCLIAgentsChanged = { cliUpdates.append($0) }

        monitor.start()
        XCTAssertTrue(monitor.isRunning)
        XCTAssertEqual(desktopUpdates.count, 1)
        XCTAssertEqual(desktopUpdates.last?.map(\.id), ["desktop:chatgpt"])
        XCTAssertEqual(cliUpdates.count, 1)
        XCTAssertEqual(cliUpdates.last?.map(\.id), ["cli:codex:2001"])

        // Unchanged launch notification should not emit duplicate snapshot.
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        XCTAssertEqual(desktopUpdates.count, 1)

        // New AI app launch should trigger desktop update.
        query.update(desktopApps: [
            ObservedDesktopApp(
                processIdentifier: 1001,
                bundleIdentifier: "com.openai.chat",
                localizedName: "ChatGPT",
                executableName: "ChatGPT"
            ),
            ObservedDesktopApp(
                processIdentifier: 1002,
                bundleIdentifier: "com.google.antigravity",
                localizedName: "Antigravity",
                executableName: "Antigravity"
            )
        ])
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        XCTAssertEqual(desktopUpdates.count, 2)
        XCTAssertEqual(desktopUpdates.last?.map(\.id), ["desktop:antigravity", "desktop:chatgpt"])

        // Sleep pauses monitoring flag; wake resumes and refreshes.
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertTrue(monitor.isScreenAsleep)

        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(monitor.isScreenAsleep)
        XCTAssertEqual(desktopUpdates.count, 3)
        XCTAssertEqual(cliUpdates.count, 2)

        monitor.stop()
        XCTAssertFalse(monitor.isRunning)
    }

    @MainActor
    func testUserPresenceMonitorLockSleepWakeUnlockAndStopCleanup() {
        let workspaceCenter = NotificationCenter()
        let distributedCenter = NotificationCenter()
        let monitor = UserPresenceMonitor(
            workspaceNotificationCenter: workspaceCenter,
            distributedNotificationCenter: distributedCenter
        )

        var awayCount = 0
        var returnedCount = 0
        monitor.onUserAway = { awayCount += 1 }
        monitor.onUserReturned = { returnedCount += 1 }

        monitor.start()
        XCTAssertTrue(monitor.isRunning)
        XCTAssertFalse(monitor.isUserAway)

        // Lock -> duplicate lock -> unlock -> duplicate unlock
        distributedCenter.post(name: UserPresenceMonitor.screenLockedNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(awayCount, 1)
        XCTAssertEqual(returnedCount, 0)

        distributedCenter.post(name: UserPresenceMonitor.screenLockedNotification, object: nil)
        XCTAssertEqual(awayCount, 1)

        distributedCenter.post(name: UserPresenceMonitor.screenUnlockedNotification, object: nil)
        XCTAssertFalse(monitor.isUserAway)
        XCTAssertEqual(awayCount, 1)
        XCTAssertEqual(returnedCount, 1)

        distributedCenter.post(name: UserPresenceMonitor.screenUnlockedNotification, object: nil)
        XCTAssertEqual(returnedCount, 1)

        // Screen sleep -> wake
        workspaceCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(awayCount, 2)

        workspaceCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(monitor.isUserAway)
        XCTAssertEqual(returnedCount, 2)

        // Combined lock + system sleep -> wake stays away -> unlock fires returned once
        distributedCenter.post(name: UserPresenceMonitor.screenLockedNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(awayCount, 3)

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(awayCount, 3)

        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(returnedCount, 2)

        workspaceCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertTrue(monitor.isUserAway)
        XCTAssertEqual(returnedCount, 2)

        distributedCenter.post(name: UserPresenceMonitor.screenUnlockedNotification, object: nil)
        XCTAssertFalse(monitor.isUserAway)
        XCTAssertEqual(returnedCount, 3)

        // Stop removes observers so subsequent events are ignored
        monitor.stop()
        XCTAssertFalse(monitor.isRunning)

        distributedCenter.post(name: UserPresenceMonitor.screenLockedNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        distributedCenter.post(name: UserPresenceMonitor.screenUnlockedNotification, object: nil)
        XCTAssertFalse(monitor.isUserAway)
        XCTAssertEqual(awayCount, 3)
        XCTAssertEqual(returnedCount, 3)
    }

    func testAgyHookConfigCustomTimeoutClampingAndCurrentLookup() throws {
        let dir = try makeTempDirectory()
        let configURL = dir.appendingPathComponent("hooks.json")
        let manager = AgyHookConfigManager(configURL: configURL)
        let bridgePath = "/usr/local/bin/aidi-hook-bridge"

        XCTAssertNil(manager.currentApprovalTimeoutSeconds())

        _ = try manager.install(hookBridgePath: bridgePath, approvalTimeoutSeconds: 300, approvalMode: .strict)
        XCTAssertEqual(manager.currentApprovalTimeoutSeconds(), 300)
        XCTAssertEqual(manager.currentApprovalMode(), .strict)
        XCTAssertTrue(manager.hasUniversalPreToolUseMatcher())

        let data = try Data(contentsOf: configURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try XCTUnwrap(root["ai-dynamic-island"] as? [String: Any])
        let preToolUse = try XCTUnwrap(entry["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(preToolUse[0]["matcher"] as? String, "*")
        let preHooks = try XCTUnwrap(preToolUse[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(preHooks[0]["command"] as? String, "'\(bridgePath)' agy-hook --event PreToolUse --timeout 300 --mode strict")
        XCTAssertEqual(preHooks[0]["timeout"] as? Int, 305)

        let clampedLowJSON = try manager.previewMergedJSON(hookBridgePath: bridgePath, approvalTimeoutSeconds: 10)
        let clampedLowRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(clampedLowJSON.utf8)) as? [String: Any])
        let lowEntry = try XCTUnwrap(clampedLowRoot["ai-dynamic-island"] as? [String: Any])
        let lowPre = try XCTUnwrap(lowEntry["PreToolUse"] as? [[String: Any]])
        let lowHooks = try XCTUnwrap(lowPre[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(lowHooks[0]["command"] as? String, "'\(bridgePath)' agy-hook --event PreToolUse --timeout 30 --mode notify-only")
        XCTAssertEqual(lowHooks[0]["timeout"] as? Int, 35)

        let clampedHighJSON = try manager.previewMergedJSON(hookBridgePath: bridgePath, approvalTimeoutSeconds: 5000, approvalMode: .notifyOnly)
        let clampedHighRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(clampedHighJSON.utf8)) as? [String: Any])
        let highEntry = try XCTUnwrap(clampedHighRoot["ai-dynamic-island"] as? [String: Any])
        let highPre = try XCTUnwrap(highEntry["PreToolUse"] as? [[String: Any]])
        let highHooks = try XCTUnwrap(highPre[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(highHooks[0]["command"] as? String, "'\(bridgePath)' agy-hook --event PreToolUse --timeout 1800 --mode notify-only")
        XCTAssertEqual(highHooks[0]["timeout"] as? Int, 1805)

        // Legacy run_command matcher is detected as non-universal
        let fallbackJSON = """
        {
          "ai-dynamic-island": {
            "enabled": true,
            "PreToolUse": [
              {
                "matcher": "run_command",
                "hooks": [
                  { "type": "command", "command": "'\(bridgePath)' agy-hook --event PreToolUse", "timeout": 245 }
                ]
              }
            ]
          }
        }
        """
        try fallbackJSON.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(manager.currentApprovalTimeoutSeconds(), 240)
        XCTAssertFalse(manager.hasUniversalPreToolUseMatcher())
        XCTAssertNil(manager.currentApprovalMode())

        // Disabled entry counts as not installed
        let disabledJSON = """
        {
          "ai-dynamic-island": {
            "enabled": false,
            "PreToolUse": [
              {
                "matcher": "run_command",
                "hooks": [
                  { "type": "command", "command": "'\(bridgePath)' agy-hook --event PreToolUse --timeout 300", "timeout": 305 }
                ]
              }
            ]
          }
        }
        """
        try disabledJSON.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNil(manager.currentApprovalTimeoutSeconds())
    }

    func testHasActiveChildProcessIgnoresHookBridgeAndDetectsRealChild() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 500,
                    parentPID: 100,
                    executableName: "agy",
                    executablePath: "/usr/local/bin/agy"
                ),
                ObservedProcess(
                    pid: 501,
                    parentPID: 500,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge"
                )
            ]
        )
        let detector = RunningAIDetector(query: query)
        XCTAssertFalse(detector.hasActiveChildProcess(forParentPIDs: [500]))

        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: 500,
                    parentPID: 100,
                    executableName: "agy",
                    executablePath: "/usr/local/bin/agy"
                ),
                ObservedProcess(
                    pid: 502,
                    parentPID: 500,
                    executableName: "swift",
                    executablePath: "/usr/bin/swift"
                )
            ]
        )
        XCTAssertTrue(detector.hasActiveChildProcess(forParentPIDs: [500]))
        XCTAssertFalse(detector.hasActiveChildProcess(forParentPIDs: [999]))
    }

    func testHasNewChildProcessIgnoresPersistentMCPBaselineAndDetectsNewCommandChild() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 61054,
                    parentPID: 46261,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 61057,
                    parentPID: 61054,
                    executableName: "node",
                    executablePath: "/opt/homebrew/bin/node",
                    arguments: ["npm", "exec", "@modelcontextprotocol/server-gdrive"]
                )
            ]
        )
        let detector = RunningAIDetector(query: query)
        let baseline = detector.activeChildPIDs(forParentPIDs: [61054])
        XCTAssertEqual(baseline, [61057])

        // Only persistent MCP server child running -> NOT a new command child!
        XCTAssertFalse(detector.hasNewChildProcess(forParentPIDs: [61054], excludingBaselinePIDs: baseline))

        // New zsh command child spawns after approval -> detected immediately!
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: 61054,
                    parentPID: 46261,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 61057,
                    parentPID: 61054,
                    executableName: "node",
                    executablePath: "/opt/homebrew/bin/node"
                ),
                ObservedProcess(
                    pid: 99245,
                    parentPID: 61054,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                )
            ]
        )
        XCTAssertTrue(detector.hasNewChildProcess(forParentPIDs: [61054], excludingBaselinePIDs: baseline))
    }

    func testMatchCLIAgentSupportsSelfUpdateSuffixesAndInstalledCLINamesStaysStrict() throws {
        XCTAssertEqual(InstalledAICatalog.matchCLIAgent(executableName: "agy.1797957813389169000.old")?.id, "agy")
        XCTAssertEqual(InstalledAICatalog.matchCLIAgent(executableName: "agy.old")?.id, "agy")
        XCTAssertEqual(InstalledAICatalog.matchCLIAgent(executableName: "codex.12345.bak")?.id, "codex")
        XCTAssertNil(InstalledAICatalog.matchCLIAgent(executableName: "agy.sh"))
        XCTAssertNil(InstalledAICatalog.matchCLIAgent(executableName: "agy-web-ui"))
        XCTAssertNil(
            InstalledAICatalog.matchCLIAgent(
                executableName: "agy.1797957813389169000.old",
                allowSelfUpdateSuffix: false
            )
        )

        let tempDir = try makeTempDirectory()
        let fm = FileManager.default
        for name in ["agy", "agy.1797957813389169000.old", "codex.12345.old"] {
            let fileURL = tempDir.appendingPathComponent(name)
            try "#!/bin/sh\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
        }

        let discovered = InstalledAICatalog.installedCLINames(in: [tempDir.path])
        XCTAssertEqual(discovered, Set(["agy"]))
    }

    func testDetectRunningCLIAgentsIncludesSelfUpdatedAgySessionAlongsideFreshAgySession() {
        let sharedWorkspace = "/Users/dev/workspace/ai-dynamic-island"
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 90441,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: sharedWorkspace,
                    controllingTTY: "ttys000"
                ),
                ObservedProcess(
                    pid: 1075,
                    executableName: "agy.1797957813389169000.old",
                    executablePath: "/Users/dev/.local/bin/agy.1797957813389169000.old",
                    arguments: ["agy"],
                    workingDirectory: sharedWorkspace,
                    controllingTTY: "ttys006"
                ),
                ObservedProcess(
                    pid: 1076,
                    executableName: "agy.1797957813389169000.old",
                    executablePath: "/Users/dev/.local/bin/agy.1797957813389169000.old",
                    arguments: ["agy", "server", "run"],
                    workingDirectory: sharedWorkspace
                )
            ]
        )

        let agents = RunningAIDetector(query: query).detectRunningCLIAgents()
        XCTAssertEqual(agents.count, 2)
        XCTAssertTrue(agents.allSatisfy { $0.name == "agy CLI" })
        XCTAssertEqual(Set(agents.compactMap(\.processIdentifier)), Set([1075, 90441]))
        XCTAssertEqual(Set(agents.map(\.id)), Set(["cli:agy:1075", "cli:agy:90441"]))
        XCTAssertFalse(agents.contains(where: { $0.processIdentifier == 1076 }))
    }

    func testActiveChildPIDsTraversesDirectAndMultiLevelDescendants() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 150,
                    parentPID: 100,
                    executableName: "node",
                    executablePath: "/opt/homebrew/bin/node"
                ),
                ObservedProcess(
                    pid: 200,
                    parentPID: 100,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec"
                ),
                ObservedProcess(
                    pid: 300,
                    parentPID: 200,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                ),
                ObservedProcess(
                    pid: 400,
                    parentPID: 300,
                    executableName: "swift",
                    executablePath: "/usr/bin/swift"
                ),
                ObservedProcess(
                    pid: 900,
                    parentPID: 800,
                    executableName: "git",
                    executablePath: "/usr/bin/git"
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100]), Set([150, 200, 300, 400]))
        XCTAssertTrue(detector.hasActiveChildProcess(forParentPIDs: [100]))
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100, 200]), Set([150, 300, 400]))
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: []), Set())
    }

    func testHasNewChildProcessDetectsGrandchildUnderBaselineHelper() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 200,
                    parentPID: 100,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec"
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        let baseline = detector.activeChildPIDs(forParentPIDs: [100])
        XCTAssertEqual(baseline, Set([200]))
        XCTAssertFalse(detector.hasNewChildProcess(forParentPIDs: [100], excludingBaselinePIDs: baseline))

        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 200,
                    parentPID: 100,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec"
                ),
                ObservedProcess(
                    pid: 300,
                    parentPID: 200,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                ),
                ObservedProcess(
                    pid: 400,
                    parentPID: 300,
                    executableName: "swift",
                    executablePath: "/usr/bin/swift"
                )
            ]
        )

        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100]), Set([200, 300, 400]))
        XCTAssertTrue(detector.hasNewChildProcess(forParentPIDs: [100], excludingBaselinePIDs: baseline))
    }

    func testActiveChildPIDsPrunesExcludedProcessesAndTheirDescendants() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 201,
                    parentPID: 100,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge"
                ),
                ObservedProcess(
                    pid: 301,
                    parentPID: 201,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                ),
                ObservedProcess(
                    pid: 202,
                    parentPID: 100,
                    executableName: "AIDynamicIsland",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/AIDynamicIsland"
                ),
                ObservedProcess(
                    pid: 302,
                    parentPID: 202,
                    executableName: "swift",
                    executablePath: "/usr/bin/swift"
                ),
                ObservedProcess(
                    pid: 203,
                    parentPID: 100,
                    executableName: "helper-alias",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge"
                ),
                ObservedProcess(
                    pid: 303,
                    parentPID: 203,
                    executableName: "python3",
                    executablePath: "/usr/bin/python3"
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100]), Set())
        XCTAssertFalse(detector.hasActiveChildProcess(forParentPIDs: [100]))
        XCTAssertFalse(detector.hasNewChildProcess(forParentPIDs: [100], excludingBaselinePIDs: []))

        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 201,
                    parentPID: 100,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge"
                ),
                ObservedProcess(
                    pid: 301,
                    parentPID: 201,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                ),
                ObservedProcess(
                    pid: 210,
                    parentPID: 100,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec"
                ),
                ObservedProcess(
                    pid: 310,
                    parentPID: 210,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge"
                ),
                ObservedProcess(
                    pid: 410,
                    parentPID: 310,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                )
            ]
        )

        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100]), Set([210]))
        XCTAssertTrue(detector.hasNewChildProcess(forParentPIDs: [100], excludingBaselinePIDs: []))
    }

    func testActiveChildPIDsHandlesCyclesAndNonPositivePIDsSafely() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 100,
                    parentPID: 100,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy"
                ),
                ObservedProcess(
                    pid: 200,
                    parentPID: 100,
                    executableName: "helper-a",
                    executablePath: "/usr/local/bin/helper-a"
                ),
                ObservedProcess(
                    pid: 300,
                    parentPID: 200,
                    executableName: "helper-b",
                    executablePath: "/usr/local/bin/helper-b"
                ),
                ObservedProcess(
                    pid: 200,
                    parentPID: 300,
                    executableName: "helper-a",
                    executablePath: "/usr/local/bin/helper-a"
                ),
                ObservedProcess(
                    pid: 400,
                    parentPID: 300,
                    executableName: "zsh",
                    executablePath: "/bin/zsh"
                ),
                ObservedProcess(
                    pid: 0,
                    parentPID: 100,
                    executableName: "invalid-zero",
                    executablePath: "/bin/invalid-zero"
                ),
                ObservedProcess(
                    pid: -5,
                    parentPID: 100,
                    executableName: "invalid-negative",
                    executablePath: "/bin/invalid-negative"
                ),
                ObservedProcess(
                    pid: 500,
                    parentPID: 0,
                    executableName: "launchd",
                    executablePath: "/sbin/launchd"
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [100]), Set([200, 300, 400]))
        XCTAssertEqual(detector.activeChildPIDs(forParentPIDs: [0, -1]), Set())
    }

    func testSharedAgyServerPIDsMatchesOnlyDaemonServerProcesses() {
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 1001,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/Users/dev/.gemini/daemon/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 1002,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--log-file", "/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 1003,
                    executableName: "agy.1797957813389169000.old",
                    executablePath: "/Users/dev/.local/bin/agy.1797957813389169000.old",
                    arguments: ["agy", "server", "run"]
                ),
                ObservedProcess(
                    pid: 1004,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"]
                ),
                ObservedProcess(
                    pid: 1005,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "usage", "--json"]
                ),
                ObservedProcess(
                    pid: 1006,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "agentview"]
                ),
                ObservedProcess(
                    pid: 1007,
                    executableName: "agy",
                    executablePath: "/Applications/Antigravity.app/Contents/MacOS/agy",
                    arguments: ["agy", "server", "run"]
                ),
                ObservedProcess(
                    pid: 1008,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "--project", "server"]
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        XCTAssertEqual(detector.sharedAgyServerPIDs(), Set([1001, 1002, 1003]))
        XCTAssertEqual(
            detector.activeChildPIDs(forParentPIDs: [], includingSharedAgyServers: true),
            Set()
        )
    }

    func testCommandArgumentsMatchesPreviewRulesAndAvoidsShortCommandFalsePositives() {
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id abc"],
                matchCommandPreview: "python3 workflow_cli.py wt-verify --conv-id abc"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "cd /repo &&   swift   test\n--filter Foo"],
                matchCommandPreview: "swift test --filter Foo"
            )
        )

        let fullCommand = "python3 /Users/dev/workspace/ai-dynamic-island/scripts/workflow_cli.py wt-verify --worktree /Users/dev/workspace/ai-dynamic-island/.worktrees/feature --conv-id 123456"
        let truncatedPreview = String(fullCommand.prefix(140)) + "..."
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", fullCommand],
                matchCommandPreview: truncatedPreview
            )
        )

        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["/usr/bin/lsof", "-i"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "lsof"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["zsh", "-c", "echo ls"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["node", "script.js", "--conv", "id"],
                matchCommandPreview: "id"
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["zsh", "-c", "echo hi > cat"],
                matchCommandPreview: "cat"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["zsh", "-c", "cd /tmp && ls; echo done"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["zsh", "-c", "ls"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/ls", "-la"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "ls; pwd"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertTrue(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "cd /tmp && ls"],
                matchCommandPreview: "ls"
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "echo hi"],
                matchCommandPreview: "   "
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                ["/bin/zsh", "-c", "echo hi"],
                matchCommandPreview: ""
            )
        )
        XCTAssertFalse(
            RunningAIDetector.commandArguments(
                [],
                matchCommandPreview: "swift test"
            )
        )
    }

    func testDetectStartedCommandToolsSharedServerIsolationMatchingAndPruning() {
        let serverPID: Int32 = 500
        let baselineChildPID: Int32 = 510
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: baselineChildPID,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                )
            ]
        )

        let detector = RunningAIDetector(query: query)
        let baseline = detector.activeChildPIDs(forParentPIDs: [], includingSharedAgyServers: true)
        XCTAssertEqual(baseline, Set([baselineChildPID]))

        let checkA = RunningAIDetector.CommandExecutionCheck(
            toolCallID: "tool-a",
            dedicatedParentPIDs: [],
            baselinePIDs: baseline,
            commandPreview: "python3 workflow_cli.py wt-verify"
        )
        let checkA2 = RunningAIDetector.CommandExecutionCheck(
            toolCallID: "tool-a2",
            dedicatedParentPIDs: [],
            baselinePIDs: baseline,
            commandPreview: "python3 workflow_cli.py wt-verify --conv-id conv-a"
        )

        // Baseline child under agy server must not satisfy either check.
        XCTAssertEqual(
            detector.detectStartedCommandTools([checkA]),
            ["tool-a": false]
        )
        XCTAssertFalse(
            detector.hasMatchingCommandChildProcess(
                forSharedServerPIDs: [serverPID],
                excludingBaselinePIDs: baseline,
                commandPreview: "python3 workflow_cli.py wt-verify"
            )
        )

        // Conversation B spawns `swift test` and aidi-hook-bridge carries A's command:
        // neither should falsely match Conversation A.
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: baselineChildPID,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                ),
                ObservedProcess(
                    pid: 520,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: []
                ),
                ObservedProcess(
                    pid: 530,
                    parentPID: serverPID,
                    executableName: "aidi-hook-bridge",
                    executablePath: "/Applications/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge",
                    arguments: ["aidi-hook-bridge", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                ),
                ObservedProcess(
                    pid: 531,
                    parentPID: 530,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                )
            ],
            argumentsByPID: [
                520: ["/bin/zsh", "-c", "swift test"]
            ]
        )

        XCTAssertEqual(
            detector.detectStartedCommandTools([checkA, checkA2]),
            ["tool-a": false, "tool-a2": false]
        )
        // Multiple checks in one sweep should cache processArguments(forPID:) per PID.
        XCTAssertEqual(query.argumentLookupCount(forPID: 520), 1)
        XCTAssertFalse(
            detector.hasMatchingCommandChildProcess(
                forSharedServerPIDs: [serverPID],
                excludingBaselinePIDs: baseline,
                commandPreview: "python3 workflow_cli.py wt-verify"
            )
        )

        // Conversation A spawns sandbox-exec -> zsh (with queried argv fallback).
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 520,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "swift test"]
                ),
                ObservedProcess(
                    pid: 540,
                    parentPID: serverPID,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec",
                    arguments: []
                ),
                ObservedProcess(
                    pid: 541,
                    parentPID: 540,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: []
                )
            ],
            argumentsByPID: [
                540: ["/usr/bin/sandbox-exec", "-f", "/tmp/profile"],
                541: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
            ]
        )

        XCTAssertEqual(
            detector.detectStartedCommandTools([checkA]),
            ["tool-a": true]
        )
        XCTAssertTrue(
            detector.hasMatchingCommandChildProcess(
                forSharedServerPIDs: [serverPID],
                excludingBaselinePIDs: baseline,
                commandPreview: "python3 workflow_cli.py wt-verify"
            )
        )

        // Inline ObservedProcess.arguments match also succeeds without querying processArguments.
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 550,
                    parentPID: serverPID,
                    executableName: "sandbox-exec",
                    executablePath: "/usr/bin/sandbox-exec",
                    arguments: ["/usr/bin/sandbox-exec", "-f", "/tmp/profile"]
                ),
                ObservedProcess(
                    pid: 551,
                    parentPID: 550,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                )
            ],
            argumentsByPID: [:]
        )

        XCTAssertEqual(
            detector.detectStartedCommandTools([checkA]),
            ["tool-a": true]
        )
        XCTAssertEqual(query.argumentLookupCount(forPID: 551), 0)
    }

    func testDetectStartedCommandToolsFallsThroughFromIdleDedicatedParentToSharedServer() {
        let tuiPID: Int32 = 100
        let serverPID: Int32 = 500
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: tuiPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"]
                ),
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                )
            ]
        )
        let detector = RunningAIDetector(query: query)
        let baseline = detector.activeChildPIDs(forParentPIDs: [tuiPID], includingSharedAgyServers: true)
        let check = RunningAIDetector.CommandExecutionCheck(
            toolCallID: "tool-tui-plus-server",
            dedicatedParentPIDs: [tuiPID],
            baselinePIDs: baseline,
            commandPreview: "python3 workflow_cli.py wt-verify"
        )

        XCTAssertEqual(detector.detectStartedCommandTools([check]), ["tool-tui-plus-server": false])

        // TUI itself stays idle, while agy server spawns the matching command.
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: tuiPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"]
                ),
                ObservedProcess(
                    pid: serverPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 560,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                )
            ]
        )

        XCTAssertEqual(detector.detectStartedCommandTools([check]), ["tool-tui-plus-server": true])
    }

    func testDetectStartedCommandToolsStopsDedicatedTraversalAtSharedAgyServer() {
        let tuiPID: Int32 = 100
        let serverPID: Int32 = 500
        let query = StubProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: tuiPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"]
                ),
                ObservedProcess(
                    pid: serverPID,
                    parentPID: tuiPID,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 560,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "swift test"]
                )
            ]
        )
        let detector = RunningAIDetector(query: query)
        let check = RunningAIDetector.CommandExecutionCheck(
            toolCallID: "tool-ancestor-tui",
            dedicatedParentPIDs: [tuiPID],
            baselinePIDs: [],
            commandPreview: "python3 workflow_cli.py wt-verify"
        )

        // Even though serverPID is a child of tuiPID, traversal must stop at serverPID
        // so unrelated server children cannot bypass argv matching.
        XCTAssertEqual(detector.detectStartedCommandTools([check]), ["tool-ancestor-tui": false])

        // A matching command under serverPID still resolves to true via argv matching.
        query.update(
            cliProcesses: [
                ObservedProcess(
                    pid: tuiPID,
                    parentPID: 1,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"]
                ),
                ObservedProcess(
                    pid: serverPID,
                    parentPID: tuiPID,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["/Users/dev/.local/bin/agy", "--log-file=/tmp/cli-server.log", "server", "run"]
                ),
                ObservedProcess(
                    pid: 561,
                    parentPID: serverPID,
                    executableName: "zsh",
                    executablePath: "/bin/zsh",
                    arguments: ["/bin/zsh", "-c", "python3 workflow_cli.py wt-verify --conv-id conv-a"]
                )
            ]
        )
        XCTAssertEqual(detector.detectStartedCommandTools([check]), ["tool-ancestor-tui": true])
    }
}
