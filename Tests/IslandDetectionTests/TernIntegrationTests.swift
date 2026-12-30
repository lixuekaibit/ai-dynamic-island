import AppKit
import Foundation
import IslandCore
import XCTest
@testable import IslandDetection

private final class StubTernProcessQuery: SystemProcessQuerying, @unchecked Sendable {
    private let cliProcesses: [ObservedProcess]

    init(cliProcesses: [ObservedProcess]) {
        self.cliProcesses = cliProcesses
    }

    func runningDesktopApps() -> [ObservedDesktopApp] {
        []
    }

    func runningCLIProcesses() -> [ObservedProcess] {
        cliProcesses
    }
}

private final class StubTernMetadataResolver: TerminalMetadataResolving, @unchecked Sendable {
    private let lock = NSLock()
    private let ternResponses: [String: ResolvedMultiplexerPane]
    private(set) var ternCalls: [String?] = []
    private(set) var zellijCalls: [(sessionName: String, hint: String?)] = []
    private(set) var tmuxCalls: [(socketPath: String?, hint: String?)] = []

    init(ternResponses: [String: ResolvedMultiplexerPane] = [:]) {
        self.ternResponses = ternResponses
    }

    func resolveZellijPanes(
        sessionName: String,
        zellijExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane] {
        lock.lock()
        defer { lock.unlock() }
        zellijCalls.append((sessionName: sessionName, hint: zellijExecutableHint))
        return [:]
    }

    func resolveTmuxPanes(
        socketPath: String?,
        tmuxExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane] {
        lock.lock()
        defer { lock.unlock() }
        tmuxCalls.append((socketPath: socketPath, hint: tmuxExecutableHint))
        return [:]
    }

    func resolveTernPanes(ternExecutableHint: String?) -> [String: ResolvedMultiplexerPane] {
        lock.lock()
        defer { lock.unlock() }
        ternCalls.append(ternExecutableHint)
        return ternResponses
    }
}

