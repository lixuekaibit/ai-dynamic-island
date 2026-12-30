import Foundation
import XCTest
@testable import IslandCore

final class SmartManagedApprovalTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_740_000_000)

    func testAgyPermissionSettingsPrecedenceAndFileImplications() {
        let json = """
        {
          "permissions": {
            "defaultMode": "accept-edits",
            "allow": [
              "write_file(/workspace/repo/src/*)",
              "command(swift test)",
              "mcp(github/*)",
              "read_url(antigravity.google)"
            ],
            "ask": [
              "write_file(/workspace/repo/src/secrets/*)",
              "command(git push)"
            ],
            "deny": [
              "read_file(/etc/passwd)",
              "read_file(/workspace/repo/src/secrets/private.key)",
              "command(regex:rm\\\\s+-rf)"
            ]
          }
        }
        """

        let settings = AgyPermissionSettings.parse(data: Data(json.utf8))
        XCTAssertEqual(settings.permissionMode, .acceptEdits)

        // write_file allow implies read_file allow on the same path
        XCTAssertEqual(
            settings.evaluate(
                toolName: "read_file",
                commandPreview: "/workspace/repo/src/App.swift",
                targetPath: "/workspace/repo/src/App.swift"
            ),
            .allow
        )

        // ask overrides allow
        XCTAssertEqual(
            settings.evaluate(
                toolName: "edit_file",
                commandPreview: "/workspace/repo/src/secrets/token.json",
                targetPath: "/workspace/repo/src/secrets/token.json"
            ),
            .ask
        )

        // deny overrides ask & allow; denying read_file also denies write_file
        XCTAssertEqual(
            settings.evaluate(
                toolName: "write_file",
                commandPreview: "/workspace/repo/src/secrets/private.key",
                targetPath: "/workspace/repo/src/secrets/private.key"
            ),
            .deny
        )
        XCTAssertEqual(
            settings.evaluate(
                toolName: "edit_file",
                commandPreview: "/etc/passwd",
                targetPath: "/etc/passwd"
            ),
            .deny
        )

        // command prefix and regex
        XCTAssertEqual(
            settings.evaluate(toolName: "run_command", commandPreview: "swift test --filter Core"),
            .allow
        )
        XCTAssertEqual(
            settings.evaluate(toolName: "run_command", commandPreview: "git push origin main"),
            .ask
        )
        XCTAssertEqual(
            settings.evaluate(toolName: "run_command", commandPreview: "rm -rf /tmp/foo"),
            .deny
        )

        // MCP wildcard and URL subdomain
        XCTAssertEqual(
            settings.evaluate(
                toolName: "call_mcp_tool",
                commandPreview: "github/list_prs",
                mcpServer: "github",
                mcpTool: "list_prs"
            ),
            .allow
        )
        XCTAssertEqual(
            settings.evaluate(
                toolName: "read_url",
                commandPreview: "https://docs.antigravity.google/hooks",
                targetURL: "https://docs.antigravity.google/hooks"
            ),
            .allow
        )
    }

    func testToolApprovalEvaluatorSmartManagedNotifyOnlyAndStrictModes() {
        let workspace = "/tmp/ws-project"
        let insideRead = ToolCallContext(
            toolName: "read_file",
            commandPreview: "\(workspace)/Sources/App.swift",
            targetPath: "\(workspace)/Sources/App.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let outsideRead = ToolCallContext(
            toolName: "read_file",
            commandPreview: "/Users/dev/.gemini/config/hooks.json",
            targetPath: "/Users/dev/.gemini/config/hooks.json",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let workspaceEdit = ToolCallContext(
            toolName: "edit_file",
            commandPreview: "\(workspace)/Sources/App.swift",
            targetPath: "\(workspace)/Sources/App.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let sandboxedCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let bypassCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git checkout -b feat/test",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let mcpCall = ToolCallContext(
            toolName: "call_mcp_tool",
            commandPreview: "google-drive/search",
            mcpServer: "google-drive",
            mcpTool: "search",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let unknownFutureTool = ToolCallContext(
            toolName: "access_keychain_secret",
            commandPreview: "prod-api-key",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let askQuestionTool = ToolCallContext(
            toolName: "ask_question",
            commandPreview: "Choose option",
            workspacePaths: [workspace],
            cwd: workspace
        )

        // Smart Managed Mode (default agy settings)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(insideRead, mode: .smartManaged), .passThrough)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(askQuestionTool, mode: .smartManaged), .passThrough)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(sandboxedCommand, mode: .smartManaged), .passThrough)

        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(outsideRead, mode: .smartManaged) {
            XCTAssertEqual(risk, .fileAccess)
        } else {
            XCTFail("Expected out-of-workspace read_file to require approval")
        }

        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(workspaceEdit, mode: .smartManaged) {
            XCTAssertEqual(risk, .fileWrite)
        } else {
            XCTFail("Expected edit_file to require approval in default mode")
        }

        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(bypassCommand, mode: .smartManaged) {
            XCTAssertEqual(risk, .shellCommand)
        } else {
            XCTFail("Expected BypassSandbox command to require approval")
        }

        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(mcpCall, mode: .smartManaged) {
            XCTAssertEqual(risk, .externalTool)
        } else {
            XCTFail("Expected MCP call to require approval")
        }

        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(unknownFutureTool, mode: .smartManaged) {
            XCTAssertEqual(risk, .externalTool)
        } else {
            XCTFail("Expected unknown future tool to require approval in smartManaged mode")
        }

        // accept-edits in agy settings allows workspace edits silently
        let acceptEditsSettings = AgyPermissionSettings(permissionMode: .acceptEdits)
        XCTAssertEqual(
            ToolApprovalEvaluator.evaluate(workspaceEdit, mode: .smartManaged, nativeSettings: acceptEditsSettings),
            .passThrough
        )

        // Notify-only mode passes everything through to Layer 3 stall watchdog
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(outsideRead, mode: .notifyOnly), .passThrough)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(workspaceEdit, mode: .notifyOnly), .passThrough)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(bypassCommand, mode: .notifyOnly), .passThrough)
        XCTAssertEqual(ToolApprovalEvaluator.evaluate(unknownFutureTool, mode: .notifyOnly), .passThrough)

        // Strict mode intercepts even sandboxed commands and workspace edits regardless of accept-edits
        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(sandboxedCommand, mode: .strict) {
            XCTAssertEqual(risk, .shellCommand)
        } else {
            XCTFail("Expected strict mode to intercept sandboxed commands")
        }
        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
            workspaceEdit,
            mode: .strict,
            nativeSettings: acceptEditsSettings
        ) {
            XCTAssertEqual(risk, .fileWrite)
        } else {
            XCTFail("Expected strict mode to intercept workspace edits")
        }
    }

    func testNativePermissionOverridesAndRulePersistenceAcrossRestart() throws {
        var engine = ApprovalPolicyEngine()

        let editReq = ApprovalRequest(
            id: "r-edit-1",
            agentID: "agy:1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "c1",
            toolName: "edit_file",
            commandPreview: "/repo/Sources/Models.swift",
            workingDirectory: "/repo"
        )
        XCTAssertEqual(engine.exactPermissionOverrideToken(for: editReq), "write_file(/repo/Sources/Models.swift)")
        XCTAssertEqual(engine.permissionOverrideToken(for: editReq), "write_file(/repo/Sources/*)")

        let readReq = ApprovalRequest(
            id: "r-read-1",
            agentID: "agy:1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "c1",
            toolName: "read_file",
            commandPreview: "/Users/dev/.gemini/config/hooks.json",
            workingDirectory: "/repo"
        )
        XCTAssertEqual(engine.exactPermissionOverrideToken(for: readReq), "read_file(/Users/dev/.gemini/config/hooks.json)")
        XCTAssertEqual(engine.permissionOverrideToken(for: readReq), "read_file(/Users/dev/.gemini/config/*)")

        let mcpReq = ApprovalRequest(
            id: "r-mcp-1",
            agentID: "agy:1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "c1",
            toolName: "call_mcp_tool",
            commandPreview: "google-drive/search"
        )
        XCTAssertEqual(engine.exactPermissionOverrideToken(for: mcpReq), "mcp(google-drive/search)")
        XCTAssertEqual(engine.permissionOverrideToken(for: mcpReq), "mcp(google-drive/*)")

        // Same directory sibling file matches after addRule
        _ = engine.addRule(for: editReq)
        let siblingEdit = ApprovalRequest(
            id: "r-edit-2",
            agentID: "agy:1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "c1",
            toolName: "edit_file",
            commandPreview: "/repo/Sources/Other.swift",
            workingDirectory: "/repo"
        )
        let differentDirEdit = ApprovalRequest(
            id: "r-edit-3",
            agentID: "agy:1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "c1",
            toolName: "edit_file",
            commandPreview: "/repo/Tests/OtherTests.swift",
            workingDirectory: "/repo"
        )
        XCTAssertTrue(engine.matches(siblingEdit))
        XCTAssertFalse(engine.matches(differentDirEdit))

        // Persist and restore rules via IslandState snapshot
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("island-rules-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let persistence = PendingTasksPersistence(
            fileURL: tempDir.appendingPathComponent("pending-tasks.json")
        )

        var state1 = IslandState()
        _ = state1.enqueueApproval(editReq, now: fixedDate)
        let responses = state1.resolveCurrentApprovalCascade(decision: .allowSimilar, now: fixedDate)
        XCTAssertEqual(responses.first?.permissionOverrides, ["write_file(/repo/Sources/*)"])
        try persistence.save(state1.makePersistedSnapshot(now: fixedDate))

        let loaded = try XCTUnwrap(persistence.load())
        XCTAssertEqual(loaded.savedApprovalRules.count, 1)

        var state2 = IslandState()
        state2.restorePersistedSnapshot(loaded, now: fixedDate.addingTimeInterval(60))
        XCTAssertEqual(state2.savedApprovalRuleCount, 1)
        let autoResponse = state2.enqueueApproval(siblingEdit, now: fixedDate.addingTimeInterval(65))
        XCTAssertEqual(autoResponse?.decision, .allowOnce)

        state2.clearSavedApprovalRules()
        XCTAssertEqual(state2.savedApprovalRuleCount, 0)
    }

    func testStallDetectorAlertsOnStalledToolsRespectsChildProcessAndAutoDismisses() {
        var state = IslandState()

        // Non-command tool waiting for terminal prompt
        let readEvent = ToolActivityEvent(
            toolCallID: "tc-read-1",
            agentID: "agy:conv-1",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "read_file",
            preview: "/Users/dev/.gemini/config/hooks.json",
            agentPID: 61054,
            phase: .started,
            isCommandTool: false,
            timestamp: fixedDate
        )
        state.handleToolActivity(readEvent)

        // Zero-FP policy: read_file never fires a timer-based stall notice.
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(1.0)).isEmpty)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(1.6)).isEmpty)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(10.0)).isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        // ask_question DOES emit a persistent terminal-wait notice after 1.5s and clears on finish.
        let askEvent = ToolActivityEvent(
            toolCallID: "tc-ask-stall",
            agentID: "agy:conv-ask",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-ask",
            toolName: "ask_question",
            preview: "Proceed with release?",
            agentPID: 61054,
            phase: .started,
            isCommandTool: false,
            timestamp: fixedDate
        )
        state.handleToolActivity(askEvent)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(1.0)).isEmpty)
        let generated = state.detectStalledTools(now: fixedDate.addingTimeInterval(1.6))
        XCTAssertEqual(generated.count, 1)
        XCTAssertEqual(generated[0].id, "terminal-wait:tc-ask-stall")
        XCTAssertEqual(generated[0].badgeText, "终端待确认")
        XCTAssertTrue(generated[0].persistUntilDismissed)
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, "terminal-wait:tc-ask-stall")
            XCTAssertTrue(active.persistUntilDismissed)
        } else {
            XCTFail("Expected terminal-wait extension alert to be presented")
        }

        // PostToolUse (.finished) clears in-flight record and auto-dismisses notice
        var finishedAsk = askEvent
        finishedAsk.phase = .finished
        finishedAsk.timestamp = fixedDate.addingTimeInterval(4.0)
        state.handleToolActivity(finishedAsk)
        var finishedRead = readEvent
        finishedRead.phase = .finished
        finishedRead.timestamp = fixedDate.addingTimeInterval(4.0)
        state.handleToolActivity(finishedRead)
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Command tool never fires a timer-based stall alert even without a new child process.
        let buildEvent = ToolActivityEvent(
            toolCallID: "tc-build-1",
            agentID: "agy:conv-2",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-2",
            toolName: "run_command",
            preview: "swift build",
            agentPID: 61054,
            phase: .started,
            isCommandTool: true,
            timestamp: fixedDate
        )
        state.handleToolActivity(buildEvent, baselineChildPIDs: [61057])
        let whileRunning = state.detectStalledTools(
            now: fixedDate.addingTimeInterval(10.0),
            recordHasNewChildProcess: { _ in false }
        )
        XCTAssertTrue(whileRunning.isEmpty)

        // Authoritative transcript WAITING_FOR_USER pops up for run_command and clears on Stop (.completed).
        let promptCmdEvent = ToolActivityEvent(
            toolCallID: "tc-cmd-prompt",
            agentID: "agy:conv-3",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-3",
            toolName: "run_command",
            preview: "git add . && git commit -m test",
            agentPID: 61054,
            phase: .started,
            isCommandTool: true,
            timestamp: fixedDate
        )
        state.handleToolActivity(promptCmdEvent, baselineChildPIDs: [61057])
        XCTAssertTrue(
            state.detectStalledTools(
                now: fixedDate.addingTimeInterval(1.6),
                recordHasNewChildProcess: { _ in false }
            ).isEmpty
        )
        let cmdWaitNotice = state.handleTranscriptStepStatus(
            agentID: "agy:conv-3",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "run_command",
            preview: "git add . && git commit -m test",
            now: fixedDate.addingTimeInterval(1.6)
        )
        XCTAssertEqual(cmdWaitNotice?.id, IslandState.transcriptWaitNoticeID(for: "agy:conv-3"))
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, IslandState.transcriptWaitNoticeID(for: "agy:conv-3"))
        } else {
            XCTFail("Expected transcript-wait alert to be visible")
        }

        // Stop cleans up remaining in-flight tools and dismisses the transcript-wait notice.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-3",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done",
                lastUpdated: fixedDate.addingTimeInterval(5.0),
                isDeepIntegrated: true
            ),
            now: fixedDate.addingTimeInterval(5.0),
            emitCompletionAlert: false
        )
        XCTAssertNil(state.inFlightTools["tc-cmd-prompt"])
        XCTAssertFalse(state.extensionNotices.contains(where: { $0.id == IslandState.transcriptWaitNoticeID(for: "agy:conv-3") }))
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    @MainActor
    func testPersistentTerminalWaitAlertDoesNotAutoCollapseAfterShortTimeout() async {
        let store = IslandStore(
            extensionAutoDismissDuration: .milliseconds(40),
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil
        )
        let event = ToolActivityEvent(
            toolCallID: "tc-persist-1",
            agentID: "agy:conv-p",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-p",
            toolName: "ask_question",
            preview: "Proceed with commit?",
            agentPID: 61054,
            phase: .started,
            isCommandTool: false,
            timestamp: fixedDate
        )
        store.handleToolActivity(event, baselineChildPIDs: [61057])
        _ = store.detectStalledTools(
            now: fixedDate.addingTimeInterval(2.0),
            recordHasNewChildProcess: { _ in false }
        )

        try? await Task.sleep(for: .milliseconds(100))

        // Still visible because persistUntilDismissed == true
        if case .extensionAlert(let active) = store.presentationMode {
            XCTAssertEqual(active.id, "terminal-wait:tc-persist-1")
        } else {
            XCTFail("Expected persistent terminal-wait alert to stay visible")
        }

        // Unblocked when tool finishes -> collapses immediately
        var finished = event
        finished.phase = .finished
        finished.timestamp = fixedDate.addingTimeInterval(3.0)
        store.handleToolActivity(finished)
        XCTAssertEqual(store.presentationMode, .collapsed)
    }

    func testApprovalRiskClassifierSafeAndInteractivePromptTools() {
        let nonInteractiveTools = [
            "update_steps",
            "manage_task",
            "manage_subagents",
            "define_subagent",
            "invoke_subagent",
            "send_message",
            "list_resources",
            "search_web",
            "schedule",
            "swarm",
            "run_workflow",
            "  SEARCH_WEB  "
        ]

        for tool in nonInteractiveTools {
            XCTAssertTrue(ApprovalRiskClassifier.isNonInteractiveSafeTool(tool), "Expected non-interactive safe: \(tool)")
            XCTAssertFalse(ApprovalRiskClassifier.isInteractiveUserPromptTool(tool), "Expected not interactive prompt: \(tool)")
            XCTAssertTrue(ApprovalRiskClassifier.isInternalSafeTool(tool), "Expected internal safe: \(tool)")
        }

        for promptTool in ["ask_question", "  ASK_QUESTION  "] {
            XCTAssertFalse(ApprovalRiskClassifier.isNonInteractiveSafeTool(promptTool))
            XCTAssertTrue(ApprovalRiskClassifier.isInteractiveUserPromptTool(promptTool))
            XCTAssertTrue(ApprovalRiskClassifier.isInternalSafeTool(promptTool))
        }

        for regularTool in ["read_file", "edit_file", "run_command", "call_mcp_tool", "read_url"] {
            XCTAssertFalse(ApprovalRiskClassifier.isNonInteractiveSafeTool(regularTool))
            XCTAssertFalse(ApprovalRiskClassifier.isInteractiveUserPromptTool(regularTool))
            XCTAssertFalse(ApprovalRiskClassifier.isInternalSafeTool(regularTool))
        }
    }

    func testMayRequireTerminalConfirmationAcrossModes() {
        let workspace = "/tmp/ws-confirm"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let searchWeb = ToolCallContext(
            toolName: "search_web",
            commandPreview: "swift concurrency",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let askQuestion = ToolCallContext(
            toolName: "ask_question",
            commandPreview: "Proceed with migration?",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let invokeSubagent = ToolCallContext(
            toolName: "invoke_subagent",
            commandPreview: "research",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let runWorkflow = ToolCallContext(
            toolName: "run_workflow",
            commandPreview: "verify",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let swarm = ToolCallContext(
            toolName: "swarm",
            commandPreview: "status",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let insideRead = ToolCallContext(
            toolName: "read_file",
            commandPreview: "\(workspace)/Sources/App.swift",
            targetPath: "\(workspace)/Sources/App.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let outsideRead = ToolCallContext(
            toolName: "read_file",
            commandPreview: "/Users/dev/.gemini/config/hooks.json",
            targetPath: "/Users/dev/.gemini/config/hooks.json",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let insideEdit = ToolCallContext(
            toolName: "edit_file",
            commandPreview: "\(workspace)/Sources/App.swift",
            targetPath: "\(workspace)/Sources/App.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let outsideEdit = ToolCallContext(
            toolName: "edit_file",
            commandPreview: "/Users/dev/other/File.swift",
            targetPath: "/Users/dev/other/File.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let sandboxedCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let bypassCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let destructiveCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "rm -rf /tmp/build",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let pushCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin main",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let mcpCall = ToolCallContext(
            toolName: "call_mcp_tool",
            commandPreview: "google-drive/search",
            mcpServer: "google-drive",
            mcpTool: "search",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let readURL = ToolCallContext(
            toolName: "read_url",
            commandPreview: "https://docs.antigravity.google/hooks",
            targetURL: "https://docs.antigravity.google/hooks",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let unknownTool = ToolCallContext(
            toolName: "custom_external_tool",
            commandPreview: "payload",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let emptyTool = ToolCallContext(toolName: "   ")

        let askSearchSettings = AgyPermissionSettings(ask: ["tool(search_web)"])
        let askCommandSettings = AgyPermissionSettings(ask: ["command(swift test)"])
        let allowOutsideReadSettings = AgyPermissionSettings(allow: ["read_file(/Users/dev/.gemini/config/*)"])
        let acceptEditsSettings = AgyPermissionSettings(permissionMode: .acceptEdits)
        let autoSettings = AgyPermissionSettings(permissionMode: .auto)
        let denySettings = AgyPermissionSettings(
            deny: [
                "command(rm -rf)",
                "command(swift test)",
                "read_file(/Users/dev/.gemini/config/hooks.json)",
                "tool(ask_question)"
            ]
        )
        let allowExternalSettings = AgyPermissionSettings(
            allow: ["mcp(google-drive/*)", "read_url(antigravity.google)"]
        )

        for mode in allModes {
            // Non-interactive safe tools skip alerts unless native ask matches.
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(searchWeb, mode: mode), "mode=\(mode)")
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    searchWeb,
                    mode: mode,
                    nativeSettings: askSearchSettings
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(invokeSubagent, mode: mode), "mode=\(mode)")
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(runWorkflow, mode: mode), "mode=\(mode)")
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(swarm, mode: mode), "mode=\(mode)")

            // ask_question retains terminal confirmation reminder.
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(askQuestion, mode: mode), "mode=\(mode)")

            // Read tools respect workspace boundary and native allow.
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(insideRead, mode: mode), "mode=\(mode)")
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(outsideRead, mode: mode), "mode=\(mode)")
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    outsideRead,
                    mode: mode,
                    nativeSettings: allowOutsideReadSettings
                ),
                "mode=\(mode)"
            )

            // File edit confirmation depends on permission mode and Island mode.
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(insideEdit, mode: mode), "mode=\(mode)")
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    outsideEdit,
                    mode: mode,
                    nativeSettings: acceptEditsSettings
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    insideEdit,
                    mode: mode,
                    nativeSettings: acceptEditsSettings
                ),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    insideEdit,
                    mode: mode,
                    nativeSettings: autoSettings
                ),
                mode == .strict,
                "mode=\(mode)"
            )

            // Command tools: sandboxed commands (including destructive/externalPush) pass in notifyOnly/smartManaged, strict requires confirmation.
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxedCommand, mode: mode),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(bypassCommand, mode: mode), "mode=\(mode)")
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(destructiveCommand, mode: mode),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushCommand, mode: mode),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    sandboxedCommand,
                    mode: mode,
                    nativeSettings: askCommandSettings
                ),
                "mode=\(mode)"
            )

            // Native deny suppresses confirmation across all modes.
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    bypassCommand,
                    mode: mode,
                    nativeSettings: denySettings
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    destructiveCommand,
                    mode: mode,
                    nativeSettings: denySettings
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    outsideRead,
                    mode: mode,
                    nativeSettings: denySettings
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    askQuestion,
                    mode: mode,
                    nativeSettings: denySettings
                ),
                "mode=\(mode)"
            )

            // External MCP and URL tools alert by default unless allowed by native settings.
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(mcpCall, mode: mode), "mode=\(mode)")
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(readURL, mode: mode), "mode=\(mode)")
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    mcpCall,
                    mode: mode,
                    nativeSettings: allowExternalSettings
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    readURL,
                    mode: mode,
                    nativeSettings: allowExternalSettings
                ),
                "mode=\(mode)"
            )

            // Unknown external tools alert by default; empty tool name never alerts.
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(unknownTool, mode: mode), "mode=\(mode)")
            XCTAssertFalse(ToolApprovalEvaluator.mayRequireTerminalConfirmation(emptyTool, mode: mode), "mode=\(mode)")
        }
    }

    func testStallWatchdogFiltersNonApprovalAndNonInteractiveTools() {
        var state = IslandState()

        // 1. search_web is ignored both with mayRequireApproval: false and defensively with true.
        let searchFalse = ToolActivityEvent(
            toolCallID: "tc-search-false",
            agentID: "agy:conv-s",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-s",
            toolName: "search_web",
            preview: "swift testing",
            phase: .started,
            isCommandTool: false,
            mayRequireApproval: false,
            timestamp: fixedDate
        )
        let searchTrue = ToolActivityEvent(
            toolCallID: "tc-search-true",
            agentID: "agy:conv-s",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-s",
            toolName: "search_web",
            preview: "swift actor",
            phase: .started,
            isCommandTool: false,
            mayRequireApproval: true,
            timestamp: fixedDate
        )
        state.handleToolActivity(searchFalse)
        state.handleToolActivity(searchTrue)

        // 2. Workspace read_file and sandboxed run_command with mayRequireApproval: false are skipped.
        let workspaceRead = ToolActivityEvent(
            toolCallID: "tc-ws-read",
            agentID: "agy:conv-w",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-w",
            toolName: "read_file",
            preview: "/tmp/ws/Sources/App.swift",
            phase: .started,
            isCommandTool: false,
            mayRequireApproval: false,
            timestamp: fixedDate
        )
        let sandboxedCmd = ToolActivityEvent(
            toolCallID: "tc-sandbox-cmd",
            agentID: "agy:conv-w",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-w",
            toolName: "run_command",
            preview: "swift test",
            phase: .started,
            isCommandTool: true,
            mayRequireApproval: false,
            timestamp: fixedDate
        )
        state.handleToolActivity(workspaceRead)
        state.handleToolActivity(sandboxedCmd)

        // Non-safe tools are recorded for preview enrichment even when mayRequireApproval == false,
        // while search_web is ignored and hasInFlightCommandTool remains false.
        XCTAssertNil(state.inFlightTools["tc-search-false"])
        XCTAssertNil(state.inFlightTools["tc-search-true"])
        XCTAssertNotNil(state.inFlightTools["tc-ws-read"])
        XCTAssertNotNil(state.inFlightTools["tc-sandbox-cmd"])
        XCTAssertFalse(state.hasInFlightCommandTool)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(6.0)).isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
        state.inFlightTools.removeAll()

        // 3. Direct InFlightToolRecord with mayRequireApproval: false or search_web is defensively skipped.
        state.inFlightTools["tc-direct-false"] = InFlightToolRecord(
            toolCallID: "tc-direct-false",
            agentID: "agy:conv-d",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-d",
            toolName: "run_command",
            preview: "swift build",
            isCommandTool: true,
            mayRequireApproval: false,
            startedAt: fixedDate
        )
        state.inFlightTools["tc-direct-search"] = InFlightToolRecord(
            toolCallID: "tc-direct-search",
            agentID: "agy:conv-d",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-d",
            toolName: "search_web",
            preview: "swift macro",
            isCommandTool: false,
            mayRequireApproval: true,
            startedAt: fixedDate
        )
        XCTAssertFalse(state.hasInFlightCommandTool)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(6.0)).isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
        state.inFlightTools.removeAll()

        // 4. Only ask_question produces a timer-based persistent alert at 1.5s;
        // regular tools never fire timer alerts and rely on positive waiting signals.
        let cases: [(id: String, toolName: String, preview: String, isCommandTool: Bool, firesTimer: Bool)] = [
            ("tc-ask-1", "ask_question", "Confirm deployment?", false, true),
            ("tc-out-read-1", "read_file", "/Users/dev/.gemini/config/hooks.json", false, false),
            ("tc-mcp-1", "call_mcp_tool", "google-drive/search", false, false),
            ("tc-bypass-1", "run_command", "git status", true, false)
        ]

        for (index, item) in cases.enumerated() {
            let start = fixedDate.addingTimeInterval(TimeInterval(index * 10))
            let started = ToolActivityEvent(
                toolCallID: item.id,
                agentID: "agy:conv-\(index)",
                agentName: "agy CLI",
                company: .google,
                conversationID: "conv-\(index)",
                toolName: item.toolName,
                preview: item.preview,
                phase: .started,
                isCommandTool: item.isCommandTool,
                mayRequireApproval: true,
                timestamp: start
            )
            state.handleToolActivity(started)
            XCTAssertNotNil(state.inFlightTools[item.id])
            XCTAssertEqual(state.hasInFlightCommandTool, item.isCommandTool)

            // Before 1.5s threshold: no stall notice yet.
            XCTAssertTrue(
                state.detectStalledTools(
                    now: start.addingTimeInterval(1.4),
                    recordHasNewChildProcess: { _ in false }
                ).isEmpty
            )

            let generated = state.detectStalledTools(
                now: start.addingTimeInterval(1.6),
                recordHasNewChildProcess: { _ in false }
            )
            if item.firesTimer {
                let expectedNoticeID = "terminal-wait:\(item.id)"
                XCTAssertEqual(generated.map(\.id), [expectedNoticeID])
                XCTAssertEqual(generated.first?.badgeText, "终端待确认")
                XCTAssertEqual(generated.first?.persistUntilDismissed, true)
                if case .extensionAlert(let active) = state.presentationMode {
                    XCTAssertEqual(active.id, expectedNoticeID)
                } else {
                    XCTFail("Expected alert \(expectedNoticeID) to be presented")
                }
            } else {
                XCTAssertTrue(generated.isEmpty, "Unexpected timer alert for \(item.toolName)")
                XCTAssertEqual(state.presentationMode, .collapsed)
            }

            // Finish clears record, dismisses alert, and collapses island.
            var finished = started
            finished.phase = .finished
            finished.timestamp = start.addingTimeInterval(3.0)
            state.handleToolActivity(finished)
            XCTAssertNil(state.inFlightTools[item.id])
            XCTAssertTrue(state.extensionNotices.isEmpty)
            XCTAssertEqual(state.presentationMode, .collapsed)
        }
    }

    func testAllowlistedCommandsSuppressAlertsEvenForBypassExternalPushDestructiveAndStrict() {
        let workspace = "/tmp/ws-allow-cmd"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let cases: [(context: ToolCallContext, allowRule: String)] = [
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "swift test --filter Core",
                    bypassSandbox: true,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(swift test)"
            ),
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "git push origin feat",
                    bypassSandbox: false,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(git push)"
            ),
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "git push origin feat",
                    bypassSandbox: true,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(git push)"
            ),
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "curl https://example.com/status",
                    bypassSandbox: true,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(curl)"
            ),
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "rm -rf ./cache",
                    bypassSandbox: false,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(rm -rf)"
            ),
            (
                ToolCallContext(
                    toolName: "run_command",
                    commandPreview: "rm -rf ./cache",
                    bypassSandbox: true,
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                "command(rm -rf)"
            )
        ]

        for item in cases {
            let allowSettings = AgyPermissionSettings(allow: [item.allowRule])
            for mode in allModes {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(item.context, mode: mode, nativeSettings: allowSettings),
                    .passThrough,
                    "Expected passThrough for \(item.context.commandPreview) mode=\(mode)"
                )
                XCTAssertFalse(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                        item.context,
                        mode: mode,
                        nativeSettings: allowSettings
                    ),
                    "Expected no stall alert for \(item.context.commandPreview) mode=\(mode)"
                )
            }
        }

        // Deny and Ask still override Allow.
        let pushContext = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin feat",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let askBeatsAllow = AgyPermissionSettings(allow: ["command(git push)"], ask: ["command(git push)"])
        let denyBeatsAllow = AgyPermissionSettings(allow: ["command(git push)"], deny: ["command(git push)"])
        for mode in allModes {
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushContext, mode: mode, nativeSettings: askBeatsAllow),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushContext, mode: mode, nativeSettings: denyBeatsAllow),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(pushContext, mode: mode, nativeSettings: denyBeatsAllow),
                .passThrough,
                "mode=\(mode)"
            )
        }
        if case .requireApproval = ToolApprovalEvaluator.evaluate(pushContext, mode: .smartManaged, nativeSettings: askBeatsAllow) {
            // expected
        } else {
            XCTFail("Expected ask rule to override allow in smartManaged mode")
        }
    }

    func testNonWhitelistedCommandsRespectSandboxBypassAndStrictModes() {
        let workspace = "/tmp/ws-sandbox-cmd"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let normalCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let bypassCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )

        let sandboxDisabled = AgyPermissionSettings(terminalSandboxEnabled: false)
        let sandboxDisabledAllowed = AgyPermissionSettings(
            allow: ["command(swift test)"],
            terminalSandboxEnabled: false
        )
        let sandboxEnabled = AgyPermissionSettings(terminalSandboxEnabled: true)
        let sandboxDefault = AgyPermissionSettings(terminalSandboxEnabled: nil)

        for mode in allModes {
            // BypassSandbox without allow always alerts.
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(bypassCommand, mode: mode), "mode=\(mode)")
            if mode == .notifyOnly {
                XCTAssertEqual(ToolApprovalEvaluator.evaluate(bypassCommand, mode: mode), .passThrough)
            } else if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(bypassCommand, mode: mode) {
                XCTAssertEqual(risk, .shellCommand)
            } else {
                XCTFail("Expected bypass command to require approval in mode=\(mode)")
            }

            // terminalSandboxEnabled == false alerts when not whitelisted.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    normalCommand,
                    mode: mode,
                    nativeSettings: sandboxDisabled
                ),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(normalCommand, mode: mode, nativeSettings: sandboxDisabled),
                    .passThrough
                )
            } else if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                normalCommand,
                mode: mode,
                nativeSettings: sandboxDisabled
            ) {
                XCTAssertEqual(risk, .shellCommand)
            } else {
                XCTFail("Expected sandbox-disabled command to require approval in mode=\(mode)")
            }

            // terminalSandboxEnabled == false stays silent when explicitly whitelisted.
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    normalCommand,
                    mode: mode,
                    nativeSettings: sandboxDisabledAllowed
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(normalCommand, mode: mode, nativeSettings: sandboxDisabledAllowed),
                .passThrough,
                "mode=\(mode)"
            )

            // terminalSandboxEnabled == true or nil stays silent in notifyOnly/smartManaged, alerts in strict.
            for settings in [sandboxEnabled, sandboxDefault] {
                XCTAssertEqual(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(normalCommand, mode: mode, nativeSettings: settings),
                    mode == .strict,
                    "mode=\(mode)"
                )
                if mode == .strict {
                    if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                        normalCommand,
                        mode: mode,
                        nativeSettings: settings
                    ) {
                        XCTAssertEqual(risk, .shellCommand)
                    } else {
                        XCTFail("Expected strict mode to require approval")
                    }
                } else {
                    XCTAssertEqual(
                        ToolApprovalEvaluator.evaluate(normalCommand, mode: mode, nativeSettings: settings),
                        .passThrough,
                        "mode=\(mode)"
                    )
                }
            }
        }
    }

    func testCompoundAndDynamicCommandsThroughEvaluator() {
        let workspace = "/tmp/ws-compound"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let compoundPush = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git status && git push origin feat",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let bothAllowed = AgyPermissionSettings(allow: ["command(git status)", "command(git push)"])
        let onlyStatusAllowed = AgyPermissionSettings(allow: ["command(git status)"])

        let dynamicCurlSandboxed = ToolCallContext(
            toolName: "run_command",
            commandPreview: "curl https://example.com/$(whoami)",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let dynamicCurlBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "curl https://example.com/$(whoami)",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let curlAllowed = AgyPermissionSettings(allow: ["command(curl)"])

        for mode in allModes {
            // Both segments whitelisted -> silent.
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(compoundPush, mode: mode, nativeSettings: bothAllowed),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(compoundPush, mode: mode, nativeSettings: bothAllowed),
                .passThrough,
                "mode=\(mode)"
            )

            // Only first segment whitelisted -> alerts.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    compoundPush,
                    mode: mode,
                    nativeSettings: onlyStatusAllowed
                ),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(compoundPush, mode: mode, nativeSettings: onlyStatusAllowed),
                    .passThrough
                )
            } else if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                compoundPush,
                mode: mode,
                nativeSettings: onlyStatusAllowed
            ) {
                XCTAssertEqual(risk, .externalPush)
            } else {
                XCTFail("Expected partially whitelisted compound command to require approval in mode=\(mode)")
            }

            // Dynamic shell construct disables prefix allow: sandboxed passes in notifyOnly/smartManaged, alerts in strict.
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(dynamicCurlSandboxed, mode: mode, nativeSettings: curlAllowed),
                mode == .strict,
                "mode=\(mode)"
            )
            if mode == .strict {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    dynamicCurlSandboxed,
                    mode: mode,
                    nativeSettings: curlAllowed
                ) {
                    XCTAssertEqual(risk, .shellCommand)
                } else {
                    XCTFail("Expected strict mode to intercept sandboxed dynamic curl when prefix allow is disabled")
                }
            } else {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(dynamicCurlSandboxed, mode: mode, nativeSettings: curlAllowed),
                    .passThrough,
                    "mode=\(mode)"
                )
            }

            // Dynamic shell construct disables prefix allow when bypassing sandbox -> alerts in all modes.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(dynamicCurlBypass, mode: mode, nativeSettings: curlAllowed),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(dynamicCurlBypass, mode: mode, nativeSettings: curlAllowed),
                    .passThrough
                )
            } else if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                dynamicCurlBypass,
                mode: mode,
                nativeSettings: curlAllowed
            ) {
                XCTAssertEqual(risk, .externalPush)
            } else {
                XCTFail("Expected dynamic shell construct command to require approval in mode=\(mode)")
            }
        }
    }

    func testAllowlistFirstAcrossAllNonCommandToolCategories() {
        let workspace = "/repo"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let cases: [(label: String, context: ToolCallContext, allowRules: [String], expectedRisk: ApprovalRiskLevel)] = [
            (
                "edit_file outside workspace",
                ToolCallContext(
                    toolName: "edit_file",
                    commandPreview: "/outside/file.swift",
                    targetPath: "/outside/file.swift",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["write_file(/outside/*)"],
                .fileWrite
            ),
            (
                "write_file outside workspace",
                ToolCallContext(
                    toolName: "write_file",
                    commandPreview: "/outside/new.swift",
                    targetPath: "/outside/new.swift",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["write_file(/outside/*)"],
                .fileWrite
            ),
            (
                "read_file outside workspace (read_file allow)",
                ToolCallContext(
                    toolName: "read_file",
                    commandPreview: "/outside/notes.md",
                    targetPath: "/outside/notes.md",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["read_file(/outside/*)"],
                .fileAccess
            ),
            (
                "read_file outside workspace (write_file implies read_file)",
                ToolCallContext(
                    toolName: "read_file",
                    commandPreview: "/outside/notes.md",
                    targetPath: "/outside/notes.md",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["write_file(/outside/*)"],
                .fileAccess
            ),
            (
                "delete_file (write_file allow)",
                ToolCallContext(
                    toolName: "delete_file",
                    commandPreview: "/repo/tmp/cache.txt",
                    targetPath: "/repo/tmp/cache.txt",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["write_file(/repo/tmp/*)"],
                .destructive
            ),
            (
                "delete_file (tool allow)",
                ToolCallContext(
                    toolName: "delete_file",
                    commandPreview: "/repo/tmp/cache.txt",
                    targetPath: "/repo/tmp/cache.txt",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["tool(delete_file)"],
                .destructive
            ),
            (
                "call_mcp_tool",
                ToolCallContext(
                    toolName: "call_mcp_tool",
                    commandPreview: "google-drive/search",
                    mcpServer: "google-drive",
                    mcpTool: "search",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["mcp(google-drive/*)"],
                .externalTool
            ),
            (
                "read_url",
                ToolCallContext(
                    toolName: "read_url",
                    commandPreview: "https://docs.antigravity.google/hooks",
                    targetURL: "https://docs.antigravity.google/hooks",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["read_url(antigravity.google)"],
                .externalTool
            ),
            (
                "unknown custom tool",
                ToolCallContext(
                    toolName: "custom_tool",
                    commandPreview: "payload",
                    workspacePaths: [workspace],
                    cwd: workspace
                ),
                ["tool(custom_tool)"],
                .externalTool
            )
        ]

        for item in cases {
            let allowSettings = AgyPermissionSettings(allow: item.allowRules)
            let emptySettings = AgyPermissionSettings()

            for mode in allModes {
                // With explicit allow -> silent across all modes (including strict).
                XCTAssertFalse(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                        item.context,
                        mode: mode,
                        nativeSettings: allowSettings
                    ),
                    "\(item.label) should be silent with allow in mode=\(mode)"
                )
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(item.context, mode: mode, nativeSettings: allowSettings),
                    .passThrough,
                    "\(item.label) should passThrough with allow in mode=\(mode)"
                )

                // Without allow -> alerts.
                XCTAssertTrue(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                        item.context,
                        mode: mode,
                        nativeSettings: emptySettings
                    ),
                    "\(item.label) should alert without allow in mode=\(mode)"
                )
                if mode == .notifyOnly {
                    XCTAssertEqual(
                        ToolApprovalEvaluator.evaluate(item.context, mode: mode, nativeSettings: emptySettings),
                        .passThrough
                    )
                } else if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    item.context,
                    mode: mode,
                    nativeSettings: emptySettings
                ) {
                    XCTAssertEqual(risk, item.expectedRisk, "\(item.label) risk mismatch in mode=\(mode)")
                } else {
                    XCTFail("\(item.label) should require approval without allow in mode=\(mode)")
                }
            }
        }
    }

    func testBypassPermissionsModeSuppressesExceptAskQuestionAndAskRules() {
        let workspace = "/tmp/ws-bypass"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let turboJSON = #"{"permissions":{"defaultMode":"turbo","ask":["command(deploy-prod)"]}}"#
        let turboSettings = AgyPermissionSettings.parse(data: Data(turboJSON.utf8))
        XCTAssertEqual(turboSettings.permissionMode, .bypassPermissions)

        let suppressedContexts = [
            ToolCallContext(
                toolName: "run_command",
                commandPreview: "swift test",
                bypassSandbox: true,
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "run_command",
                commandPreview: "rm -rf /tmp/cache",
                bypassSandbox: true,
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "edit_file",
                commandPreview: "/outside/file.swift",
                targetPath: "/outside/file.swift",
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "read_file",
                commandPreview: "/outside/secret.txt",
                targetPath: "/outside/secret.txt",
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "delete_file",
                commandPreview: "/tmp/ws-bypass/old.txt",
                targetPath: "/tmp/ws-bypass/old.txt",
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "call_mcp_tool",
                commandPreview: "google-drive/search",
                mcpServer: "google-drive",
                mcpTool: "search",
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "read_url",
                commandPreview: "https://example.com",
                targetURL: "https://example.com",
                workspacePaths: [workspace],
                cwd: workspace
            ),
            ToolCallContext(
                toolName: "unknown_tool",
                commandPreview: "data",
                workspacePaths: [workspace],
                cwd: workspace
            )
        ]

        for context in suppressedContexts {
            for mode in allModes {
                XCTAssertFalse(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                        context,
                        mode: mode,
                        nativeSettings: turboSettings
                    ),
                    "Expected bypassPermissions to suppress \(context.toolName) stall alert in mode=\(mode)"
                )
                if mode == .strict {
                    if case .requireApproval = ToolApprovalEvaluator.evaluate(
                        context,
                        mode: mode,
                        nativeSettings: turboSettings
                    ) {
                        // strict mode still intercepts when not explicitly allowlisted
                    } else {
                        XCTFail("Expected strict mode to still evaluate \(context.toolName)")
                    }
                } else {
                    XCTAssertEqual(
                        ToolApprovalEvaluator.evaluate(context, mode: mode, nativeSettings: turboSettings),
                        .passThrough,
                        "Expected bypassPermissions to passThrough \(context.toolName) in mode=\(mode)"
                    )
                }
            }
        }

        // ask_question still triggers terminal confirmation reminder even in bypassPermissions.
        let askQuestion = ToolCallContext(
            toolName: "ask_question",
            commandPreview: "Proceed?",
            workspacePaths: [workspace],
            cwd: workspace
        )
        for mode in allModes {
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    askQuestion,
                    mode: mode,
                    nativeSettings: turboSettings
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(askQuestion, mode: mode, nativeSettings: turboSettings),
                .passThrough,
                "mode=\(mode)"
            )
        }

        // Explicit ask rule still triggers even in bypassPermissions.
        let explicitAskCommand = ToolCallContext(
            toolName: "run_command",
            commandPreview: "deploy-prod --force",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        for mode in allModes {
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    explicitAskCommand,
                    mode: mode,
                    nativeSettings: turboSettings
                ),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(explicitAskCommand, mode: mode, nativeSettings: turboSettings),
                    .passThrough
                )
            } else if case .requireApproval = ToolApprovalEvaluator.evaluate(
                explicitAskCommand,
                mode: mode,
                nativeSettings: turboSettings
            ) {
                // expected
            } else {
                XCTFail("Expected explicit ask rule to override bypassPermissions in mode=\(mode)")
            }
        }
    }

    func testToolPermissionModesAlwaysProceedProceedInSandboxAndRequestReview() {
        let workspace = "/tmp/ws-tool-perm"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let alwaysProceed = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"always-proceed","ask":["command(deploy-prod)"]}"#.utf8)
        )
        let proceedInSandbox = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"proceed-in-sandbox"}"#.utf8)
        )
        let requestReview = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"request-review"}"#.utf8)
        )

        XCTAssertEqual(alwaysProceed.permissionMode, .bypassPermissions)
        XCTAssertEqual(proceedInSandbox.permissionMode, .proceedInSandbox)
        XCTAssertEqual(requestReview.permissionMode, .defaultMode)

        let insideEdit = ToolCallContext(
            toolName: "edit_file",
            commandPreview: "\(workspace)/Sources/App.swift",
            targetPath: "\(workspace)/Sources/App.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let outsideEdit = ToolCallContext(
            toolName: "edit_file",
            commandPreview: "/outside/Secret.swift",
            targetPath: "/outside/Secret.swift",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let sandboxedCmd = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let bypassCmd = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin main",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let askQuestion = ToolCallContext(
            toolName: "ask_question",
            commandPreview: "Continue?",
            workspacePaths: [workspace],
            cwd: workspace
        )
        let explicitAskCmd = ToolCallContext(
            toolName: "run_command",
            commandPreview: "deploy-prod --force",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )

        for mode in allModes {
            // always-proceed suppresses non-ask tool alerts while keeping ask_question and explicit ask rules.
            for ctx in [insideEdit, outsideEdit, sandboxedCmd, bypassCmd] {
                XCTAssertFalse(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                        ctx,
                        mode: mode,
                        nativeSettings: alwaysProceed
                    ),
                    "always-proceed should suppress \(ctx.toolName) mode=\(mode)"
                )
                if mode != .strict {
                    XCTAssertEqual(
                        ToolApprovalEvaluator.evaluate(ctx, mode: mode, nativeSettings: alwaysProceed),
                        .passThrough,
                        "mode=\(mode)"
                    )
                }
            }
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    askQuestion,
                    mode: mode,
                    nativeSettings: alwaysProceed
                ),
                "mode=\(mode)"
            )
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    explicitAskCmd,
                    mode: mode,
                    nativeSettings: alwaysProceed
                ),
                "mode=\(mode)"
            )

            // proceed-in-sandbox allows workspace edit_file and sandboxed run_command silently (except strict mode).
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    insideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    sandboxedCmd,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                mode == .strict,
                "mode=\(mode)"
            )
            if mode == .strict {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    insideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ) {
                    XCTAssertEqual(risk, .fileWrite)
                } else {
                    XCTFail("Expected strict mode to intercept insideEdit in proceedInSandbox")
                }
            } else {
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(insideEdit, mode: mode, nativeSettings: proceedInSandbox),
                    .passThrough,
                    "mode=\(mode)"
                )
                XCTAssertEqual(
                    ToolApprovalEvaluator.evaluate(sandboxedCmd, mode: mode, nativeSettings: proceedInSandbox),
                    .passThrough,
                    "mode=\(mode)"
                )
            }

            // proceed-in-sandbox still alerts on outside-workspace edit_file and non-whitelisted bypass command.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    outsideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                "mode=\(mode)"
            )
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    bypassCmd,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                "mode=\(mode)"
            )
            if mode != .notifyOnly {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    outsideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ) {
                    XCTAssertEqual(risk, .fileWrite)
                } else {
                    XCTFail("Expected outsideEdit to require approval in proceedInSandbox mode=\(mode)")
                }
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    bypassCmd,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ) {
                    XCTAssertEqual(risk, .externalPush)
                } else {
                    XCTFail("Expected bypassCmd to require approval in proceedInSandbox mode=\(mode)")
                }
            }

            // request-review behaves like defaultMode (workspace edit_file requires confirmation).
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    insideEdit,
                    mode: mode,
                    nativeSettings: requestReview
                ),
                "mode=\(mode)"
            )
            if mode != .notifyOnly {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    insideEdit,
                    mode: mode,
                    nativeSettings: requestReview
                ) {
                    XCTAssertEqual(risk, .fileWrite)
                } else {
                    XCTFail("Expected request-review to require approval for insideEdit mode=\(mode)")
                }
            }
        }
    }

    func testUnsandboxedRulesInToolApprovalEvaluator() {
        let workspace = "/tmp/ws-unsandboxed"
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let pushBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin main",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let pushSandboxed = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push origin main",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let statusBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git status",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let statusSandboxed = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git status",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let rmBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "rm -rf /tmp/x",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let rmSandboxed = ToolCallContext(
            toolName: "run_command",
            commandPreview: "rm -rf /tmp/x",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let mixedCompoundBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git status && git push origin main",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let mixedCompoundSandboxed = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git status && git push origin main",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        let dynamicPushBypass = ToolCallContext(
            toolName: "run_command",
            commandPreview: "git push $(whoami)",
            bypassSandbox: true,
            workspacePaths: [workspace],
            cwd: workspace
        )

        let allowPush = AgyPermissionSettings(allow: ["unsandboxed(git push)"])
        let askUnsandboxed = AgyPermissionSettings(allow: ["command(git)"], ask: ["unsandboxed(*)"])
        let denyRmRf = AgyPermissionSettings(deny: ["unsandboxed(rm -rf)"])
        let denyRmRfNoSandbox = AgyPermissionSettings(deny: ["unsandboxed(rm -rf)"], terminalSandboxEnabled: false)
        let allowMixed = AgyPermissionSettings(allow: ["command(git status)", "unsandboxed(git push)"])

        for mode in allModes {
            // allow: unsandboxed(git push) matches BOTH BypassSandbox: true and false across all modes.
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(pushBypass, mode: mode, nativeSettings: allowPush),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushBypass, mode: mode, nativeSettings: allowPush),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(pushSandboxed, mode: mode, nativeSettings: allowPush),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushSandboxed, mode: mode, nativeSettings: allowPush),
                "mode=\(mode)"
            )

            // ask: unsandboxed(*) triggers on BypassSandbox: true even with command(git) allow, ignored when false.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(statusBypass, mode: mode, nativeSettings: askUnsandboxed),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    statusSandboxed,
                    mode: mode,
                    nativeSettings: askUnsandboxed
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(statusSandboxed, mode: mode, nativeSettings: askUnsandboxed),
                .passThrough,
                "mode=\(mode)"
            )
            if mode != .notifyOnly {
                if case .requireApproval = ToolApprovalEvaluator.evaluate(
                    statusBypass,
                    mode: mode,
                    nativeSettings: askUnsandboxed
                ) {
                    // expected
                } else {
                    XCTFail("Expected ask unsandboxed(*) to override command(git) in mode=\(mode)")
                }
            }

            // deny: unsandboxed(rm -rf) denies when BypassSandbox: true, ignored when false.
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(rmBypass, mode: mode, nativeSettings: denyRmRf),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(rmBypass, mode: mode, nativeSettings: denyRmRf),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(rmSandboxed, mode: mode, nativeSettings: denyRmRf),
                mode == .strict,
                "mode=\(mode)"
            )
            // With terminalSandboxEnabled == false, confirm unsandboxed deny did not suppress sandboxed rm -rf.
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    rmSandboxed,
                    mode: mode,
                    nativeSettings: denyRmRfNoSandbox
                ),
                "mode=\(mode)"
            )
            if mode != .notifyOnly {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    rmSandboxed,
                    mode: mode,
                    nativeSettings: denyRmRfNoSandbox
                ) {
                    XCTAssertEqual(risk, .destructive)
                } else {
                    XCTFail("Expected sandboxed rm -rf without sandbox to ignore unsandboxed deny in mode=\(mode)")
                }
            }

            // Mixed compound command with command(git status) + unsandboxed(git push) allows both bypass and sandboxed.
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(mixedCompoundBypass, mode: mode, nativeSettings: allowMixed),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    mixedCompoundBypass,
                    mode: mode,
                    nativeSettings: allowMixed
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                ToolApprovalEvaluator.evaluate(mixedCompoundSandboxed, mode: mode, nativeSettings: allowMixed),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    mixedCompoundSandboxed,
                    mode: mode,
                    nativeSettings: allowMixed
                ),
                "mode=\(mode)"
            )

            // Dynamic shell construct disables prefix allow for unsandboxed(git push).
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    dynamicPushBypass,
                    mode: mode,
                    nativeSettings: allowPush
                ),
                "mode=\(mode)"
            )
            if mode != .notifyOnly {
                if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                    dynamicPushBypass,
                    mode: mode,
                    nativeSettings: allowPush
                ) {
                    XCTAssertEqual(risk, .externalPush)
                } else {
                    XCTFail("Expected dynamic shell construct to defeat unsandboxed prefix allow in mode=\(mode)")
                }
            }
        }
    }

    func testSandboxedDestructiveAndExternalPushCommandsPassThrough() {
        let workspace = "/tmp/ws-sandbox-pass"
        let commands: [(preview: String, expectedRisk: ApprovalRiskLevel)] = [
            ("curl https://example.com/data", .externalPush),
            ("wget https://example.com/file.tar.gz", .externalPush),
            ("rsync -av ./dist user@host:/srv/app", .externalPush),
            ("scp ./artifact.zip user@host:/tmp/", .externalPush),
            ("rm -rf /tmp/old-build", .destructive),
            ("git push origin main", .externalPush),
            ("git clean -fd", .destructive),
            ("git reset --hard HEAD~1", .destructive)
        ]

        let sandboxSettingsList = [
            AgyPermissionSettings(),
            AgyPermissionSettings(terminalSandboxEnabled: true)
        ]
        let noSandboxAuto = AgyPermissionSettings(permissionMode: .auto, terminalSandboxEnabled: false)
        let noSandboxDefault = AgyPermissionSettings(permissionMode: .defaultMode, terminalSandboxEnabled: false)

        for entry in commands {
            let sandboxed = ToolCallContext(
                toolName: "run_command",
                commandPreview: entry.preview,
                bypassSandbox: false,
                workspacePaths: [workspace],
                cwd: workspace
            )
            let bypassed = ToolCallContext(
                toolName: "run_command",
                commandPreview: entry.preview,
                bypassSandbox: true,
                workspacePaths: [workspace],
                cwd: workspace
            )

            for settings in sandboxSettingsList {
                // Seatbelt sandbox enabled: pass through in notifyOnly and smartManaged.
                for mode in [ApprovalManagementMode.notifyOnly, .smartManaged] {
                    XCTAssertEqual(
                        ToolApprovalEvaluator.evaluate(sandboxed, mode: mode, nativeSettings: settings),
                        .passThrough,
                        "cmd=\(entry.preview) mode=\(mode)"
                    )
                    XCTAssertFalse(
                        ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxed, mode: mode, nativeSettings: settings),
                        "cmd=\(entry.preview) mode=\(mode)"
                    )
                }

                // Strict mode still intercepts sandboxed commands.
                if case .requireApproval = ToolApprovalEvaluator.evaluate(sandboxed, mode: .strict, nativeSettings: settings) {
                    // expected
                } else {
                    XCTFail("Expected strict mode to require approval for \(entry.preview)")
                }
                XCTAssertTrue(
                    ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxed, mode: .strict, nativeSettings: settings),
                    "cmd=\(entry.preview)"
                )
            }

            // Explicit ask rule still triggers even inside sandbox.
            let askSettings = AgyPermissionSettings(ask: ["command(\(entry.preview))"], terminalSandboxEnabled: true)
            if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                sandboxed,
                mode: .smartManaged,
                nativeSettings: askSettings
            ) {
                XCTAssertEqual(risk, entry.expectedRisk, "cmd=\(entry.preview)")
            } else {
                XCTFail("Expected explicit ask rule to require approval for \(entry.preview)")
            }
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxed, mode: .smartManaged, nativeSettings: askSettings),
                "cmd=\(entry.preview)"
            )

            // BypassSandbox: true still requires approval with destructive/externalPush risk.
            if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(bypassed, mode: .smartManaged) {
                XCTAssertEqual(risk, entry.expectedRisk, "cmd=\(entry.preview)")
            } else {
                XCTFail("Expected bypassSandbox=true to require approval for \(entry.preview)")
            }
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(bypassed, mode: .smartManaged))

            // terminalSandboxEnabled == false: destructive/externalPush still require approval even in auto mode.
            if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
                sandboxed,
                mode: .smartManaged,
                nativeSettings: noSandboxAuto
            ) {
                XCTAssertEqual(risk, entry.expectedRisk, "cmd=\(entry.preview)")
            } else {
                XCTFail("Expected no-sandbox auto mode to still require approval for \(entry.preview)")
            }
            XCTAssertTrue(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(
                    sandboxed,
                    mode: .smartManaged,
                    nativeSettings: noSandboxAuto
                ),
                "cmd=\(entry.preview)"
            )
        }

        // Normal command when terminalSandboxEnabled == false: auto passes in smartManaged/notifyOnly, default asks.
        let normalCmd = ToolCallContext(
            toolName: "run_command",
            commandPreview: "swift test",
            bypassSandbox: false,
            workspacePaths: [workspace],
            cwd: workspace
        )
        XCTAssertEqual(
            ToolApprovalEvaluator.evaluate(normalCmd, mode: .smartManaged, nativeSettings: noSandboxAuto),
            .passThrough
        )
        XCTAssertFalse(
            ToolApprovalEvaluator.mayRequireTerminalConfirmation(normalCmd, mode: .smartManaged, nativeSettings: noSandboxAuto)
        )
        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
            normalCmd,
            mode: .strict,
            nativeSettings: noSandboxAuto
        ) {
            XCTAssertEqual(risk, .shellCommand)
        } else {
            XCTFail("Expected strict mode to override no-sandbox auto mode")
        }
        XCTAssertTrue(
            ToolApprovalEvaluator.mayRequireTerminalConfirmation(normalCmd, mode: .strict, nativeSettings: noSandboxAuto)
        )
        if case .requireApproval(let risk, _) = ToolApprovalEvaluator.evaluate(
            normalCmd,
            mode: .smartManaged,
            nativeSettings: noSandboxDefault
        ) {
            XCTAssertEqual(risk, .shellCommand)
        } else {
            XCTFail("Expected no-sandbox default mode to require approval for normal command")
        }
        XCTAssertTrue(
            ToolApprovalEvaluator.mayRequireTerminalConfirmation(normalCmd, mode: .smartManaged, nativeSettings: noSandboxDefault)
        )
    }
}
