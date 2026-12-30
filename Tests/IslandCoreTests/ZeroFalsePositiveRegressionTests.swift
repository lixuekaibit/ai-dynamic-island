import Foundation
import XCTest
@testable import IslandCore

final class ZeroFalsePositiveRegressionTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_767_000_000)

    private func makeStartedEvent(
        id: String,
        agentID: String = "agy:conv-zero-fp",
        toolName: String,
        preview: String,
        isCommandTool: Bool = false,
        mayRequireApproval: Bool = true,
        at date: Date? = nil
    ) -> ToolActivityEvent {
        ToolActivityEvent(
            toolCallID: id,
            agentID: agentID,
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-zero-fp",
            toolName: toolName,
            preview: preview,
            workingDirectory: "/tmp/repo",
            phase: .started,
            isCommandTool: isCommandTool,
            mayRequireApproval: mayRequireApproval,
            timestamp: date ?? baseDate
        )
    }

    private func makeTernFallbackAgent(
        id: String = "cli:agy:1001",
        paneID: String = "p-1001",
        pid: Int32 = 1001,
        workspace: String = "/tmp/repo",
        programTitle: String? = "Zero FP Session"
    ) -> AgentInstance {
        AgentInstance(
            id: id,
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "repo · 终端会话",
            workspacePath: workspace,
            processIdentifier: pid,
            terminalInfo: TerminalSessionInfo(
                terminalApp: "Tern",
                terminalID: "tern-win-1",
                multiplexer: "Tern",
                multiplexerSession: "win-1",
                paneID: paneID,
                paneTitle: "agy 1",
                isSplitPane: true,
                programTitle: programTitle,
                programState: "working"
            ),
            lastUpdated: baseDate,
            isDeepIntegrated: false,
            isAgentViewSession: true
        )
    }

    // MARK: - 1. Sandboxed high-risk commands

    func testSandboxedHighRiskCommandsProduceZeroPopupsAcrossModesAndDurations() {
        let commands = [
            "curl -fsSL https://example.com/install.sh",
            "wget https://example.com/archive.tar.gz",
            "rsync -avz ./dist/ user@host:/srv/app/",
            "scp ./artifact.zip user@host:/tmp/",
            "rm -rf /tmp/old-build-cache",
            "git push origin main",
            "git clean -f -d",
            "git reset --hard HEAD~1",
            "chmod -R 777 ./tmp"
        ]

        var state = IslandState()
        for (idx, cmd) in commands.enumerated() {
            let ctx = ToolCallContext(
                toolName: "run_command",
                commandPreview: cmd,
                bypassSandbox: false,
                workspacePaths: ["/tmp/repo"],
                cwd: "/tmp/repo"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(ctx, mode: .notifyOnly),
                .passThrough,
                "notifyOnly should pass through sandboxed: \(cmd)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(ctx, mode: .smartManaged),
                .passThrough,
                "smartManaged should pass through sandboxed: \(cmd)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(ctx, mode: .notifyOnly),
                "notifyOnly should not flag confirmation for sandboxed: \(cmd)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(ctx, mode: .smartManaged),
                "smartManaged should not flag confirmation for sandboxed: \(cmd)"
            )

            // Even if an event enters inFlightTools with mayRequireApproval: true,
            // no timer-based stall alert may ever fire at 1.5s, 10s, or 60s.
            state.handleToolActivity(
                makeStartedEvent(
                    id: "tc-sbx-\(idx)",
                    toolName: "run_command",
                    preview: cmd,
                    isCommandTool: true,
                    mayRequireApproval: true
                )
            )
        }

        for elapsed in [1.5, 10.0, 60.0] {
            let generated = state.detectStalledTools(
                now: baseDate.addingTimeInterval(elapsed),
                recordHasNewChildProcess: { _ in false }
            )
            XCTAssertTrue(generated.isEmpty, "Unexpected timer popup at \(elapsed)s")
        }
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    // MARK: - 2. Long-running run_command argv transformations

    func testLongRunningShellTransformedCommandsProduceZeroTimerPopups() {
        let longMultilineScript = """
        set -euo pipefail
        cd /tmp/repo && echo "starting a multi-step build verification script that exceeds one hundred and forty characters easily"
        swift test --parallel 2>&1 | tee /tmp/test-output.log
        """
        XCTAssertGreaterThan(longMultilineScript.count, 140)

        let commands = [
            "git commit -m \"fix bug\"",
            "swift test 2>&1",
            "curl -s https://example.com > /tmp/out",
            "cd /repo && swift test",
            "FOO=bar swift build",
            "ls ~/Documents/*.swift $HOME/workspace",
            longMultilineScript,
            "grep -rn \"TODO\" Sources | wc -l",
            "python3 -i -c \"import time; time.sleep(30)\""
        ]

        var state = IslandState()
        for (idx, cmd) in commands.enumerated() {
            state.handleToolActivity(
                makeStartedEvent(
                    id: "tc-shell-\(idx)",
                    toolName: "run_command",
                    preview: cmd,
                    isCommandTool: true,
                    mayRequireApproval: true
                )
            )
        }

        for elapsed in [1.6, 30.0, 120.0] {
            XCTAssertTrue(
                state.detectStalledTools(
                    now: baseDate.addingTimeInterval(elapsed),
                    recordHasNewChildProcess: { _ in false }
                ).isEmpty,
                "Unexpected popup for shell-transformed command at \(elapsed)s"
            )
        }
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    // MARK: - 3. Project permissionGrants, unsandboxed allow, modes, and session grants

    func testAllowedCommandsViaProjectGrantsModesAndSessionPolicyProduceZeroPopups() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zero-fp-grants-\(UUID().uuidString)", isDirectory: true)
        let projectsDir = tempRoot.appendingPathComponent("projects", isDirectory: true)
        let workspaceDir = tempRoot.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let flatProjectJSON: [String: Any] = [
            "workspacePath": workspaceDir.path,
            "permissionGrants": [
                "command(swift test)",
                "unsandboxed(git push)"
            ]
        ]
        let nestedProjectJSON: [String: Any] = [
            "workspacePath": workspaceDir.path,
            "userSettings": [
                "permissionGrants": [
                    "allow": ["command(cargo build)", "unsandboxed(docker push)"]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: flatProjectJSON)
            .write(to: projectsDir.appendingPathComponent("repo-flat.json"))
        try JSONSerialization.data(withJSONObject: nestedProjectJSON)
            .write(to: projectsDir.appendingPathComponent("repo-nested.json"))

        let mergedSettings = AgyPermissionSettings.loadMerged(
            globalURL: nil,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: [workspaceDir.path],
            cwd: workspaceDir.path
        )

        let allowedBypassCases = [
            ToolCallContext(toolName: "run_command", commandPreview: "swift test --filter Core", bypassSandbox: true, workspacePaths: [workspaceDir.path], cwd: workspaceDir.path),
            ToolCallContext(toolName: "run_command", commandPreview: "git push origin feat/zero-fp", bypassSandbox: true, workspacePaths: [workspaceDir.path], cwd: workspaceDir.path),
            ToolCallContext(toolName: "run_command", commandPreview: "git push origin feat/zero-fp", bypassSandbox: false, workspacePaths: [workspaceDir.path], cwd: workspaceDir.path),
            ToolCallContext(toolName: "run_command", commandPreview: "cargo build --release", bypassSandbox: true, workspacePaths: [workspaceDir.path], cwd: workspaceDir.path),
            ToolCallContext(toolName: "run_command", commandPreview: "docker push ghcr.io/org/app:latest", bypassSandbox: true, workspacePaths: [workspaceDir.path], cwd: workspaceDir.path)
        ]

        for ctx in allowedBypassCases {
            for mode in [ApprovalManagementMode.notifyOnly, .smartManaged, .strict] {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(ctx, mode: mode, nativeSettings: mergedSettings),
                    .passThrough,
                    "Expected passThrough for \(ctx.commandPreview) in \(mode)"
                )
                XCTAssertFalse(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(ctx, mode: mode, nativeSettings: mergedSettings),
                    "Expected false confirmation for \(ctx.commandPreview) in \(mode)"
                )
            }
        }

        // auto, proceed-in-sandbox, and always-proceed settings.
        let autoSettings = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"auto","terminalSandboxEnabled":false}"#.utf8)
        )
        let proceedInSandboxSettings = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"proceed-in-sandbox"}"#.utf8)
        )
        let alwaysProceedSettings = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"always-proceed"}"#.utf8)
        )
        let insideEdit = ToolCallContext(
            toolName: "edit_file",
            targetPath: "\(workspaceDir.path)/Sources/Main.swift",
            workspacePaths: [workspaceDir.path],
            cwd: workspaceDir.path
        )
        let sandboxedPush = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin main",
            bypassSandbox: false,
            workspacePaths: [workspaceDir.path],
            cwd: workspaceDir.path
        )
        let safeBuild = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift build",
            bypassSandbox: false,
            workspacePaths: [workspaceDir.path],
            cwd: workspaceDir.path
        )
        let bypassBuild = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift build",
            bypassSandbox: true,
            workspacePaths: [workspaceDir.path],
            cwd: workspaceDir.path
        )

        XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(safeBuild, mode: .smartManaged, nativeSettings: autoSettings))
        XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(insideEdit, mode: .smartManaged, nativeSettings: autoSettings))
        XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(insideEdit, mode: .smartManaged, nativeSettings: proceedInSandboxSettings))
        XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxedPush, mode: .smartManaged, nativeSettings: proceedInSandboxSettings))
        XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(bypassBuild, mode: .smartManaged, nativeSettings: alwaysProceedSettings))

        // In-memory session grant via ApprovalPolicyEngine auto-approves without popping up.
        var state = IslandState()
        let first = ApprovalRequest(
            id: "req-1",
            agentID: "agy:s1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "s1",
            toolName: "run_command",
            commandPreview: "swift test --filter IslandCoreTests",
            createdAt: baseDate,
            timeoutSeconds: 60
        )
        XCTAssertNil(state.enqueueApproval(first, now: baseDate))
        _ = state.advanceAlertPeekToApproval(requestID: first.id)
        _ = state.resolveCurrentApproval(decision: .allowSimilar, now: baseDate)
        state.finishConfirmation()
        XCTAssertEqual(state.presentationMode, .collapsed)

        let second = ApprovalRequest(
            id: "req-2",
            agentID: "agy:s1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "s1",
            toolName: "run_command",
            commandPreview: "swift test --filter ZeroFalsePositiveRegressionTests",
            createdAt: baseDate.addingTimeInterval(1),
            timeoutSeconds: 60
        )
        let autoResponse = state.enqueueApproval(second, now: baseDate.addingTimeInterval(1))
        XCTAssertEqual(autoResponse?.decision, .allowOnce)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.approvalQueue.isEmpty)
    }

    // MARK: - 4. Live rejected read_file & edit_file/write_file without positive signal

    func testRejectedSettingsReadWithoutPostToolUseAndEditsWithoutSignalProduceZeroPopups() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:live-fp",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/tmp/repo",
                lastUpdated: baseDate,
                isDeepIntegrated: true,
                conversationID: "live-fp"
            ),
            now: baseDate
        )

        state.handleToolActivity(
            makeStartedEvent(
                id: "tc-settings-read",
                agentID: "agy:live-fp",
                toolName: "read_file",
                preview: "/Users/lixuekaibit/.gemini/antigravity-cli/settings.json",
                isCommandTool: false,
                mayRequireApproval: true
            )
        )
        state.handleToolActivity(
            makeStartedEvent(
                id: "tc-edit-no-signal",
                agentID: "agy:live-fp",
                toolName: "edit_file",
                preview: "/tmp/repo/Sources/Foo.swift",
                isCommandTool: false,
                mayRequireApproval: true
            )
        )
        state.handleToolActivity(
            makeStartedEvent(
                id: "tc-write-no-signal",
                agentID: "agy:live-fp",
                toolName: "write_file",
                preview: "/tmp/repo/Sources/Bar.swift",
                isCommandTool: false,
                mayRequireApproval: true
            )
        )

        // No positive waiting signal -> 0 popups even after 30s.
        XCTAssertTrue(state.detectStalledTools(now: baseDate.addingTimeInterval(30.0)).isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Transcript reports ERROR (e.g. rejected read_file without PostToolUse) -> immediate cleanup.
        XCTAssertNil(
            state.handleTranscriptStepStatus(
                agentID: "agy:live-fp",
                isWaitingForUser: false,
                isTerminalStep: true,
                now: baseDate.addingTimeInterval(0.2)
            )
        )
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    // MARK: - 5. Non-AI Tern panes

    func testNonAITernPanesSendingWaitingInputProduceZeroPopups() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:finished-old",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done",
                workspacePath: "/tmp/repo",
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Tern",
                    multiplexer: "Tern",
                    paneID: "pane-reused-by-nvim"
                ),
                lastUpdated: baseDate,
                isDeepIntegrated: true,
                conversationID: "finished-old"
            ),
            now: baseDate,
            emitCompletionAlert: false
        )

        for paneID in ["nvim", "notebook.panel", "fish-shell-3", "pane-reused-by-nvim"] {
            XCTAssertNil(
                state.handleTerminalPaneState(
                    paneID: paneID,
                    multiplexer: "Tern",
                    state: "waiting_input",
                    now: baseDate.addingTimeInterval(1)
                ),
                "Non-AI pane \(paneID) must not pop up"
            )
        }
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    func testTernWaitingInputDoesNotCollideWithOtherTerminalPaneIDOne() {
        var state = IslandState()
        for (idx, terminalApp) in ["WezTerm", "iTerm2", "Kitty"].enumerated() {
            state.upsertAgent(
                AgentInstance(
                    id: "cli:agy:\(2000 + idx)",
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .running,
                    subtitle: "\(terminalApp) session",
                    workspacePath: "/tmp/repo-\(idx)",
                    processIdentifier: Int32(2000 + idx),
                    terminalInfo: TerminalSessionInfo(
                        terminalApp: terminalApp,
                        multiplexer: nil,
                        paneID: "1",
                        isSplitPane: true
                    ),
                    lastUpdated: baseDate,
                    isDeepIntegrated: false
                ),
                now: baseDate
            )
        }

        XCTAssertNil(
            state.handleTerminalPaneState(
                paneID: "1",
                multiplexer: "Tern",
                state: "waiting_input",
                now: baseDate.addingTimeInterval(1)
            )
        )
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // A Tern agent with matching terminalApp and nil multiplexer still matches pane "1".
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:2999",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Tern session",
                workspacePath: "/tmp/repo-tern",
                processIdentifier: 2999,
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Tern",
                    multiplexer: nil,
                    paneID: "1",
                    isSplitPane: true
                ),
                lastUpdated: baseDate,
                isDeepIntegrated: false
            ),
            now: baseDate
        )
        let notice = state.handleTerminalPaneState(
            paneID: "1",
            multiplexer: "Tern",
            state: "waiting_input",
            now: baseDate.addingTimeInterval(2)
        )
        XCTAssertEqual(notice?.id, IslandState.paneWaitNoticeID(for: "1"))
        XCTAssertEqual(notice?.actionPayload, "focus-agent:cli:agy:2999")
    }

    func testFinishingOneOfTwoConcurrentToolsDoesNotDismissPaneWaitAlert() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-concurrent",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Tern",
                    multiplexer: "Tern",
                    paneID: "p-concurrent",
                    isSplitPane: true
                ),
                lastUpdated: baseDate,
                isDeepIntegrated: true,
                conversationID: "conv-concurrent"
            ),
            now: baseDate
        )

        let toolA = makeStartedEvent(
            id: "tc-concurrent-a",
            agentID: "agy:conv-concurrent",
            toolName: "run_command",
            preview: "swift build",
            isCommandTool: true,
            mayRequireApproval: false,
            at: baseDate
        )
        let toolB = makeStartedEvent(
            id: "tc-concurrent-b",
            agentID: "agy:conv-concurrent",
            toolName: "run_command",
            preview: "git push origin main",
            isCommandTool: true,
            mayRequireApproval: false,
            at: baseDate.addingTimeInterval(0.1)
        )
        state.handleToolActivity(toolA)
        state.handleToolActivity(toolB)

        let notice = state.handleTerminalPaneState(
            paneID: "p-concurrent",
            multiplexer: "Tern",
            state: "waiting_input",
            now: baseDate.addingTimeInterval(0.5)
        )
        XCTAssertEqual(notice?.id, IslandState.paneWaitNoticeID(for: "p-concurrent"))

        var finishedA = toolA
        finishedA.phase = .finished
        finishedA.timestamp = baseDate.addingTimeInterval(1.0)
        state.handleToolActivity(finishedA)
        XCTAssertTrue(
            state.extensionNotices.contains { $0.id == IslandState.paneWaitNoticeID(for: "p-concurrent") },
            "Pane waiting alert must remain while tool B is still in flight"
        )
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, IslandState.paneWaitNoticeID(for: "p-concurrent"))
        } else {
            XCTFail("Expected pane waiting alert to stay presented while tool B is in flight")
        }

        var finishedB = toolB
        finishedB.phase = .finished
        finishedB.timestamp = baseDate.addingTimeInterval(2.0)
        state.handleToolActivity(finishedB)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    // MARK: - 6. Positive authoritative waiting signals

    func testPositiveSignalsPopupAndAutoDismissAcrossTernTranscriptAndAskQuestion() {
        var state = IslandState()
        state.upsertAgent(makeTernFallbackAgent(id: "cli:agy:1001", paneID: "p-1001", pid: 1001), now: baseDate)
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-pos",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: baseDate,
                isDeepIntegrated: true,
                conversationID: "conv-pos",
                conversationTitle: "Zero FP Session"
            ),
            now: baseDate
        )

        // 6a. Tern waiting_input pops up with enriched sandboxed tool preview, dismisses on working / idle / closed / PostToolUse.
        let sandboxedTool = makeStartedEvent(
            id: "tc-pos-cmd",
            agentID: "agy:conv-pos",
            toolName: "run_command",
            preview: "swift test --filter ZeroFalsePositiveRegressionTests",
            isCommandTool: true,
            mayRequireApproval: false
        )
        state.handleToolActivity(sandboxedTool)
        XCTAssertTrue(state.detectStalledTools(now: baseDate.addingTimeInterval(10)).isEmpty)

        for dismissState in ["working", "idle", "closed"] {
            let notice = state.handleTerminalPaneState(
                paneID: "p-1001",
                multiplexer: "Tern",
                state: "waiting_input",
                now: baseDate.addingTimeInterval(11)
            )
            XCTAssertEqual(notice?.id, IslandState.paneWaitNoticeID(for: "p-1001"))
            XCTAssertEqual(notice?.body, "run_command · swift test --filter ZeroFalsePositiveRegressionTests")
            XCTAssertEqual(notice?.actionPayload, "focus-agent:agy:conv-pos")
            if case .extensionAlert(let active) = state.presentationMode {
                XCTAssertEqual(active.id, IslandState.paneWaitNoticeID(for: "p-1001"))
            } else {
                XCTFail("Expected Tern waiting_input popup")
            }

            _ = state.handleTerminalPaneState(
                paneID: "p-1001",
                multiplexer: "Tern",
                state: dismissState,
                now: baseDate.addingTimeInterval(12)
            )
            XCTAssertTrue(state.extensionNotices.isEmpty, "Expected dismiss on \(dismissState)")
            XCTAssertEqual(state.presentationMode, .collapsed)
        }

        _ = state.handleTerminalPaneState(
            paneID: "p-1001",
            multiplexer: "Tern",
            state: "waiting_input",
            now: baseDate.addingTimeInterval(13)
        )
        var finishedTool = sandboxedTool
        finishedTool.phase = .finished
        finishedTool.timestamp = baseDate.addingTimeInterval(14)
        state.handleToolActivity(finishedTool)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // 6b. Transcript WAITING_FOR_USER pops up and dismisses on terminal step (DONE / ERROR / CANCELED).
        let txNotice = state.handleTranscriptStepStatus(
            agentID: "agy:conv-pos",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "edit_file",
            preview: "/tmp/repo/Package.swift",
            now: baseDate.addingTimeInterval(15)
        )
        XCTAssertEqual(txNotice?.id, IslandState.transcriptWaitNoticeID(for: "agy:conv-pos"))
        XCTAssertEqual(txNotice?.body, "edit_file · /tmp/repo/Package.swift")
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, IslandState.transcriptWaitNoticeID(for: "agy:conv-pos"))
        } else {
            XCTFail("Expected transcript WAITING_FOR_USER popup")
        }
        _ = state.handleTranscriptStepStatus(
            agentID: "agy:conv-pos",
            isWaitingForUser: false,
            isTerminalStep: true,
            now: baseDate.addingTimeInterval(16)
        )
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // 6c. ask_question pops up after 1.5s and dismisses on PostToolUse or ERROR (isTerminalStep).
        let askEvent = makeStartedEvent(
            id: "tc-ask-1",
            agentID: "agy:conv-pos",
            toolName: "ask_question",
            preview: "Deploy to staging?",
            isCommandTool: false,
            mayRequireApproval: true,
            at: baseDate.addingTimeInterval(20)
        )
        state.handleToolActivity(askEvent)
        XCTAssertTrue(state.detectStalledTools(now: baseDate.addingTimeInterval(21.4)).isEmpty)
        let askNotices = state.detectStalledTools(now: baseDate.addingTimeInterval(21.6))
        XCTAssertEqual(askNotices.map(\.id), [IslandState.terminalWaitNoticeID(for: "tc-ask-1")])
        var askFinished = askEvent
        askFinished.phase = .finished
        askFinished.timestamp = baseDate.addingTimeInterval(22)
        state.handleToolActivity(askFinished)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        let askEvent2 = makeStartedEvent(
            id: "tc-ask-2",
            agentID: "agy:conv-pos",
            toolName: "ask_question",
            preview: "Continue?",
            isCommandTool: false,
            mayRequireApproval: true,
            at: baseDate.addingTimeInterval(30)
        )
        state.handleToolActivity(askEvent2)
        XCTAssertEqual(
            state.detectStalledTools(now: baseDate.addingTimeInterval(31.6)).map(\.id),
            [IslandState.terminalWaitNoticeID(for: "tc-ask-2")]
        )
        _ = state.handleTranscriptStepStatus(
            agentID: "agy:conv-pos",
            isWaitingForUser: false,
            isTerminalStep: true,
            now: baseDate.addingTimeInterval(32)
        )
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }
}