final class TernIntegrationTests: XCTestCase {
    func testParseTernInspectJSONRealFixture() {
        let json = """
        {
          "sessions": [
            {
              "id": 4,
              "name": "Default",
              "shown": true,
              "tabs": [
                {
                  "id": 30064771090,
                  "number": 2,
                  "name": "agy · agy raw-collector",
                  "shown": true,
                  "blocks": [
                    {
                      "id": 55834574868,
                      "title": "Antigravity CLI · Fix run_command approval popup bug",
                      "cwd": "/Users/dev/workspace/ai-dynamic-island",
                      "program": "/opt/homebrew/bin/fish",
                      "exited": null,
                      "hibernated": false,
                      "focused": false,
                      "live": true
                    },
                    {
                      "id": 55834574869,
                      "title": "Antigravity · Review PR",
                      "cwd": "/Users/dev/workspace/ai-dynamic-island",
                      "program": "/opt/homebrew/bin/fish",
                      "exited": false,
                      "hibernated": false,
                      "focused": true,
                      "live": true
                    },
                    {
                      "id": 55834574870,
                      "title": "exited-shell",
                      "exited": 0,
                      "hibernated": false,
                      "live": true
                    },
                    {
                      "id": 55834574871,
                      "title": "hibernated-shell",
                      "exited": null,
                      "hibernated": true,
                      "live": true
                    },
                    {
                      "id": 55834574872,
                      "title": "dead-shell",
                      "exited": null,
                      "hibernated": false,
                      "live": false
                    }
                  ],
                  "splits": {"Split": {}}
                },
                {
                  "id": 30064771091,
                  "number": 3,
                  "name": "   ",
                  "shown": false,
                  "blocks": [
                    {
                      "id": 55834574880,
                      "title": "fish",
                      "cwd": "/tmp",
                      "program": "/opt/homebrew/bin/fish",
                      "exited": null,
                      "hibernated": false,
                      "focused": false,
                      "live": true
                    },
                    {
                      "id": 55834574881,
                      "title": "old-fish",
                      "exited": true,
                      "hibernated": false,
                      "live": true
                    }
                  ]
                },
                {
                  "id": 30064771092,
                  "number": 4,
                  "shown": false,
                  "blocks": [
                    {
                      "id": 55834574890,
                      "title": "   ",
                      "exited": null,
                      "hibernated": false,
                      "live": true
                    }
                  ]
                }
              ]
            }
          ],
          "panes": [
            {
              "pane": 55834574868,
              "title": "Antigravity CLI · Fix run_command approval popup bug",
              "working": true,
              "exited": null,
              "hibernated": false
            },
            {
              "pane": 55834574869,
              "title": "fallback-ignored",
              "working": false,
              "exited": null,
              "hibernated": false
            },
            {
              "pane": 55834574890,
              "title": "Antigravity CLI · Title From Pane Record",
              "working": true,
              "exited": null,
              "hibernated": false
            }
          ]
        }
        """

        let parsed = TerminalMetadataParser.parseTernInspectJSON(Data(json.utf8))
        XCTAssertEqual(parsed.count, 4)

        XCTAssertEqual(
            parsed["55834574868"],
            ResolvedMultiplexerPane(
                paneID: "55834574868",
                paneTitle: "Antigravity CLI · Fix run_command approval popup bug",
                tabName: "agy · agy raw-collector",
                sessionName: "Default",
                isSplitPane: true,
                programTitle: "Fix run_command approval popup bug",
                programState: "working"
            )
        )
        XCTAssertEqual(
            parsed["55834574869"],
            ResolvedMultiplexerPane(
                paneID: "55834574869",
                paneTitle: "Antigravity · Review PR",
                tabName: "agy · agy raw-collector",
                sessionName: "Default",
                isSplitPane: true,
                programTitle: "Review PR",
                programState: "idle"
            )
        )
        XCTAssertEqual(
            parsed["55834574880"],
            ResolvedMultiplexerPane(
                paneID: "55834574880",
                paneTitle: "fish",
                tabName: "Tab 3",
                sessionName: "Default",
                isSplitPane: false,
                programTitle: "fish",
                programState: nil
            )
        )
        XCTAssertEqual(
            parsed["55834574890"],
            ResolvedMultiplexerPane(
                paneID: "55834574890",
                paneTitle: "Antigravity CLI · Title From Pane Record",
                tabName: "Tab 4",
                sessionName: "Default",
                isSplitPane: false,
                programTitle: "Title From Pane Record",
                programState: "working"
            )
        )

        XCTAssertNil(parsed["55834574870"])
        XCTAssertNil(parsed["55834574871"])
        XCTAssertNil(parsed["55834574872"])
        XCTAssertNil(parsed["55834574881"])
    }

    func testParseTernInspectJSONPrefixEdgeCasesAndInvalidInput() {
        let json = """
        {
          "sessions": [
            {
              "id": 1,
              "name": "Work",
              "tabs": [
                {
                  "id": 10,
                  "number": 1,
                  "name": "Dev",
                  "blocks": [
                    {"id": 100, "title": "antigravity cli · Lowercase Prefix", "exited": null, "hibernated": false, "live": true},
                    {"id": 101, "title": "Antigravity CLI ·   ", "exited": null, "hibernated": false, "live": true},
                    {"id": 102, "title": "ANTIGRAVITY · Uppercase Prefix", "exited": null, "hibernated": false, "live": true}
                  ]
                }
              ]
            }
          ],
          "panes": []
        }
        """

        let parsed = TerminalMetadataParser.parseTernInspectJSON(Data(json.utf8))
        XCTAssertEqual(parsed["100"]?.programTitle, "Lowercase Prefix")
        XCTAssertNil(parsed["101"]?.programTitle)
        XCTAssertEqual(parsed["102"]?.programTitle, "Uppercase Prefix")

        XCTAssertTrue(TerminalMetadataParser.parseTernInspectJSON(Data()).isEmpty)
        XCTAssertTrue(TerminalMetadataParser.parseTernInspectJSON(Data("not-json".utf8)).isEmpty)
    }

