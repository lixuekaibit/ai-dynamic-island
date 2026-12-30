import XCTest
@testable import IslandCore

final class TerminalSessionInfoAndSessionLifecycleTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testTerminalSessionInfoFromEnvironmentGhosttyAndZellij() {
        let env = [
            "TERM_PROGRAM": "ghostty",
            "GHOSTTY_SURFACE_ID": "0x828ef966bbff3312",
            "ZELLIJ_PANE_ID": "3",
            "ZELLIJ_SESSION_NAME": "arcadian-oboe"
        ]
        let info = TerminalSessionInfo.fromEnvironment(env, tty: "/dev/ttys025")
        XCTAssertEqual(
            info,
            TerminalSessionInfo(
                terminalApp: "Ghostty",
                terminalID: "0x828ef966bbff3312",
                multiplexer: "Zellij",
                multiplexerSession: "arcadian-oboe",
                tabName: nil,
                paneID: "3",
                paneTitle: nil,
                tty: "ttys025",
                isSplitPane: true
            )
        )
        XCTAssertEqual(info?.displayBadge, "分屏 #3")
        XCTAssertTrue(info?.usesSplitIcon == true)
        XCTAssertEqual(
            info?.detailTooltip,
            "分屏 ID: 3 · Zellij: arcadian-oboe · 终端: Ghostty (0x828ef966bbff3312) · TTY: ttys025"
        )

