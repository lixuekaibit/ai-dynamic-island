import Foundation
import IslandCore
import XCTest
@testable import IslandDetection

private final class StubMetadataProcessQuery: SystemProcessQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private var cliProcesses: [ObservedProcess]

    init(cliProcesses: [ObservedProcess] = []) {
        self.cliProcesses = cliProcesses
    }

    func update(cliProcesses: [ObservedProcess]) {
        lock.lock()
        defer { lock.unlock() }
        self.cliProcesses = cliProcesses
    }

    func runningDesktopApps() -> [ObservedDesktopApp] {
        []
    }

    func runningCLIProcesses() -> [ObservedProcess] {
        lock.lock()
        defer { lock.unlock() }
        return cliProcesses
    }
}

private final class StubTerminalMetadataResolver: TerminalMetadataResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var zellijResponses: [String: [String: ResolvedMultiplexerPane]]
    private var tmuxResponses: [String: [String: ResolvedMultiplexerPane]]
    private(set) var zellijCalls: [(sessionName: String, hint: String?)] = []
    private(set) var tmuxCalls: [(socketPath: String?, hint: String?)] = []

    init(
        zellijResponses: [String: [String: ResolvedMultiplexerPane]] = [:],
        tmuxResponses: [String: [String: ResolvedMultiplexerPane]] = [:]
    ) {
        self.zellijResponses = zellijResponses
        self.tmuxResponses = tmuxResponses
    }

    func setZellijResponse(sessionName: String, panes: [String: ResolvedMultiplexerPane]) {
        lock.lock()
        defer { lock.unlock() }
        zellijResponses[sessionName] = panes
    }

    func resolveZellijPanes(
        sessionName: String,
        zellijExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane] {
        lock.lock()
        defer { lock.unlock() }
        zellijCalls.append((sessionName: sessionName, hint: zellijExecutableHint))
        return zellijResponses[sessionName] ?? [:]
    }

    func resolveTmuxPanes(
        socketPath: String?,
        tmuxExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane] {
        lock.lock()
        defer { lock.unlock() }
        tmuxCalls.append((socketPath: socketPath, hint: tmuxExecutableHint))
        return tmuxResponses[socketPath ?? ""] ?? [:]
    }
}

final class TerminalMetadataTests: XCTestCase {
    func testParseZellijListPanesJSONFiltersPluginsAndExitedAndComputesSplitPane() {
        let json = """
        [
          {"id":0,"is_plugin":false,"title":"agy 1","tab_id":0,"tab_position":0,"tab_name":"󰆍 01:CORE","exited":false},
          {"id":1,"is_plugin":true,"title":"tab-bar","tab_id":0,"tab_position":0,"tab_name":"󰆍 01:CORE"},
          {"id":2,"is_plugin":true,"title":"status-bar","tab_id":0,"tab_position":0,"tab_name":"󰆍 01:CORE"},
          {"id":3,"is_plugin":false,"title":"agy 2","tab_id":0,"tab_position":0,"tab_name":"󰆍 01:CORE"},
          {"id":4,"is_plugin":false,"title":"old shell","tab_id":0,"tab_position":0,"tab_name":"󰆍 01:CORE","exited":true},
          {"id":7,"is_plugin":false,"title":"[ SYS // LOGS ]","tab_id":1,"tab_position":1,"tab_name":"02:LOGS"},
          {"id":8,"is_plugin":true,"title":"compact-bar","tab_id":1,"tab_position":1,"tab_name":"02:LOGS"},
          {"id":9,"is_plugin":false,"title":"   ","tab_position":2,"tab_name":"03:MISC"}
        ]
        """

        let parsed = TerminalMetadataParser.parseZellijListPanesJSON(Data(json.utf8))
        XCTAssertEqual(parsed.count, 4)

        XCTAssertEqual(
            parsed["0"],
            ResolvedMultiplexerPane(
                paneID: "0",
                paneTitle: "agy 1",
                tabName: "󰆍 01:CORE",
                sessionName: nil,
                isSplitPane: true
            )
        )
        XCTAssertEqual(
            parsed["3"],
            ResolvedMultiplexerPane(
                paneID: "3",
                paneTitle: "agy 2",
                tabName: "󰆍 01:CORE",
                sessionName: nil,
                isSplitPane: true
            )
        )
        XCTAssertEqual(
            parsed["7"],
            ResolvedMultiplexerPane(
                paneID: "7",
                paneTitle: "[ SYS // LOGS ]",
                tabName: "02:LOGS",
                sessionName: nil,
                isSplitPane: false
            )
        )
        XCTAssertEqual(
            parsed["9"],
            ResolvedMultiplexerPane(
                paneID: "9",
                paneTitle: nil,
                tabName: "03:MISC",
                sessionName: nil,
                isSplitPane: false
            )
        )

        XCTAssertNil(parsed["1"])
        XCTAssertNil(parsed["2"])
        XCTAssertNil(parsed["4"])
        XCTAssertNil(parsed["8"])
    }