    func testParseTernInspectJSONSkipsBlocksWhosePaneRecordExitedOrHibernated() {
        let json = """
        {
          "sessions": [
            {
              "id": 2,
              "name": "Default",
              "tabs": [
                {
                  "id": 20,
                  "number": 1,
                  "name": "Main",
                  "blocks": [
                    {"id": 200, "title": "fish", "exited": null, "hibernated": false, "live": true},
                    {"id": 201, "title": "exited-in-panes", "exited": null, "hibernated": false, "live": true},
                    {"id": 202, "title": "hibernated-in-panes", "exited": null, "hibernated": false, "live": true}
                  ]
                }
              ]
            }
          ],
          "panes": [
            {"pane": 200, "title": "fish", "working": false, "exited": null, "hibernated": false},
            {"pane": 201, "title": "exited-in-panes", "working": false, "exited": 0, "hibernated": false},
            {"pane": 202, "title": "hibernated-in-panes", "working": false, "exited": null, "hibernated": true}
          ]
        }
        """

        let parsed = TerminalMetadataParser.parseTernInspectJSON(Data(json.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed["200"]?.isSplitPane, false)
        XCTAssertNil(parsed["201"])
        XCTAssertNil(parsed["202"])
    }

    func testTernEnvPrecedenceOverStaleTerminalVariable() {
        let paneInfo = TerminalSessionInfo.fromEnvironment([
            "TERMINAL": "ghostty",
            "TERN_PANE": "55834574899"
        ])
        XCTAssertEqual(paneInfo?.terminalApp, "Tern")
        XCTAssertEqual(paneInfo?.multiplexer, "Tern")
        XCTAssertEqual(paneInfo?.paneID, "55834574899")

        let socketInfo = TerminalSessionInfo.fromEnvironment([
            "TERMINAL": "ghostty",
            "TERN_PANE_SOCKET": "/tmp/tern-pane.sock"
        ])
        XCTAssertEqual(socketInfo?.terminalApp, "Tern")
        XCTAssertEqual(socketInfo?.multiplexer, "Tern")
    }

    func testTernEventParserValidAndInvalidLines() {
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"status_changed","pane":55834574868,"state":"working","outcome":null}"#),
            .statusChanged(paneID: "55834574868", state: .working, outcome: nil)
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"status_changed","pane":"55834574868","state":"waiting_input","outcome":"approval"}"#),
            .statusChanged(paneID: "55834574868", state: .waitingInput, outcome: "approval")
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"status_changed","pane":42,"state":"idle","outcome":"success"}"#),
            .statusChanged(paneID: "42", state: .idle, outcome: "success")
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"status_changed","pane":42,"state":"exited","outcome":"   "}"#),
            .statusChanged(paneID: "42", state: .exited, outcome: nil)
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"pane_exited","pane":55834574868}"#),
            .paneClosed(paneID: "55834574868")
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"pane_closed","pane":"55834574869"}"#),
            .paneClosed(paneID: "55834574869")
        )
        XCTAssertEqual(
            TernEventParser.parseLine(#"{"event":"pane_hibernated","pane":55834574870}"#),
            .paneClosed(paneID: "55834574870")
        )

        XCTAssertNil(TernEventParser.parseLine(""))
        XCTAssertNil(TernEventParser.parseLine("   "))
        XCTAssertNil(TernEventParser.parseLine("not-json"))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"unknown","pane":1}"#))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"status_changed","pane":1,"state":"bogus"}"#))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"status_changed","pane":1}"#))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"pane_closed"}"#))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"pane_closed","pane":"   "}"#))
        XCTAssertNil(TernEventParser.parseLine(#"{"event":"pane_closed","pane":true}"#))
    }

    func testDetectorEnrichesTernPanesCachesOncePerScanAndSetsStatus() {
        let query = StubTernProcessQuery(
            cliProcesses: [
                ObservedProcess(
                    pid: 40,
                    executableName: "tern",
                    executablePath: "/Applications/Tern.app/Contents/MacOS/tern"
                ),
                ObservedProcess(
                    pid: 501,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island",
                    environment: [
                        "TERM_PROGRAM": "tern",
                        "TERMINAL": "ghostty",
                        "TERN_PANE": "55834574868",
                        "TERN_EXE": "/custom/bin/tern"
                    ],
                    controllingTTY: "ttys010"
                ),
                ObservedProcess(
                    pid: 502,
                    executableName: "agy",
                    executablePath: "/Users/dev/.local/bin/agy",
                    arguments: ["agy"],
                    workingDirectory: "/Users/dev/workspace/ai-dynamic-island",
                    environment: [
                        "TERN_PANE": "55834574869",
                        "TERN_WINDOW_KEY": "win-42"
                    ],
                    controllingTTY: "ttys011"
                ),
                ObservedProcess(
                    pid: 503,
                    executableName: "codex",
                    executablePath: "/opt/homebrew/bin/codex",
                    arguments: ["codex"],
                    workingDirectory: "/Users/dev/workspace/repo",
                    environment: [
                        "TERN_PANE": "55834574880"
                    ],
                    controllingTTY: "ttys012"
                )
            ]
        )

        let resolver = StubTernMetadataResolver(
            ternResponses: [
                "55834574868": ResolvedMultiplexerPane(
                    paneID: "55834574868",
                    paneTitle: "Antigravity CLI · Fix popup",
                    tabName: "agy · core",
                    sessionName: "Default",
                    isSplitPane: true,
                    programTitle: "Fix popup",
                    programState: "working"
                ),
                "55834574869": ResolvedMultiplexerPane(
                    paneID: "55834574869",
                    paneTitle: "Antigravity CLI · Idle pane",
                    tabName: "agy · ui",
                    sessionName: "Default",
                    isSplitPane: true,
                    programTitle: "Idle pane",
                    programState: "idle"
                ),
                "55834574880": ResolvedMultiplexerPane(
                    paneID: "55834574880",
                    paneTitle: "codex-runner",
                    tabName: "Tab 3",
                    sessionName: "Default",
                    isSplitPane: false,
                    programTitle: "codex-runner",
                    programState: "working"
                )
            ]
        )

        let detector = RunningAIDetector(query: query, terminalMetadataResolver: resolver)
        let agents = detector.detectRunningCLIAgents()
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })

        XCTAssertEqual(resolver.ternCalls.count, 1)
        XCTAssertEqual(resolver.ternCalls.first ?? nil, "/custom/bin/tern")
        XCTAssertTrue(resolver.zellijCalls.isEmpty)
        XCTAssertTrue(resolver.tmuxCalls.isEmpty)

        let agyWorking = byID["cli:agy:501"]
        XCTAssertEqual(agyWorking?.status, .running)
        XCTAssertEqual(agyWorking?.terminalInfo?.terminalApp, "Tern")
        XCTAssertEqual(agyWorking?.terminalInfo?.multiplexer, "Tern")
        XCTAssertEqual(agyWorking?.terminalInfo?.multiplexerSession, "Default")
        XCTAssertEqual(agyWorking?.terminalInfo?.paneID, "55834574868")
        XCTAssertEqual(agyWorking?.terminalInfo?.paneTitle, "Antigravity CLI · Fix popup")
        XCTAssertEqual(agyWorking?.terminalInfo?.tabName, "agy · core")
        XCTAssertEqual(agyWorking?.terminalInfo?.isSplitPane, true)
        XCTAssertEqual(agyWorking?.terminalInfo?.programTitle, "Fix popup")
        XCTAssertEqual(agyWorking?.terminalInfo?.programState, "working")
        XCTAssertEqual(agyWorking?.terminalInfo?.displayBadge, "Antigravity CLI · Fix popup")

        let agyIdle = byID["cli:agy:502"]
        XCTAssertEqual(agyIdle?.status, .active)
        XCTAssertEqual(agyIdle?.terminalInfo?.multiplexerSession, "win-42")
        XCTAssertEqual(agyIdle?.terminalInfo?.programState, "idle")

        let codex = byID["cli:codex:503"]
        XCTAssertEqual(codex?.status, .active)
        XCTAssertEqual(codex?.terminalInfo?.multiplexerSession, "Default")
        XCTAssertEqual(codex?.terminalInfo?.isSplitPane, false)
        XCTAssertEqual(codex?.terminalInfo?.displayBadge, "codex-runner")
    }

    @MainActor
    func testWindowFocusActivatorTernBundleIDAndFocusArguments() {
        XCTAssertEqual(WindowFocusActivator.preferredTerminalBundleIdentifiers.first, "so.stencil.tern")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "Tern"), "so.stencil.tern")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "tern"), "so.stencil.tern")
        XCTAssertEqual(WindowFocusActivator.terminalBundleIdentifier(for: "so.stencil.tern"), "so.stencil.tern")

        let ternMux = WindowFocusActivator.focusArguments(
            for: TerminalSessionInfo(
                terminalApp: "Tern",
                multiplexer: "Tern",
                multiplexerSession: "Default",
                paneID: "55834574868",
                isSplitPane: true
            )
        )
        XCTAssertEqual(ternMux?.executableKind, "tern")
        XCTAssertEqual(ternMux?.arguments, ["focus", "55834574868"])

        let ternAppOnly = WindowFocusActivator.focusArguments(
            for: TerminalSessionInfo(
                terminalApp: "Tern",
                paneID: "99"
            )
        )
        XCTAssertEqual(ternAppOnly?.executableKind, "tern")
        XCTAssertEqual(ternAppOnly?.arguments, ["focus", "99"])

        XCTAssertNil(
            WindowFocusActivator.focusArguments(
                for: TerminalSessionInfo(terminalApp: "Tern", multiplexer: "Tern", paneID: nil)
            )
        )

        let zellij = WindowFocusActivator.focusArguments(
            for: TerminalSessionInfo(multiplexer: "Zellij", multiplexerSession: "work", paneID: "3")
        )
        XCTAssertEqual(zellij?.executableKind, "zellij")
        XCTAssertEqual(zellij?.arguments, ["-s", "work", "action", "focus-pane-id", "3"])
        XCTAssertNil(
            WindowFocusActivator.focusArguments(
                for: TerminalSessionInfo(multiplexer: "Zellij", paneID: "3")
            )
        )

        let tmuxSocket = WindowFocusActivator.focusArguments(
            for: TerminalSessionInfo(multiplexer: "tmux", multiplexerSession: "/tmp/tmux-501/default", paneID: "%2")
        )
        XCTAssertEqual(tmuxSocket?.executableKind, "tmux")
        XCTAssertEqual(tmuxSocket?.arguments, ["-S", "/tmp/tmux-501/default", "select-pane", "-t", "%2"])

        let tmuxDefault = WindowFocusActivator.focusArguments(
            for: TerminalSessionInfo(multiplexer: "tmux", multiplexerSession: "main", paneID: "%5")
        )
        XCTAssertEqual(tmuxDefault?.executableKind, "tmux")
        XCTAssertEqual(tmuxDefault?.arguments, ["select-pane", "-t", "%5"])

        XCTAssertNil(
            WindowFocusActivator.focusArguments(
                for: TerminalSessionInfo(terminalApp: "Ghostty", terminalID: "0xabc")
            )
        )
        XCTAssertNil(WindowFocusActivator.focusArguments(for: nil))
    }

    @MainActor
    func testTernEventMonitorStreamsEventsAndHandlesSleepWakeAndStop() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tern-monitor-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let argsLogURL = tempDir.appendingPathComponent("args.log")
        let scriptURL = tempDir.appendingPathComponent("fake-tern")
        let script = """
        #!/bin/sh
        printf '%s\n' "$*" >> "\(argsLogURL.path)"
        echo '{"event":"status_changed","pane":55834574868,"state":"working","outcome":null}'
        echo 'not-json'
        echo '{"event":"status_changed","pane":"55834574868","state":"waiting_input","outcome":"approval"}'
        echo '{"event":"pane_closed","pane":55834574868}'
        sleep 10
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let center = NotificationCenter()
        let monitor = TernEventMonitor(
            executableResolver: { scriptURL.path },
            notificationCenter: center
        )

        let receivedAll = expectation(description: "Received initial Tern events")
        var events: [TernEvent] = []
        monitor.onEvent = { event in
            events.append(event)
            if events.count == 3 {
                receivedAll.fulfill()
            }
        }

        monitor.start()
        wait(for: [receivedAll], timeout: 3.0)

        XCTAssertEqual(
            events,
            [
                .statusChanged(paneID: "55834574868", state: .working, outcome: nil),
                .statusChanged(paneID: "55834574868", state: .waitingInput, outcome: "approval"),
                .paneClosed(paneID: "55834574868")
            ]
        )

        let recordedArgs = try String(contentsOf: argsLogURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(recordedArgs, "events --filter status_changed,pane_exited,pane_closed,pane_hibernated")

        // Verify sleep pauses and wake reconnects, updating isScreenAsleep.
        XCTAssertFalse(monitor.isScreenAsleep)
        let receivedAfterWake = expectation(description: "Received Tern events after wake")
        monitor.onEvent = { event in
            events.append(event)
            if events.count == 6 {
                receivedAfterWake.fulfill()
            }
        }
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertTrue(monitor.isScreenAsleep)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(monitor.isScreenAsleep)
        wait(for: [receivedAfterWake], timeout: 3.0)

        monitor.stop()
    }

    @MainActor
    func testTernEventMonitorPartialLineChunkingAndTrailingEOF() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tern-chunk-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scriptURL = tempDir.appendingPathComponent("chunked-tern")
        let script = """
        #!/bin/sh
        printf '{"event":"status_changed","pane":101,'
        sleep 0.08
        printf '"state":"working","outcome":null}\r\n'
        printf '{"event":"status_changed","pane":'
        sleep 0.05
        printf '102,"state":"waiting_input"'
        sleep 0.05
        printf ',"outcome":"approval"}\n'
        printf '{"event":"pane_closed","pane":103}'
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let center = NotificationCenter()
        let monitor = TernEventMonitor(
            executableResolver: { scriptURL.path },
            notificationCenter: center
        )

        let receivedAll = expectation(description: "Received chunked Tern events including trailing EOF line")
        var events: [TernEvent] = []
        monitor.onEvent = { event in
            events.append(event)
            if events.count == 3 {
                receivedAll.fulfill()
            }
        }

        monitor.start()
        wait(for: [receivedAll], timeout: 3.0)
        monitor.stop()

        XCTAssertEqual(
            events,
            [
                .statusChanged(paneID: "101", state: .working, outcome: nil),
                .statusChanged(paneID: "102", state: .waitingInput, outcome: "approval"),
                .paneClosed(paneID: "103")
            ]
        )
    }

    @MainActor
    func testTernEventMonitorNonExecutableLaunchFailureAndMissingExecutableBackoff() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tern-launch-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nonExecURL = tempDir.appendingPathComponent("not-executable")
        try Data("plain text".utf8).write(to: nonExecURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecURL.path)

        let failMonitor = TernEventMonitor(
            executableResolver: { nonExecURL.path },
            notificationCenter: NotificationCenter()
        )
        failMonitor.start()
        let launchSettled = expectation(description: "Non-executable launch failure handled without crash")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            launchSettled.fulfill()
        }
        wait(for: [launchSettled], timeout: 1.0)
        failMonitor.stop()

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            func current() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let counter = CounterBox()
        let missingMonitor = TernEventMonitor(
            executableResolver: {
                counter.increment()
                return nil
            },
            notificationCenter: NotificationCenter()
        )
        missingMonitor.start()
        let waitedPastFastBackoff = expectation(description: "Missing executable uses slow backoff (>1s)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            waitedPastFastBackoff.fulfill()
        }
        wait(for: [waitedPastFastBackoff], timeout: 2.5)
        missingMonitor.stop()

        XCTAssertEqual(counter.current(), 1)
    }
}
