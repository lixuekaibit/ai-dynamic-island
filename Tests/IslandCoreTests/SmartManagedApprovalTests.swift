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

        // Before 1.5s threshold: no stall notice
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(1.0)).isEmpty)

        // After 1.5s threshold: persistent stall notice generated and presented
        let generated = state.detectStalledTools(now: fixedDate.addingTimeInterval(1.6))
        XCTAssertEqual(generated.count, 1)
        XCTAssertEqual(generated[0].id, "terminal-wait:tc-read-1")
        XCTAssertEqual(generated[0].badgeText, "终端待确认")
        XCTAssertTrue(generated[0].persistUntilDismissed)
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, "terminal-wait:tc-read-1")
            XCTAssertTrue(active.persistUntilDismissed)
        } else {
            XCTFail("Expected terminal-wait extension alert to be presented")
        }

        // PostToolUse (.finished) clears in-flight record and auto-dismisses notice
        var finishedRead = readEvent
        finishedRead.phase = .finished
        finishedRead.timestamp = fixedDate.addingTimeInterval(4.0)
        state.handleToolActivity(finishedRead)
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Command tool WITH a newly spawned child process must NOT false-alert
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
            recordHasNewChildProcess: { $0.toolCallID == "tc-build-1" }
        )
        XCTAssertTrue(whileRunning.isEmpty)
        XCTAssertEqual(state.inFlightTools["tc-build-1"]?.observedChildProcess, true)

        // Command tool with ONLY baseline MCP child DOES alert at 1.5s, and auto-dismisses once a new child spawns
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
        let cmdStalled = state.detectStalledTools(
            now: fixedDate.addingTimeInterval(1.6),
            recordHasNewChildProcess: { _ in false }
        )
        XCTAssertEqual(cmdStalled.map(\.id), ["terminal-wait:tc-cmd-prompt"])
        if case .extensionAlert(let active) = state.presentationMode {
            XCTAssertEqual(active.id, "terminal-wait:tc-cmd-prompt")
        } else {
            XCTFail("Expected stalled command alert to be visible")
        }

        // User approves in terminal -> new zsh child process spawns -> alert auto-dismisses immediately
        _ = state.detectStalledTools(
            now: fixedDate.addingTimeInterval(3.0),
            recordHasNewChildProcess: { $0.toolCallID == "tc-cmd-prompt" }
        )
        XCTAssertEqual(state.inFlightTools["tc-cmd-prompt"]?.observedChildProcess, true)
        XCTAssertFalse(state.extensionNotices.contains(where: { $0.id == "terminal-wait:tc-cmd-prompt" }))
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Stop cleans up remaining in-flight tools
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
            toolName: "run_command",
            preview: "git commit -m persist",
            agentPID: 61054,
            phase: .started,
            isCommandTool: true,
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

        // Unblocked when new child spawns -> collapses immediately
        _ = store.detectStalledTools(
            now: fixedDate.addingTimeInterval(3.0),
            recordHasNewChildProcess: { $0.toolCallID == "tc-persist-1" }
        )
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

            // Command tools: sandboxed normal passes in notifyOnly/smartManaged, strict requires confirmation.
            XCTAssertEqual(
                ToolApprovalEvaluator.mayRequireTerminalConfirmation(sandboxedCommand, mode: mode),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(bypassCommand, mode: mode), "mode=\(mode)")
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(destructiveCommand, mode: mode), "mode=\(mode)")
            XCTAssertTrue(ToolApprovalEvaluator.mayRequireTerminalConfirmation(pushCommand, mode: mode), "mode=\(mode)")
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

        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertFalse(state.hasInFlightCommandTool)
        XCTAssertTrue(state.detectStalledTools(now: fixedDate.addingTimeInterval(6.0)).isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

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

        // 4. ask_question and approval-eligible tools produce persistent alerts at 1.5s and auto-dismiss on finish.
        let cases: [(id: String, toolName: String, preview: String, isCommandTool: Bool)] = [
            ("tc-ask-1", "ask_question", "Confirm deployment?", false),
            ("tc-out-read-1", "read_file", "/Users/dev/.gemini/config/hooks.json", false),
            ("tc-mcp-1", "call_mcp_tool", "google-drive/search", false),
            ("tc-bypass-1", "run_command", "git status", true)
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

            // After 1.5s threshold: persistent terminal-wait notice is created and shown.
            let generated = state.detectStalledTools(
                now: start.addingTimeInterval(1.6),
                recordHasNewChildProcess: { _ in false }
            )
            let expectedNoticeID = "terminal-wait:\(item.id)"
            XCTAssertEqual(generated.map(\.id), [expectedNoticeID])
            XCTAssertEqual(generated.first?.badgeText, "终端待确认")
            XCTAssertEqual(generated.first?.persistUntilDismissed, true)
            if case .extensionAlert(let active) = state.presentationMode {
                XCTAssertEqual(active.id, expectedNoticeID)
            } else {
                XCTFail("Expected alert \(expectedNoticeID) to be presented")
            }

            // Finish clears record, dismisses alert, and collapses island.
            var finished = started
            finished.phase = .finished
            finished.timestamp = start.addingTimeInterval(3.0)
            state.handleToolActivity(finished)
            XCTAssertNil(state.inFlightTools[item.id])
            XCTAssertFalse(state.extensionNotices.contains(where: { $0.id == expectedNoticeID }))
            XCTAssertEqual(state.presentationMode, .collapsed)
        }
    }
}