    func testParseZellijListPanesJSONHandlesEmptyOrInvalidData() {
        XCTAssertTrue(TerminalMetadataParser.parseZellijListPanesJSON(Data()).isEmpty)
        XCTAssertTrue(TerminalMetadataParser.parseZellijListPanesJSON(Data("not-json".utf8)).isEmpty)
    }

    func testParseZellijListPanesJSONParsesProgramStatusWithAntigravityPreference() {
        let json = """
        [
          {
            "id": 10,
            "is_plugin": false,
            "title": "pane-10",
            "tab_id": 0,
            "program_status": [
              {"app": "shell", "state": "idle", "title": "zsh prompt"},
              {"app": "Antigravity", "state": "working", "title": "Refactor tree hierarchy"}
            ]
          },
          {
            "id": 11,
            "is_plugin": false,
            "title": "pane-11",
            "tab_id": 0,
            "program_status": [
              {"app": "helper", "state": "idle", "title": "   "},
              {"app": "claude", "state": "thinking", "title": "Review diff"}
            ]
          },
          {
            "id": 12,
            "is_plugin": false,
            "title": "pane-12",
            "tab_id": 1,
            "program_status": [
              {"app": "helper", "state": "idle", "title": ""}
            ]
          }
        ]
        """

        let parsed = TerminalMetadataParser.parseZellijListPanesJSON(Data(json.utf8))
        XCTAssertEqual(parsed.count, 3)

        XCTAssertEqual(parsed["10"]?.programTitle, "Refactor tree hierarchy")
        XCTAssertEqual(parsed["10"]?.programState, "working")

        XCTAssertEqual(parsed["11"]?.programTitle, "Review diff")
        XCTAssertEqual(parsed["11"]?.programState, "thinking")

        XCTAssertNil(parsed["12"]?.programTitle)
        XCTAssertNil(parsed["12"]?.programState)
    }

    func testParseTmuxListPanesOutputAndExtractSocketPath() {
        let output = [
            "%0\tagy left\tcore\tdev\t2",
            "%1\t\tlogs\tdev\t1",
            "   \tignored\twindow\tsession\t1",
            "malformed-line",
            "%5\tworker\tbuild\tops\t3"
        ].joined(separator: "\n")

        let parsed = TerminalMetadataParser.parseTmuxListPanesOutput(output)
        XCTAssertEqual(parsed.count, 3)

        XCTAssertEqual(
            parsed["%0"],
            ResolvedMultiplexerPane(
                paneID: "%0",
                paneTitle: "agy left",
                tabName: "core",
                sessionName: "dev",
                isSplitPane: true
            )
        )
        XCTAssertEqual(
            parsed["%1"],
            ResolvedMultiplexerPane(
                paneID: "%1",
                paneTitle: nil,
                tabName: "logs",
                sessionName: "dev",
                isSplitPane: false
            )
        )
        XCTAssertEqual(
            parsed["%5"],
            ResolvedMultiplexerPane(
                paneID: "%5",
                paneTitle: "worker",
                tabName: "build",
                sessionName: "ops",
                isSplitPane: true
            )
        )

        XCTAssertEqual(
            TerminalMetadataParser.extractTmuxSocketPath(from: "/private/tmp/tmux-501/default,12345,0"),
            "/private/tmp/tmux-501/default"
        )
        XCTAssertEqual(
            TerminalMetadataParser.extractTmuxSocketPath(from: "/tmp/custom.sock"),
            "/tmp/custom.sock"
        )
        XCTAssertNil(TerminalMetadataParser.extractTmuxSocketPath(from: ",12345,0"))
        XCTAssertNil(TerminalMetadataParser.extractTmuxSocketPath(from: "   "))
        XCTAssertNil(TerminalMetadataParser.extractTmuxSocketPath(from: nil))
    }