        // Zellij without pane ID falls back to session ID / marker without marking split pane.
        let zellijOnly = TerminalSessionInfo.fromEnvironment([
            "ZELLIJ": "0",
            "ZELLIJ_SESSION_ID": "sess-99"
        ])
        XCTAssertEqual(zellijOnly?.multiplexer, "Zellij")
        XCTAssertEqual(zellijOnly?.multiplexerSession, "sess-99")
        XCTAssertNil(zellijOnly?.paneID)
        XCTAssertFalse(zellijOnly?.isSplitPane ?? true)
        XCTAssertFalse(zellijOnly?.usesSplitIcon ?? true)
    }

    func testTerminalSessionInfoFromEnvironmentTmuxITermWezTermKittyWarpVSCode() {
        let tmux = TerminalSessionInfo.fromEnvironment([
            "TERM_PROGRAM": "tmux",
            "__CFBundleIdentifier": "com.googlecode.iterm2",
            "TMUX_PANE": "%2",
            "TMUX": "/private/tmp/tmux-501/work-sock,12345,0"
        ], tty: "ttys012")
        XCTAssertEqual(tmux?.terminalApp, "iTerm2")
        XCTAssertEqual(tmux?.multiplexer, "tmux")
        XCTAssertEqual(tmux?.multiplexerSession, "work-sock")
        XCTAssertEqual(tmux?.paneID, "%2")
        XCTAssertTrue(tmux?.isSplitPane == true)
        XCTAssertEqual(tmux?.displayBadge, "tmux %2")

        // Bare tmux TERM_PROGRAM does not pretend to be a terminal app.
        let bareTmux = TerminalSessionInfo.fromEnvironment(["TERM_PROGRAM": "tmux", "TMUX_PANE": "%5"])
        XCTAssertNil(bareTmux?.terminalApp)
        XCTAssertEqual(bareTmux?.displayBadge, "tmux %5")

        let iTermSplit = TerminalSessionInfo.fromEnvironment([
            "ITERM_SESSION_ID": "w0t0p1:550E8400-E29B-41D4-A716-446655440000"
        ])
        XCTAssertEqual(iTermSplit?.terminalApp, "iTerm2")
        XCTAssertEqual(iTermSplit?.paneID, "w0t0p1")
        XCTAssertEqual(iTermSplit?.terminalID, "550E8400-E29B-41D4-A716-446655440000")
        XCTAssertTrue(iTermSplit?.isSplitPane == true)
        XCTAssertEqual(iTermSplit?.displayBadge, "w0t0p1")

        let iTermFirstPane = TerminalSessionInfo.fromEnvironment([
            "ITERM_SESSION_ID": "w0t0p0:550E8400-E29B-41D4-A716-446655440000"
        ])
        XCTAssertEqual(iTermFirstPane?.paneID, "w0t0p0")
        XCTAssertFalse(iTermFirstPane?.isSplitPane ?? true)
        XCTAssertTrue(iTermFirstPane?.usesSplitIcon == true)

        let iTermUUIDOnly = TerminalSessionInfo.fromEnvironment([
            "ITERM_SESSION_ID": "550E8400-E29B-41D4-A716-446655440000"
        ])
        XCTAssertNil(iTermUUIDOnly?.paneID)
        XCTAssertEqual(iTermUUIDOnly?.terminalID, "550E8400-E29B-41D4-A716-446655440000")
        XCTAssertEqual(iTermUUIDOnly?.displayBadge, "iTerm2 · 550E8400")

        // Outer iTerm2 + inner Zellij preserves both terminal identity and Zellij pane.
        let iTermZellij = TerminalSessionInfo.fromEnvironment([
            "ITERM_SESSION_ID": "w0t0p1:550E8400-E29B-41D4-A716-446655440000",
            "ZELLIJ_PANE_ID": "4",
            "ZELLIJ_SESSION_NAME": "main"
        ])
        XCTAssertEqual(iTermZellij?.terminalApp, "iTerm2")
        XCTAssertEqual(iTermZellij?.terminalID, "550E8400-E29B-41D4-A716-446655440000")
        XCTAssertEqual(iTermZellij?.multiplexer, "Zellij")
        XCTAssertEqual(iTermZellij?.paneID, "4")
        XCTAssertEqual(iTermZellij?.displayBadge, "分屏 #4")

        let wez = TerminalSessionInfo.fromEnvironment(["WEZTERM_PANE": "1"])
        XCTAssertEqual(wez?.terminalApp, "WezTerm")
        XCTAssertEqual(wez?.paneID, "1")
        XCTAssertTrue(wez?.isSplitPane == true)
        XCTAssertEqual(wez?.displayBadge, "WezTerm #1")

        let kitty = TerminalSessionInfo.fromEnvironment(["KITTY_WINDOW_ID": "2"])
        XCTAssertEqual(kitty?.terminalApp, "Kitty")
        XCTAssertEqual(kitty?.paneID, "2")
        XCTAssertTrue(kitty?.isSplitPane == true)
        XCTAssertEqual(kitty?.displayBadge, "Kitty #2")

        let terminalApp = TerminalSessionInfo.fromEnvironment([
            "TERM_PROGRAM": "Apple_Terminal",
            "TERM_SESSION_ID": "E4D2C1A0-5F6B-4C7D-8E9F-0A1B2C3D4E5F"
        ])
        XCTAssertEqual(terminalApp?.terminalApp, "Terminal")
        XCTAssertEqual(terminalApp?.displayBadge, "Terminal · E4D2C1A0")
        XCTAssertFalse(terminalApp?.usesSplitIcon ?? true)

        let warp = TerminalSessionInfo.fromEnvironment(["WARP_SESSION_ID": "warp-1234567890ab"])
        XCTAssertEqual(warp?.terminalApp, "Warp")
        XCTAssertEqual(warp?.displayBadge, "Warp · warp")

        let warpHex = TerminalSessionInfo.fromEnvironment(["WARP_SESSION_ID": "1234567890ab"])
        XCTAssertEqual(warpHex?.displayBadge, "Warp · 7890ab")

        let vscode = TerminalSessionInfo.fromEnvironment(["TERM_PROGRAM": "vscode"])
        XCTAssertEqual(vscode?.terminalApp, "VS Code")

        let custom = TerminalSessionInfo.fromEnvironment(["TERM_PROGRAM": "Alacritty"], tty: "?")
        XCTAssertEqual(custom?.terminalApp, "Alacritty")
        XCTAssertNil(custom?.tty)
        XCTAssertNil(custom?.displayBadge)

        XCTAssertNil(TerminalSessionInfo.fromEnvironment([:], tty: "   "))
        XCTAssertNil(TerminalSessionInfo.fromEnvironment([:], tty: "?"))
    }

    func testTerminalSessionInfoFromEnvironmentTernAndStaleOverrides() {
        let ternStaleGhostty = TerminalSessionInfo.fromEnvironment([
            "TERM_PROGRAM": "tern",
            "TERMINAL": "ghostty"
        ])
        XCTAssertEqual(ternStaleGhostty?.terminalApp, "Tern")
        XCTAssertNil(ternStaleGhostty?.multiplexer)
        XCTAssertNil(ternStaleGhostty?.paneID)
        XCTAssertFalse(ternStaleGhostty?.isSplitPane ?? true)

        let ternBundle = TerminalSessionInfo.fromEnvironment([
            "__CFBundleIdentifier": "so.stencil.tern",
            "TERMINAL": "ghostty"
        ])
        XCTAssertEqual(ternBundle?.terminalApp, "Tern")

        let ternPane = TerminalSessionInfo.fromEnvironment([
            "TERM_PROGRAM": "tern",
            "TERMINAL": "ghostty",
            "TERN_PANE": "55834574868",
            "TERN_WINDOW_KEY": "win-1",
            "ZELLIJ_PANE_ID": "9",
            "ZELLIJ_SESSION_NAME": "stale-zellij",
            "TMUX_PANE": "%1",
            "TMUX": "/tmp/tmux-501/stale,123,0"
        ], tty: "/dev/ttys030")
        XCTAssertEqual(ternPane?.terminalApp, "Tern")
        XCTAssertEqual(ternPane?.multiplexer, "Tern")
        XCTAssertEqual(ternPane?.multiplexerSession, "win-1")
        XCTAssertEqual(ternPane?.paneID, "55834574868")
        XCTAssertEqual(ternPane?.tty, "ttys030")
        XCTAssertTrue(ternPane?.isSplitPane == true)
        XCTAssertEqual(ternPane?.displayBadge, "Tern #55834574868")

        var titledTern = ternPane
        titledTern?.paneTitle = "Antigravity CLI · Fix popup"
        XCTAssertEqual(titledTern?.displayBadge, "Antigravity CLI · Fix popup")

        let ternPaneOverridesStaleTerminal = TerminalSessionInfo.fromEnvironment([
            "TERMINAL": "ghostty",
            "TERN_PANE": "123"
        ])
        XCTAssertEqual(ternPaneOverridesStaleTerminal?.terminalApp, "Tern")
        XCTAssertEqual(ternPaneOverridesStaleTerminal?.multiplexer, "Tern")
        XCTAssertEqual(ternPaneOverridesStaleTerminal?.paneID, "123")
        XCTAssertTrue(ternPaneOverridesStaleTerminal?.isSplitPane == true)

        let ternSocketOnly = TerminalSessionInfo.fromEnvironment([
            "TERN_PANE_SOCKET": "/tmp/tern-pane.sock"
        ])
        XCTAssertEqual(ternSocketOnly?.terminalApp, "Tern")
        XCTAssertEqual(ternSocketOnly?.multiplexer, "Tern")
        XCTAssertNil(ternSocketOnly?.paneID)
        XCTAssertFalse(ternSocketOnly?.isSplitPane ?? true)

        let ternDaemonOnly = TerminalSessionInfo.fromEnvironment([
            "TERN_DAEMON_SOCKET": "/tmp/tern.sock"
        ])
        XCTAssertEqual(ternDaemonOnly?.terminalApp, "Tern")
        XCTAssertEqual(ternDaemonOnly?.multiplexer, "Tern")
        XCTAssertNil(ternDaemonOnly?.paneID)
        XCTAssertFalse(ternDaemonOnly?.isSplitPane ?? true)

        let ternExeOnly = TerminalSessionInfo.fromEnvironment([
            "TERN_EXE": "/Applications/Tern.app/Contents/MacOS/tern"
        ])
        XCTAssertEqual(ternExeOnly?.terminalApp, "Tern")
        XCTAssertEqual(ternExeOnly?.multiplexer, "Tern")
        XCTAssertNil(ternExeOnly?.paneID)
        XCTAssertFalse(ternExeOnly?.isSplitPane ?? true)
    }

    func testTerminalSessionInfoDisplayBadgeEnrichmentAndTooltip() {
        let base = TerminalSessionInfo(
            terminalApp: "Ghostty",
            terminalID: "0x828ef966bbff3312",
            multiplexer: "Zellij",
            multiplexerSession: "arcadian-oboe",
            tabName: "01:CORE",
            paneID: "0",
            paneTitle: "agy 1",
            tty: "ttys025",
            isSplitPane: true
        )
        XCTAssertEqual(base.displayBadge, "agy 1")
        XCTAssertTrue(base.usesSplitIcon)
        XCTAssertEqual(
            base.detailTooltip,
            "分屏: agy 1 · 标签: 01:CORE · 分屏 ID: 0 · Zellij: arcadian-oboe · 终端: Ghostty (0x828ef966bbff3312) · TTY: ttys025"
        )

        // Renaming paneTitle in fresher scanned info overwrites older paneTitle while preserving missing fields.
        let renamed = TerminalSessionInfo(
            tabName: "02:UI",
            paneTitle: "agy-main",
            isSplitPane: false
        )
        let merged = base.enriched(with: renamed)
        XCTAssertEqual(merged.paneTitle, "agy-main")
        XCTAssertEqual(merged.tabName, "02:UI")
        XCTAssertEqual(merged.terminalApp, "Ghostty")
        XCTAssertEqual(merged.terminalID, "0x828ef966bbff3312")
        XCTAssertEqual(merged.multiplexer, "Zellij")
        XCTAssertEqual(merged.multiplexerSession, "arcadian-oboe")
        XCTAssertEqual(merged.paneID, "0")
        XCTAssertEqual(merged.tty, "ttys025")
        XCTAssertTrue(merged.isSplitPane)
        XCTAssertEqual(base.merged(preferring: nil), base)
        XCTAssertEqual(base.merged(preferring: renamed), merged)

        XCTAssertEqual(TerminalSessionInfo(paneID: "7").displayBadge, "分屏 #7")
        XCTAssertEqual(TerminalSessionInfo(terminalID: "short123").displayBadge, "终端 short123")
        XCTAssertEqual(TerminalSessionInfo(terminalApp: "Ghostty", terminalID: "0x828ef966bbff3312").displayBadge, "Ghostty · ff3312")
        XCTAssertEqual(TerminalSessionInfo(terminalApp: "Ghostty", tty: "ttys025").displayBadge, "Ghostty · ttys025")
        XCTAssertEqual(TerminalSessionInfo(tty: "ttys025").displayBadge, "ttys025")
    }

    func testAgentInstanceBackwardCompatibilityAndSessionRuntimeInfoIPC() throws {
        let legacyJSON = #"""
        {
          "id": "agy:legacy",
          "name": "agy CLI",
          "company": { "google": {} },
          "source": { "agyCLI": {} },
          "status": "running",
          "subtitle": "Working",
          "workspacePath": "/tmp/repo",
          "processIdentifier": 1234,
          "bundleIdentifier": "com.mitchellh.ghostty",
          "lastUpdated": "2026-12-20T17:07:33.000Z",
          "isDeepIntegrated": true,
          "quickActionLabel": "聚焦终端"
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let raw = try container.decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw)
        }
        let legacyAgent = try decoder.decode(AgentInstance.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacyAgent.terminalInfo)

        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.25)
        let richAgent = AgentInstance(
            id: "agy:rich",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "Analyzing",
            workspacePath: "/tmp/repo",
            processIdentifier: 5678,
            terminalInfo: TerminalSessionInfo(
                terminalApp: "Ghostty",
                multiplexer: "Zellij",
                multiplexerSession: "arcadian-oboe",
                tabName: "01:CORE",
                paneID: "3",
                paneTitle: "agy 1",
                tty: "ttys025",
                isSplitPane: true
            ),
            lastUpdated: timestamp,
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        let agentEnvelope = IPCEnvelope(messageID: "m-agent", timestamp: timestamp, payload: .agentUpsert(richAgent))
        let decodedAgentEnvelope = try IPCJSONCodec.decodeLine(try IPCJSONCodec.encodeLine(agentEnvelope))
        XCTAssertEqual(decodedAgentEnvelope, agentEnvelope)

        let runtimeInfo = AgentSessionRuntimeInfo(
            agentID: "agy:rich",
            conversationID: "conv-123",
            transcriptPath: "/tmp/transcript.jsonl",
            lsAddress: "127.0.0.1:54321",
            csrfToken: "tok-abc",
            agentPID: 5678,
            observedAt: timestamp
        )
        let runtimeEnvelope = IPCEnvelope(
            messageID: "m-runtime",
            timestamp: timestamp,
            payload: .sessionRuntimeInfo(runtimeInfo)
        )
        let decodedRuntimeEnvelope = try IPCJSONCodec.decodeLine(try IPCJSONCodec.encodeLine(runtimeEnvelope))
        XCTAssertEqual(decodedRuntimeEnvelope, runtimeEnvelope)
    }

    func testUpsertAgentMergesTerminalInfoAndClearsToolsOnIdle() {
        var state = IslandState()
        let initialTerm = TerminalSessionInfo(
            terminalApp: "Ghostty",
            multiplexer: "Zellij",
            multiplexerSession: "arcadian-oboe",
            tabName: "01:CORE",
            paneID: "3",
            paneTitle: "agy 1",
            tty: "ttys025",
            isSplitPane: true
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:t1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                terminalInfo: initialTerm,
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )

        // Omitting terminalInfo preserves previous terminalInfo.
        state.upsertAgent(
            AgentInstance(
                id: "agy:t1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "Thinking",
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertEqual(state.allAgents["agy:t1"]?.terminalInfo, initialTerm)

        // Partial update for same pane inherits paneTitle/tabName/tty.
        state.upsertAgent(
            AgentInstance(
                id: "agy:t1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "arcadian-oboe",
                    paneID: "3",
                    isSplitPane: true
                ),
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        XCTAssertEqual(state.allAgents["agy:t1"]?.terminalInfo?.paneTitle, "agy 1")
        XCTAssertEqual(state.allAgents["agy:t1"]?.terminalInfo?.tabName, "01:CORE")
        XCTAssertEqual(state.allAgents["agy:t1"]?.terminalInfo?.tty, "ttys025")

        // Different paneID does not inherit stale paneTitle/tabName.
        let movedTerm = TerminalSessionInfo(
            terminalApp: "Ghostty",
            multiplexer: "Zellij",
            multiplexerSession: "arcadian-oboe",
            paneID: "8",
            isSplitPane: true
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:t1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Moved",
                terminalInfo: movedTerm,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(3)
        )
        XCTAssertEqual(state.allAgents["agy:t1"]?.terminalInfo, movedTerm)

        // Transitioning to .idle clears in-flight tools and terminal-wait notice.
        state.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tool-idle",
                agentID: "agy:t1",
                agentName: "agy CLI",
                company: .google,
                conversationID: "c1",
                toolName: "run_command",
                preview: "sleep 10",
                phase: .started,
                isCommandTool: true,
                timestamp: fixedDate
            )
        )
        _ = state.handleTranscriptStepStatus(
            agentID: "agy:t1",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "run_command",
            preview: "sleep 10",
            now: fixedDate.addingTimeInterval(5)
        )
        XCTAssertEqual(state.inFlightTools.count, 1)
        XCTAssertEqual(state.extensionNotices.first?.id, IslandState.transcriptWaitNoticeID(for: "agy:t1"))

        state.upsertAgent(
            AgentInstance(
                id: "agy:t1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .idle,
                subtitle: "Idle",
                lastUpdated: fixedDate.addingTimeInterval(6),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(6)
        )
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
    }

    @MainActor
    func testMarkAgentInterruptedTransitionsWorkingToIdleWithoutCompletionAlert() {
        let store = IslandStore(extensionAutoDismissDuration: .seconds(10))
        store.upsertAgent(
            AgentInstance(
                id: "agy:int",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        store.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tool-int",
                agentID: "agy:int",
                agentName: "agy CLI",
                company: .google,
                conversationID: "c-int",
                toolName: "run_command",
                preview: "long cmd",
                phase: .started,
                isCommandTool: true,
                timestamp: fixedDate
            )
        )
        _ = store.handleTranscriptStepStatus(
            agentID: "agy:int",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "run_command",
            preview: "long cmd",
            now: fixedDate.addingTimeInterval(5)
        )
        guard case .extensionAlert(let waitAlert) = store.presentationMode else {
            XCTFail("Expected terminal wait extension alert")
            return
        }
        XCTAssertEqual(waitAlert.id, IslandState.transcriptWaitNoticeID(for: "agy:int"))

        let interruptedAt = fixedDate.addingTimeInterval(8)
        XCTAssertTrue(store.markAgentInterrupted(id: "agy:int", now: interruptedAt))
        XCTAssertEqual(store.allAgents["agy:int"]?.status, .idle)
        XCTAssertEqual(store.allAgents["agy:int"]?.lastUpdated, interruptedAt)
        XCTAssertTrue(store.inFlightTools.isEmpty)
        XCTAssertTrue(store.extensionNotices.isEmpty)
        XCTAssertEqual(store.presentationMode, .collapsed)

        // Calling again on non-working agent returns false.
        XCTAssertFalse(store.markAgentInterrupted(id: "agy:int", now: interruptedAt))
        XCTAssertFalse(store.markAgentInterrupted(id: "missing", now: interruptedAt))

        // Waiting approval is not working, so markAgentInterrupted does not interrupt it.
        store.upsertAgent(
            AgentInstance(
                id: "agy:wait",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .waitingApproval,
                subtitle: "等待审批",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        XCTAssertFalse(store.markAgentInterrupted(id: "agy:wait", now: interruptedAt))
        XCTAssertEqual(store.allAgents["agy:wait"]?.status, .waitingApproval)
        store.cancelPendingTransitions()
    }

    @MainActor
    func testEnrichDeepAgentTerminalInfoPriorityAndAmbiguitySafety() {
        let store = IslandStore()
        // Priority 1: Exact PID match updates renamed paneTitle.
        store.upsertAgent(
            AgentInstance(
                id: "agy:pid-match",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/shared",
                processIdentifier: 1001,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "s1",
                    paneID: "0",
                    paneTitle: "agy 1",
                    isSplitPane: true
                ),
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        // Priority 2: Pane match copies missing PID and tabName.
        store.upsertAgent(
            AgentInstance(
                id: "agy:pane-match",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "Thinking",
                workspacePath: "/tmp/other",
                processIdentifier: nil,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "s1",
                    paneID: "3",
                    isSplitPane: true
                ),
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        // Priority 3 (unique workspace): gets enriched and copies PID.
        store.upsertAgent(
            AgentInstance(
                id: "agy:unique-ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/tmp/unique",
                processIdentifier: nil,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        // Priority 3 (ambiguous workspace with 2 fallbacks): must NOT cross-pollute.
        store.upsertAgent(
            AgentInstance(
                id: "agy:ambig-ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/tmp/ambig",
                processIdentifier: nil,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )

        let fallbacks = [
            AgentInstance(
                id: "cli:agy:1001",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "shared",
                workspacePath: "/tmp/shared",
                processIdentifier: 1001,
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Ghostty",
                    multiplexer: "Zellij",
                    multiplexerSession: "s1",
                    tabName: "01:CORE",
                    paneID: "0",
                    paneTitle: "agy-renamed",
                    tty: "ttys001",
                    isSplitPane: true
                ),
                isDeepIntegrated: false
            ),
            AgentInstance(
                id: "cli:agy:1002",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "other",
                workspacePath: "/tmp/other-cwd",
                processIdentifier: 1002,
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Ghostty",
                    multiplexer: "Zellij",
                    multiplexerSession: "s1",
                    tabName: "02:UI",
                    paneID: "3",
                    paneTitle: "agy 2",
                    tty: "ttys002",
                    isSplitPane: true
                ),
                isDeepIntegrated: false
            ),
            AgentInstance(
                id: "cli:agy:1003",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "unique",
                workspacePath: "/tmp/unique/",
                processIdentifier: 1003,
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "iTerm2",
                    paneID: "w0t0p1",
                    tty: "ttys003",
                    isSplitPane: true
                ),
                isDeepIntegrated: false
            ),
            AgentInstance(
                id: "cli:agy:1004",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "ambig-a",
                workspacePath: "/tmp/ambig",
                processIdentifier: 1004,
                terminalInfo: TerminalSessionInfo(paneTitle: "ambig-1", isSplitPane: true),
                isDeepIntegrated: false
            ),
            AgentInstance(
                id: "cli:agy:1005",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "ambig-b",
                workspacePath: "/tmp/ambig",
                processIdentifier: 1005,
                terminalInfo: TerminalSessionInfo(paneTitle: "ambig-2", isSplitPane: true),
                isDeepIntegrated: false
            )
        ]

        store.enrichDeepAgentTerminalInfo(from: fallbacks)

        XCTAssertEqual(store.allAgents["agy:pid-match"]?.terminalInfo?.paneTitle, "agy-renamed")
        XCTAssertEqual(store.allAgents["agy:pid-match"]?.terminalInfo?.tabName, "01:CORE")
        XCTAssertEqual(store.allAgents["agy:pid-match"]?.terminalInfo?.tty, "ttys001")

        XCTAssertEqual(store.allAgents["agy:pane-match"]?.processIdentifier, 1002)
        XCTAssertEqual(store.allAgents["agy:pane-match"]?.terminalInfo?.paneTitle, "agy 2")
        XCTAssertEqual(store.allAgents["agy:pane-match"]?.terminalInfo?.tabName, "02:UI")

        XCTAssertEqual(store.allAgents["agy:unique-ws"]?.processIdentifier, 1003)
        XCTAssertEqual(store.allAgents["agy:unique-ws"]?.terminalInfo?.paneID, "w0t0p1")

        XCTAssertNil(store.allAgents["agy:ambig-ws"]?.processIdentifier)
        XCTAssertNil(store.allAgents["agy:ambig-ws"]?.terminalInfo)
    }

    func testVisibleRunningAgentsStage0PIDMatchAndNonMutatingTerminalEnrichment() {
        var state = IslandState()
        // Two fallbacks in the same workspace; deep agent has PID 61054 and outdated paneTitle.
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:32966",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 32966,
                terminalInfo: TerminalSessionInfo(paneID: "0", paneTitle: "agy 1", isSplitPane: true),
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:61054",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 61054,
                terminalInfo: TerminalSessionInfo(paneID: "3", paneTitle: "agy-live", isSplitPane: true),
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:deep-61054",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/resumed-other",
                processIdentifier: 61054,
                terminalInfo: TerminalSessionInfo(paneID: "3", paneTitle: "agy-old", isSplitPane: true),
                isDeepIntegrated: true
            ),
            now: fixedDate
        )

        let visible = state.visibleRunningAgents
        XCTAssertEqual(visible.map(\.id), ["agy:deep-61054", "cli:agy:32966"])
        // Returned deep agent shows freshest paneTitle non-mutatingly.
        XCTAssertEqual(visible.first?.terminalInfo?.paneTitle, "agy-live")
        XCTAssertEqual(state.allAgents["agy:deep-61054"]?.terminalInfo?.paneTitle, "agy-old")
    }

    func testVisibleRunningAgentsStage1EnrichesMissingPaneTitleWithoutOverwritingExisting() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:71",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo-a",
                processIdentifier: 71,
                terminalInfo: TerminalSessionInfo(paneID: "1", paneTitle: "agy-a", isSplitPane: true),
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:deep-a",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo-a",
                processIdentifier: nil,
                terminalInfo: nil,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        let visible = state.visibleRunningAgents
        XCTAssertEqual(visible.map(\.id), ["agy:deep-a"])
        XCTAssertEqual(visible.first?.terminalInfo?.paneTitle, "agy-a")
        XCTAssertNil(state.allAgents["agy:deep-a"]?.terminalInfo)
    }

    func testPruneOrphanedDeepAgySessionsByPIDAndNilPIDFallback() {
        let now = fixedDate.addingTimeInterval(2)
        var state = IslandState()

        let aliveFallback = AgentInstance(
            id: "cli:agy:61054",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "repo",
            workspacePath: "/tmp/repo",
            processIdentifier: 61054,
            isDeepIntegrated: false
        )

        // Deep session for exited PID 32966 (even with another live fallback and short elapsed time).
        state.upsertAgent(
            AgentInstance(
                id: "agy:32966",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                processIdentifier: 32966,
                lastUpdated: now,
                isDeepIntegrated: true
            ),
            now: now
        )
        state.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tool-32966",
                agentID: "agy:32966",
                agentName: "agy CLI",
                company: .google,
                conversationID: "c-32966",
                toolName: "run_command",
                preview: "echo hi",
                phase: .started,
                isCommandTool: true,
                timestamp: fixedDate
            )
        )
        _ = state.handleTranscriptStepStatus(
            agentID: "agy:32966",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "run_command",
            preview: "echo hi",
            now: now
        )
        XCTAssertEqual(state.extensionNotices.first?.id, IslandState.transcriptWaitNoticeID(for: "agy:32966"))

        // Deep session for exited PID 77777 is protected while it has a pending approval.
        state.upsertAgent(
            AgentInstance(
                id: "agy:77777",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .waitingApproval,
                subtitle: "等待审批",
                processIdentifier: 77777,
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        _ = state.enqueueApproval(
            ApprovalRequest(
                id: "req-77777",
                agentID: "agy:77777",
                agentName: "agy CLI",
                company: .google,
                conversationID: "c-77777",
                toolName: "run_command",
                commandPreview: "swift test",
                createdAt: now,
                timeoutSeconds: 60
            ),
            now: now
        )

        // Deep session for live PID 61054 stays.
        state.upsertAgent(
            AgentInstance(
                id: "agy:61054",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                processIdentifier: 61054,
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )

        // Deep session without PID stays when another fallback process is still alive.
        state.upsertAgent(
            AgentInstance(
                id: "agy:no-pid",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(-20),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(-20)
        )

        state.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [aliveFallback],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0
        )

        XCTAssertNil(state.allAgents["agy:32966"])
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertNotNil(state.allAgents["agy:77777"])
        XCTAssertNotNil(state.allAgents["agy:61054"])
        XCTAssertNotNil(state.allAgents["agy:no-pid"])

        // When no fallbacks remain, nil-PID session past graceInterval is also pruned and clears tools.
        state.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tool-no-pid",
                agentID: "agy:no-pid",
                agentName: "agy CLI",
                company: .google,
                conversationID: "c-no-pid",
                toolName: "run_command",
                preview: "ls",
                phase: .started,
                isCommandTool: true,
                timestamp: fixedDate
            )
        )
        state.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0
        )
        XCTAssertNil(state.allAgents["agy:no-pid"])
        XCTAssertNil(state.allAgents["agy:61054"])
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertNotNil(state.allAgents["agy:77777"])
    }
}