    func testDetectorEnrichesZellijPanesAndCachesPerSessionAndHandlesGhosttyAndTTYFallback() {
        let query = StubMetadataProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 50,
                    executableName: "zellij",
                    executablePath: "/opt/homebrew/bin/zellij"
                ),
                ObservedProcess(
                    pid: 101,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "0"
                    ],
                    controllingTTY: "ttys001"
                ),
                ObservedProcess(
                    pid: 102,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "3"
                    ],
                    controllingTTY: "ttys002"
                ),
                ObservedProcess(
                    pid: 103,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex"],
                    workingDirectory: "/Users/dev/workspace/repo",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "7"
                    ],
                    controllingTTY: "ttys003"
                ),
                ObservedProcess(
                    pid: 104,
                    executableName: "claude",
                    executablePath: "/opt/homebrew/bin/claude",
                    arguments: ["claude"],
                    workingDirectory: "/Users/dev/workspace/standalone",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "GHOSTTY_SURFACE_ID": "surface-abcdef123456"
                    ],
                    controllingTTY: "ttys004"
                ),
                ObservedProcess(
                    pid: 105,
                    executableName: "gemini",
                    executablePath: "/opt/homebrew/bin/gemini",
                    arguments: ["gemini"],
                    workingDirectory: "/Users/dev/workspace/tty-only",
                    environment: [:],
                    controllingTTY: "ttys009"
                )
            ]
        )

        let resolver = StubTerminalMetadataResolver(
            zellijResponses: [
                "work": [
                    "0": ResolvedMultiplexerPane(
                        paneID: "0",
                        paneTitle: "agy 1",
                        tabName: "󰆍 01:CORE",
                        sessionName: "work",
                        isSplitPane: true,
                        programTitle: "Implement 3-level tree",
                        programState: "working"
                    ),
                    "3": ResolvedMultiplexerPane(
                        paneID: "3",
                        paneTitle: "agy 2",
                        tabName: "󰆍 01:CORE",
                        sessionName: "work",
                        isSplitPane: true
                    ),
                    "7": ResolvedMultiplexerPane(
                        paneID: "7",
                        paneTitle: "[ SYS // LOGS ]",
                        tabName: "02:LOGS",
                        sessionName: "work",
                        isSplitPane: false
                    )
                ]
            ]
        )

        let detector = RunningAIDetector(query: query, terminalMetadataResolver: resolver)
        let agents = detector.detectRunningCLIAgents()
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        // Same Zellij session queried only ONCE per scan, passing discovered executable hint.
        XCTAssertEqual(resolver.zellijCalls.count, 1)
        XCTAssertEqual(resolver.zellijCalls.first?.sessionName, "work")
        XCTAssertEqual(resolver.zellijCalls.first?.hint, "/opt/homebrew/bin/zellij")
        XCTAssertTrue(resolver.tmuxCalls.isEmpty)

        let agy1 = byID["cli:agy:101"]?.terminalInfo
        XCTAssertEqual(agy1?.terminalApp, "Ghostty")
        XCTAssertEqual(agy1?.multiplexer, "Zellij")
        XCTAssertEqual(agy1?.multiplexerSession, "work")
        XCTAssertEqual(agy1?.paneID, "0")
        XCTAssertEqual(agy1?.paneTitle, "agy 1")
        XCTAssertEqual(agy1?.tabName, "󰆍 01:CORE")
        XCTAssertEqual(agy1?.isSplitPane, true)
        XCTAssertEqual(agy1?.programTitle, "Implement 3-level tree")
        XCTAssertEqual(agy1?.programState, "working")
        XCTAssertEqual(agy1?.displayBadge, "agy 1")
        XCTAssertEqual(agy1?.tty, "ttys001")

        let agy2 = byID["cli:agy:102"]?.terminalInfo
        XCTAssertEqual(agy2?.paneID, "3")
        XCTAssertEqual(agy2?.paneTitle, "agy 2")
        XCTAssertEqual(agy2?.isSplitPane, true)
        XCTAssertEqual(agy2?.displayBadge, "agy 2")

        let logsPane = byID["cli:codex:103"]?.terminalInfo
        XCTAssertEqual(logsPane?.paneID, "7")
        XCTAssertEqual(logsPane?.paneTitle, "[ SYS // LOGS ]")
        XCTAssertEqual(logsPane?.tabName, "02:LOGS")
        XCTAssertEqual(logsPane?.isSplitPane, false)
        XCTAssertEqual(logsPane?.displayBadge, "[ SYS // LOGS ]")

        let ghosttyStandalone = byID["cli:claude:104"]?.terminalInfo
        XCTAssertEqual(ghosttyStandalone?.terminalApp, "Ghostty")
        XCTAssertNil(ghosttyStandalone?.multiplexer)
        XCTAssertEqual(ghosttyStandalone?.terminalID, "surface-abcdef123456")
        XCTAssertEqual(ghosttyStandalone?.isSplitPane, false)
        XCTAssertEqual(ghosttyStandalone?.displayBadge, "Ghostty · surface")

        let ttyFallback = byID["cli:gemini:105"]?.terminalInfo
        XCTAssertNil(ttyFallback?.terminalApp)
        XCTAssertNil(ttyFallback?.multiplexer)
        XCTAssertEqual(ttyFallback?.tty, "ttys009")
        XCTAssertEqual(ttyFallback?.displayBadge, "ttys009")
    }

    func testDetectorEnrichesTmuxPanesAndCachesPerSocketPath() {
        let query = StubMetadataProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 60,
                    executableName: "tmux",
                    executablePath: "/opt/homebrew/bin/tmux"
                ),
                ObservedProcess(
                    pid: 201,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    environment: [
                        "TMUX": "/tmp/tmux-501/default,111,0",
                        "TMUX_PANE": "%10"
                    ]
                ),
                ObservedProcess(
                    pid: 202,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    environment: [
                        "TMUX": "/tmp/tmux-501/default,111,0",
                        "TMUX_PANE": "%11"
                    ]
                )
            ]
        )

        let resolver = StubTerminalMetadataResolver(
            tmuxResponses: [
                "/tmp/tmux-501/default": [
                    "%10": ResolvedMultiplexerPane(
                        paneID: "%10",
                        paneTitle: "runner-a",
                        tabName: "work",
                        sessionName: "main",
                        isSplitPane: true
                    ),
                    "%11": ResolvedMultiplexerPane(
                        paneID: "%11",
                        paneTitle: "runner-b",
                        tabName: "work",
                        sessionName: "main",
                        isSplitPane: true
                    )
                ]
            ]
        )

        let agents = RunningAIDetector(query: query, terminalMetadataResolver: resolver).detectRunningCLIAgents()
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        XCTAssertEqual(resolver.tmuxCalls.count, 1)
        XCTAssertEqual(resolver.tmuxCalls.first?.socketPath, "/tmp/tmux-501/default")
        XCTAssertEqual(resolver.tmuxCalls.first?.hint, "/opt/homebrew/bin/tmux")

        let agyInfo = byID["cli:agy:201"]?.terminalInfo
        XCTAssertEqual(agyInfo?.multiplexer, "tmux")
        XCTAssertEqual(agyInfo?.multiplexerSession, "main")
        XCTAssertEqual(agyInfo?.paneID, "%10")
        XCTAssertEqual(agyInfo?.paneTitle, "runner-a")
        XCTAssertEqual(agyInfo?.tabName, "work")
        XCTAssertEqual(agyInfo?.isSplitPane, true)
    }

    @MainActor
    func testRunningMacAIMonitorEmitsWhenPaneTitleChangesOnExistingPID() {
        let center = NotificationCenter()
        let query = StubMetadataProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 3001,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "0"
                    ]
                )
            ]
        )
        let resolver = StubTerminalMetadataResolver(
            zellijResponses: [
                "work": [
                    "0": ResolvedMultiplexerPane(
                        paneID: "0",
                        paneTitle: "agy 1",
                        tabName: "CORE",
                        sessionName: "work",
                        isSplitPane: true
                    )
                ]
            ]
        )

        let exp = expectation(description: "CLI pane title update emitted")
        let monitor = RunningMacAIMonitor(
            detector: RunningAIDetector(query: query, terminalMetadataResolver: resolver),
            cliScanInterval: 0.5,
            notificationCenter: center
        )

        var updates: [[AgentInstance]] = []
        monitor.onCLIAgentsChanged = { agents in
            updates.append(agents)
            if updates.count == 2 {
                exp.fulfill()
            }
        }

        monitor.start()
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.first?.terminalInfo?.paneTitle, "agy 1")

        // Change only paneTitle on the same PID and verify the background scan loop (forceEmit: false) emits.
        resolver.setZellijResponse(
            sessionName: "work",
            panes: [
                "0": ResolvedMultiplexerPane(
                    paneID: "0",
                    paneTitle: "agy renamed",
                    tabName: "CORE",
                    sessionName: "work",
                    isSplitPane: true
                )
            ]
        )

        wait(for: [exp], timeout: 3.0)
        XCTAssertEqual(updates.last?.first?.processIdentifier, 3001)
        XCTAssertEqual(updates.last?.first?.terminalInfo?.paneTitle, "agy renamed")

        monitor.stop()
    }

    func testTerminalBundleIdentifierMapping() {
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "Ghostty"), "com.mitchellh.ghostty")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "iTerm2"), "com.googlecode.iterm2")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "Terminal"), "com.apple.Terminal")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "Warp"), "dev.warp.Warp-Stable")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "WezTerm"), "com.github.wez.wezterm")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "Kitty"), "net.kovidgoyal.kitty")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "VS Code"), "com.microsoft.VSCode")
        XCTAssertNil(WindowFocusActivator.terminalBundleIdentifier(for: "UnknownTerm"))
        XCTAssertNil(WindowFocusActivator.terminalBundleIdentifier(for: nil))
    }

    func testDetectorSetsAgyStatusRunningWhenZellijProgramStateIsWorkingAndActiveWhenIdle() {
        let query = StubMetadataProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 50,
                    executableName: "zellij",
                    executablePath: "/opt/homebrew/bin/zellij"
                ),
                ObservedProcess(
                    pid: 401,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy", "agentview"],
                    workingDirectory: "/Users/dev/workspace/repo",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "0"
                    ]
                ),
                ObservedProcess(
                    pid: 402,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/repo",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "1"
                    ]
                ),
                ObservedProcess(
                    pid: 403,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/repo",
                    environment: [
                        "TERM_PROGRAM": "ghostty",
                        "ZELLIJ": "0",
                        "ZELLIJ_SESSION_NAME": "work",
                        "ZELLIJ_PANE_ID": "2"
                    ]
                )
            ]
        )

        let resolver = StubTerminalMetadataResolver(
            zellijResponses: [
                "work": [
                    "0": ResolvedMultiplexerPane(
                        paneID: "0",
                        paneTitle: "agy 1",
                        tabName: "CORE",
                        sessionName: "work",
                        isSplitPane: true,
                        programTitle: "Active Task",
                        programState: "Working"
                    ),
                    "1": ResolvedMultiplexerPane(
                        paneID: "1",
                        paneTitle: "agy 2",
                        tabName: "CORE",
                        sessionName: "work",
                        isSplitPane: true,
                        programTitle: "Idle Task",
                        programState: "Idle"
                    ),
                    "2": ResolvedMultiplexerPane(
                        paneID: "2",
                        paneTitle: "agy 3",
                        tabName: "CORE",
                        sessionName: "work",
                        isSplitPane: true,
                        programTitle: nil,
                        programState: nil
                    )
                ]
            ]
        )

        let agents = RunningAIDetector(query: query, terminalMetadataResolver: resolver).detectRunningCLIAgents()
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        XCTAssertEqual(byID["cli:agy:401"]?.status, .running)
        XCTAssertEqual(byID["cli:agy:402"]?.status, .active)
        XCTAssertEqual(byID["cli:agy:403"]?.status, .active)
    }
}
