import Foundation
import IslandCore
import XCTest
@testable import IslandIPC

final class AgyHookTranslatorTests: XCTestCase {
    func testDecodeAllSixEventsAndStatusMapping() throws {
        let expectations: [(AgyHookEvent, String, AgentRunStatus)] = [
            (
                .SessionStart,
                #"{"conversationId":"c-1","workspacePaths":["/repo/app"],"modelName":"gemini-2.5","hookEventName":"SessionStart"}"#,
                .active
            ),
            (
                .PreInvocation,
                #"{"conversationId":"c-1","lastUserInput":"Run unit tests","invocationNum":2,"hookEventName":"PreInvocation"}"#,
                .thinking
            ),
            (
                .PreToolUse,
                #"{"conversationId":"c-1","cwd":"/repo/app","toolCall":{"id":"tc-9","name":"run_command","args":{"CommandLine":"swift test","WaitMsBeforeAsync":5000,"BypassSandbox":false,"Extra":{"nested":[1,true,null]}}},"stepIdx":4,"hookEventName":"PreToolUse"}"#,
                .running
            ),
            (
                .PostToolUse,
                #"{"conversationId":"c-1","toolCall":{"id":"tc-9","name":"run_command"},"stepIdx":4,"error":"","hookEventName":"PostToolUse"}"#,
                .running
            ),
            (
                .PostInvocation,
                #"{"conversationId":"c-1","invocationNum":2,"hookEventName":"PostInvocation"}"#,
                .running
            ),
            (
                .Stop,
                #"{"conversationId":"c-1","terminationReason":"completed","fullyIdle":true,"hookEventName":"Stop"}"#,
                .completed
            )
        ]

        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)
        for (event, json, expectedStatus) in expectations {
            let input = try AgyHookTranslator.decodeInput(from: Data(json.utf8))
            XCTAssertEqual(input.conversationId, "c-1")
            XCTAssertEqual(input.hookEventName, event.rawValue)

            let agent = AgyHookTranslator.makeAgentInstance(from: input, event: event, now: fixedDate)
            XCTAssertEqual(agent.id, "agy:c-1")
            XCTAssertEqual(agent.name, "agy CLI")
            XCTAssertEqual(agent.company, .google)
            XCTAssertEqual(agent.source, .agyCLI)
            XCTAssertEqual(agent.isDeepIntegrated, true)
            XCTAssertEqual(agent.quickActionLabel, "聚焦终端")
            XCTAssertEqual(agent.status, expectedStatus)
            XCTAssertEqual(agent.lastUpdated, fixedDate)
        }
    }

    func testExtractCommandPreviewPriorityAndFallback() {
        let cmdLine = AgyToolCall(
            name: "run_command",
            args: [
                "CommandLine": .string("git status"),
                "Path": .string("/ignored/path")
            ]
        )
        XCTAssertEqual(AgyHookTranslator.extractCommandPreview(toolCall: cmdLine), "git status")

        let lowerCommand = AgyToolCall(
            name: "shell",
            args: ["command": .string("ls -la")]
        )
        XCTAssertEqual(AgyHookTranslator.extractCommandPreview(toolCall: lowerCommand), "ls -la")

        let pathTool = AgyToolCall(
            name: "read_file",
            args: ["Path": .string("/repo/Package.swift")]
        )
        XCTAssertEqual(AgyHookTranslator.extractCommandPreview(toolCall: pathTool), "/repo/Package.swift")

        let targetFile = AgyToolCall(
            name: "write_to_file",
            args: ["TargetFile": .string("/repo/README.md")]
        )
        XCTAssertEqual(AgyHookTranslator.extractCommandPreview(toolCall: targetFile), "/repo/README.md")

        let fallbackJSON = AgyToolCall(
            name: "custom_tool",
            args: [
                "count": .number(3),
                "enabled": .bool(true),
                "items": .array([.string("a"), .null]),
                "meta": .object(["k": .string("v")])
            ]
        )
        XCTAssertEqual(
            AgyHookTranslator.extractCommandPreview(toolCall: fallbackJSON),
            #"{"count":3,"enabled":true,"items":["a",null],"meta":{"k":"v"}}"#
        )
    }

    func testMakeApprovalRequestAndRiskClassification() throws {
        let destructiveJSON = #"{"conversationId":"conv-x","cwd":"/repo","lastUserInput":"Clean up","toolCall":{"id":"tc-1","name":"run_command","args":{"CommandLine":"rm -rf /tmp/demo"}}}"#
        let destructiveInput = try AgyHookTranslator.decodeInput(from: Data(destructiveJSON.utf8))
        let destructiveRequest = AgyHookTranslator.makeApprovalRequest(from: destructiveInput, timeoutSeconds: 90)
        XCTAssertNotNil(destructiveRequest)
        XCTAssertEqual(destructiveRequest?.id, "tc-1")
        XCTAssertEqual(destructiveRequest?.agentID, "agy:conv-x")
        XCTAssertEqual(destructiveRequest?.conversationID, "conv-x")
        XCTAssertEqual(destructiveRequest?.toolName, "run_command")
        XCTAssertEqual(destructiveRequest?.commandPreview, "rm -rf /tmp/demo")
        XCTAssertEqual(destructiveRequest?.workingDirectory, "/repo")
        XCTAssertEqual(destructiveRequest?.riskLevel, .destructive)
        XCTAssertEqual(destructiveRequest?.timeoutSeconds, 90)

        let writeJSON = #"{"conversationId":"conv-y","toolCall":{"id":"tc-2","name":"edit_file","args":{"Path":"/repo/File.swift"}}}"#
        let writeInput = try AgyHookTranslator.decodeInput(from: Data(writeJSON.utf8))
        let writeRequest = AgyHookTranslator.makeApprovalRequest(from: writeInput)
        XCTAssertEqual(writeRequest?.riskLevel, .fileWrite)
        XCTAssertEqual(writeRequest?.timeoutSeconds, 115)

        let missingToolInput = AgyHookInput(conversationId: "conv-z")
        XCTAssertNil(AgyHookTranslator.makeApprovalRequest(from: missingToolInput))
    }

    func testEncodePreToolUseOutputStrictProtoJSON() throws {
        let denyData = try AgyHookTranslator.encodePreToolUseOutput(
            for: ApprovalResponse(requestID: "r1", decision: .deny, reason: "Unsafe command")
        )
        let denyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: denyData) as? [String: Any])
        XCTAssertEqual(Set(denyObject.keys), Set(["decision", "reason"]))
        XCTAssertEqual(denyObject["decision"] as? String, "deny")
        XCTAssertEqual(denyObject["reason"] as? String, "Unsafe command")

        let allowOnceData = try AgyHookTranslator.encodePreToolUseOutput(
            for: ApprovalResponse(
                requestID: "r2",
                decision: .allowOnce,
                reason: "ignored for allow",
                permissionOverrides: ["command(ls)"]
            )
        )
        let allowOnceObject = try XCTUnwrap(JSONSerialization.jsonObject(with: allowOnceData) as? [String: Any])
        XCTAssertEqual(Set(allowOnceObject.keys), Set(["decision", "permissionOverrides"]))
        XCTAssertEqual(allowOnceObject["decision"] as? String, "allow")
        XCTAssertEqual(allowOnceObject["permissionOverrides"] as? [String], ["command(ls)"])

        let allowOnceNoOverridesData = try AgyHookTranslator.encodePreToolUseOutput(
            for: ApprovalResponse(
                requestID: "r2b",
                decision: .allowOnce,
                reason: "ignored for allow",
                permissionOverrides: []
            )
        )
        let allowOnceNoOverridesObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: allowOnceNoOverridesData) as? [String: Any]
        )
        XCTAssertEqual(Set(allowOnceNoOverridesObject.keys), Set(["decision"]))
        XCTAssertEqual(allowOnceNoOverridesObject["decision"] as? String, "allow")

        let allowSimilarData = try AgyHookTranslator.encodePreToolUseOutput(
            for: ApprovalResponse(
                requestID: "r3",
                decision: .allowSimilar,
                permissionOverrides: ["command(git status)"]
            )
        )
        let allowSimilarObject = try XCTUnwrap(JSONSerialization.jsonObject(with: allowSimilarData) as? [String: Any])
        XCTAssertEqual(Set(allowSimilarObject.keys), Set(["decision", "permissionOverrides"]))
        XCTAssertEqual(allowSimilarObject["decision"] as? String, "allow")
        XCTAssertEqual(allowSimilarObject["permissionOverrides"] as? [String], ["command(git status)"])

        let allowSimilarEmptyData = try AgyHookTranslator.encodePreToolUseOutput(
            for: ApprovalResponse(
                requestID: "r4",
                decision: .allowSimilar,
                permissionOverrides: ["   ", ""]
            )
        )
        let allowSimilarEmptyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: allowSimilarEmptyData) as? [String: Any]
        )
        XCTAssertEqual(Set(allowSimilarEmptyObject.keys), Set(["decision"]))
        XCTAssertEqual(allowSimilarEmptyObject["decision"] as? String, "allow")

        XCTAssertEqual(String(data: AgyHookTranslator.encodePassThroughOutput(), encoding: .utf8), "{}\n")
    }

    func testStopStatusAndCompletionNoticeVariants() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        let longTask = "  Implement   working\n\tagent completion alert   with   lots   of   extra   spacing   and   details   exceeding   eighty   characters  "
        let successInput = AgyHookInput(
            conversationId: "conv-ok",
            workspacePaths: ["/Users/dev/fallback-ws"],
            lastUserInput: longTask,
            hookEventName: "Stop",
            cwd: "/Users/dev/ai-dynamic-island",
            error: "   ",
            terminationReason: "NO_TOOL_CALL"
        )
        let successAgent = AgyHookTranslator.makeAgentInstance(from: successInput, event: .Stop, now: fixedDate)
        XCTAssertEqual(successAgent.status, .completed)

        let successNotice = AgyHookTranslator.makeCompletionNotice(from: successInput, now: fixedDate)
        XCTAssertEqual(successNotice?.id, "completion:agy:conv-ok")
        XCTAssertEqual(successNotice?.source, "agy CLI")
        XCTAssertEqual(successNotice?.title, "agy CLI 已完成任务")
        XCTAssertEqual(successNotice?.badgeText, "任务完成")
        XCTAssertEqual(successNotice?.company, .google)
        XCTAssertEqual(successNotice?.priority, .high)
        XCTAssertEqual(successNotice?.style, .completion)
        XCTAssertEqual(successNotice?.autoExpand, true)
        XCTAssertEqual(successNotice?.createdAt, fixedDate)
        XCTAssertEqual(successNotice?.actionLabel, "聚焦终端")
        XCTAssertEqual(successNotice?.actionPayload, "focus-agent:agy:conv-ok")
        XCTAssertTrue(successNotice?.body.hasPrefix("ai-dynamic-island · Implement working agent completion alert") == true)
        XCTAssertTrue(successNotice?.body.hasSuffix("...") == true)
        XCTAssertFalse(successNotice?.body.contains("\n") == true)

        let workspaceFallbackInput = AgyHookInput(
            workspacePaths: ["/Users/dev/my-project"],
            terminationReason: "NO_TOOL_CALL"
        )
        let workspaceNotice = AgyHookTranslator.makeCompletionNotice(from: workspaceFallbackInput, now: fixedDate)
        XCTAssertEqual(workspaceNotice?.id, "completion:agy:default")
        XCTAssertEqual(workspaceNotice?.body, "my-project 已完成本轮任务")

        let emptyInput = AgyHookInput(terminationReason: "NO_TOOL_CALL")
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: emptyInput, now: fixedDate)?.body, "已完成本轮任务")

        let errorReasonInput = AgyHookInput(
            conversationId: "conv-err",
            cwd: "/Users/dev/ai-dynamic-island",
            error: "swift build\nfailed",
            terminationReason: "ERROR"
        )
        let errorAgent = AgyHookTranslator.makeAgentInstance(from: errorReasonInput, event: .Stop, now: fixedDate)
        XCTAssertEqual(errorAgent.status, .error)

        let errorNotice = AgyHookTranslator.makeCompletionNotice(from: errorReasonInput, now: fixedDate)
        XCTAssertEqual(errorNotice?.id, "completion:agy:conv-err")
        XCTAssertEqual(errorNotice?.title, "agy CLI 执行异常")
        XCTAssertEqual(errorNotice?.badgeText, "执行异常")
        XCTAssertEqual(errorNotice?.priority, .urgent)
        XCTAssertEqual(errorNotice?.style, .error)
        XCTAssertEqual(errorNotice?.body, "ai-dynamic-island · swift build failed")

        let errorMessageOnlyInput = AgyHookInput(
            conversationId: "conv-err-2",
            error: "Socket error",
            terminationReason: "NO_TOOL_CALL"
        )
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: errorMessageOnlyInput, event: .Stop).status, .error)
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: errorMessageOnlyInput)?.style, .error)

        let canceledInput = AgyHookInput(
            conversationId: "conv-cancel",
            lastUserInput: "Never mind",
            terminationReason: "USER_CANCELED"
        )
        let canceledAgent = AgyHookTranslator.makeAgentInstance(from: canceledInput, event: .Stop, now: fixedDate)
        XCTAssertEqual(canceledAgent.status, .idle)
        XCTAssertEqual(canceledAgent.subtitle, "已中断")
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: canceledInput, now: fixedDate))
        let canceledLowerInput = AgyHookInput(terminationReason: "  user_canceled ")
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: canceledLowerInput, event: .Stop, now: fixedDate).status, .idle)
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: canceledLowerInput, now: fixedDate))

        let nonIdleStopInput = AgyHookInput(
            conversationId: "conv-mid-turn",
            lastUserInput: "Working",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: false
        )
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: nonIdleStopInput, now: fixedDate))

        let nonIdleErrorStopInput = AgyHookInput(
            conversationId: "conv-mid-err",
            error: "Fatal error",
            terminationReason: "error",
            fullyIdle: false
        )
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: nonIdleErrorStopInput, now: fixedDate)?.style, .error)
    }

    func testRequiresInteractiveApprovalAndPreToolUseStatus() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        let safeCommand = AgyHookInput(
            conversationId: "c-safe",
            toolCall: AgyToolCall(
                id: "t1",
                name: "run_command",
                args: ["CommandLine": .string("swift test"), "BypassSandbox": .bool(false)]
            )
        )
        XCTAssertFalse(AgyHookTranslator.requiresInteractiveApproval(input: safeCommand))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: safeCommand, event: .PreToolUse, now: fixedDate).status, .running)

        let writeFile = AgyHookInput(
            conversationId: "c-write",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t2", name: "write_file", args: ["Path": .string("/repo/a.swift")])
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: writeFile))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: writeFile, event: .PreToolUse, now: fixedDate).status, .waitingApproval)

        let editFile = AgyHookInput(
            conversationId: "c-edit",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t3", name: "edit_file", args: ["Path": .string("/repo/a.swift")])
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: editFile))

        let insideReadFile = AgyHookInput(
            conversationId: "c-read-in",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t4", name: "read_file", args: ["Path": .string("/repo/a.swift")])
        )
        XCTAssertFalse(AgyHookTranslator.requiresInteractiveApproval(input: insideReadFile))

        let outsideReadFile = AgyHookInput(
            conversationId: "c-read-out",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t4-out", name: "read_file", args: ["Path": .string("/Users/dev/.gemini/config/hooks.json")])
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: outsideReadFile))
        let outsideReq = AgyHookTranslator.makeApprovalRequest(from: outsideReadFile)
        XCTAssertEqual(outsideReq?.riskLevel, .fileAccess)

        let mcpInput = AgyHookInput(
            conversationId: "c-mcp",
            workspacePaths: ["/repo"],
            toolCall: AgyToolCall(
                id: "t-mcp",
                name: "call_mcp_tool",
                args: ["ServerName": .string("google-drive"), "ToolName": .string("search")]
            )
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: mcpInput))
        XCTAssertEqual(AgyHookTranslator.extractCommandPreview(toolCall: mcpInput.toolCall), "google-drive/search")

        let activityEvent = AgyHookTranslator.makeToolActivityEvent(from: outsideReadFile, phase: .started, now: fixedDate)
        XCTAssertEqual(activityEvent?.toolCallID, "t4-out")
        XCTAssertEqual(activityEvent?.phase, .started)
        XCTAssertEqual(activityEvent?.isCommandTool, false)
        XCTAssertEqual(activityEvent?.preview, "/Users/dev/.gemini/config/hooks.json")

        let bypassSandbox = AgyHookInput(
            conversationId: "c-bypass",
            toolCall: AgyToolCall(
                id: "t5",
                name: "run_command",
                args: ["CommandLine": .string("swift test"), "BypassSandbox": .bool(true)]
            )
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: bypassSandbox))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: bypassSandbox, event: .PreToolUse, now: fixedDate).status, .waitingApproval)

        let gitPush = AgyHookInput(
            conversationId: "c-push",
            toolCall: AgyToolCall(id: "t6", name: "run_command", args: ["CommandLine": .string("git push origin main")])
        )
        XCTAssertFalse(AgyHookTranslator.requiresInteractiveApproval(input: gitPush))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: gitPush, event: .PreToolUse, now: fixedDate).status, .running)

        let gitPushBypass = AgyHookInput(
            conversationId: "c-push-bypass",
            toolCall: AgyToolCall(
                id: "t6-bypass",
                name: "run_command",
                args: ["CommandLine": .string("git push origin main"), "BypassSandbox": .bool(true)]
            )
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: gitPushBypass))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: gitPushBypass, event: .PreToolUse, now: fixedDate).status, .waitingApproval)

        let rmRf = AgyHookInput(
            conversationId: "c-rm",
            toolCall: AgyToolCall(id: "t7", name: "run_command", args: ["CommandLine": .string("rm -rf /tmp/build")])
        )
        XCTAssertFalse(AgyHookTranslator.requiresInteractiveApproval(input: rmRf))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: rmRf, event: .PreToolUse, now: fixedDate).status, .running)

        let rmRfBypass = AgyHookInput(
            conversationId: "c-rm-bypass",
            toolCall: AgyToolCall(
                id: "t7-bypass",
                name: "run_command",
                args: ["CommandLine": .string("rm -rf /tmp/build"), "BypassSandbox": .bool(true)]
            )
        )
        XCTAssertTrue(AgyHookTranslator.requiresInteractiveApproval(input: rmRfBypass))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: rmRfBypass, event: .PreToolUse, now: fixedDate).status, .waitingApproval)

        let emptyTool = AgyHookInput(conversationId: "c-empty")
        XCTAssertFalse(AgyHookTranslator.requiresInteractiveApproval(input: emptyTool))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: emptyTool, event: .PreToolUse, now: fixedDate).status, .running)
    }

    func testUserCanceledDetectionAcrossEventsAndErrors() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        let reasons = ["USER_CANCELED", "USER_CANCELLED", "CANCELED", "CANCELLED", "INTERRUPTED", "SIGINT", " user_cancelled "]
        for reason in reasons {
            let input = AgyHookInput(
                conversationId: "conv-reason",
                terminationReason: reason
            )
            XCTAssertTrue(AgyHookTranslator.isUserCanceled(input), "Expected canceled for reason \(reason)")
            let agent = AgyHookTranslator.makeAgentInstance(from: input, event: .Stop, now: fixedDate)
            XCTAssertEqual(agent.status, .idle)
            XCTAssertEqual(agent.subtitle, "已中断")
            XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: input, now: fixedDate))
        }

        let errors = [
            "user_canceled",
            "user_cancelled",
            "User canceled the operation",
            "user cancelled",
            "rpc error: context canceled",
            "context.canceled",
            "canceled by user",
            "cancelled by user",
            "interrupted by user",
            "Operation was canceled",
            "operation was cancelled",
            "process exited with SIGINT"
        ]
        for error in errors {
            let input = AgyHookInput(
                conversationId: "conv-err-cancel",
                error: error,
                terminationReason: "ERROR"
            )
            XCTAssertTrue(AgyHookTranslator.isUserCanceled(input), "Expected canceled for error \(error)")
            let stopAgent = AgyHookTranslator.makeAgentInstance(from: input, event: .Stop, now: fixedDate)
            XCTAssertEqual(stopAgent.status, .idle)
            XCTAssertEqual(stopAgent.subtitle, "已中断")
            XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: input, now: fixedDate))
        }

        let postToolCanceled = AgyHookInput(
            conversationId: "conv-post-tool",
            toolCall: AgyToolCall(id: "tc-1", name: "run_command"),
            error: "context canceled"
        )
        let postToolAgent = AgyHookTranslator.makeAgentInstance(from: postToolCanceled, event: .PostToolUse, now: fixedDate)
        XCTAssertEqual(postToolAgent.status, .idle)
        XCTAssertEqual(postToolAgent.subtitle, "已中断")

        let postInvocationCanceled = AgyHookInput(
            conversationId: "conv-post-inv",
            error: "context canceled",
            invocationNum: 3
        )
        let postInvocationAgent = AgyHookTranslator.makeAgentInstance(from: postInvocationCanceled, event: .PostInvocation, now: fixedDate)
        XCTAssertEqual(postInvocationAgent.status, .idle)
        XCTAssertEqual(postInvocationAgent.subtitle, "已中断")

        let normalError = AgyHookInput(
            conversationId: "conv-normal-err",
            error: "Build failed with exit code 1",
            terminationReason: "ERROR"
        )
        XCTAssertFalse(AgyHookTranslator.isUserCanceled(normalError))
        XCTAssertEqual(AgyHookTranslator.makeAgentInstance(from: normalError, event: .Stop, now: fixedDate).status, .error)
        XCTAssertNotNil(AgyHookTranslator.makeCompletionNotice(from: normalError, now: fixedDate))
    }

    func testMakeAgentInstancePreservesTerminalInfo() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)
        let terminalInfo = TerminalSessionInfo(
            terminalApp: "Ghostty",
            terminalID: "surface-123",
            multiplexer: "Zellij",
            multiplexerSession: "work",
            tabName: "main",
            paneID: "7",
            paneTitle: "Pane 7",
            tty: "ttys004",
            isSplitPane: true
        )
        let input = AgyHookInput(
            conversationId: "conv-term",
            workspacePaths: ["/repo/app"]
        )
        let agent = AgyHookTranslator.makeAgentInstance(
            from: input,
            event: .SessionStart,
            agentPID: 4242,
            terminalInfo: terminalInfo,
            now: fixedDate
        )
        XCTAssertEqual(agent.processIdentifier, 4242)
        XCTAssertEqual(agent.terminalInfo, terminalInfo)
    }

    func testMakeSessionRuntimeInfo() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        let fullInput = AgyHookInput(
            conversationId: "conv-rt",
            transcriptPath: "  /Users/dev/.agy/transcript.jsonl  "
        )
        let fullEnv = [
            "ANTIGRAVITY_LS_ADDRESS": "127.0.0.1:54321",
            "ANTIGRAVITY_CSRF_TOKEN": "secret-token"
        ]
        let fullInfo = AgyHookTranslator.makeSessionRuntimeInfo(
            from: fullInput,
            environment: fullEnv,
            agentPID: 9001,
            now: fixedDate
        )
        XCTAssertEqual(
            fullInfo,
            AgentSessionRuntimeInfo(
                agentID: "agy:conv-rt",
                conversationID: "conv-rt",
                transcriptPath: "/Users/dev/.agy/transcript.jsonl",
                lsAddress: "127.0.0.1:54321",
                csrfToken: "secret-token",
                agentPID: 9001,
                observedAt: fixedDate
            )
        )

        let emptyInput = AgyHookInput(conversationId: "conv-empty", transcriptPath: "   ")
        XCTAssertNil(
            AgyHookTranslator.makeSessionRuntimeInfo(
                from: emptyInput,
                environment: ["ANTIGRAVITY_CSRF_TOKEN": "orphan-token"],
                agentPID: nil,
                now: fixedDate
            )
        )

        let pidOnly = AgyHookTranslator.makeSessionRuntimeInfo(
            from: AgyHookInput(),
            environment: [:],
            agentPID: 1234,
            now: fixedDate
        )
        XCTAssertEqual(pidOnly?.agentID, "agy:default")
        XCTAssertEqual(pidOnly?.conversationID, "default")
        XCTAssertEqual(pidOnly?.agentPID, 1234)
        XCTAssertNil(pidOnly?.transcriptPath)
        XCTAssertNil(pidOnly?.lsAddress)
        XCTAssertNil(pidOnly?.csrfToken)

        let lsOnly = AgyHookTranslator.makeSessionRuntimeInfo(
            from: AgyHookInput(conversationId: "conv-ls"),
            environment: ["ANTIGRAVITY_LS_ADDRESS": "localhost:9999"],
            agentPID: nil,
            now: fixedDate
        )
        XCTAssertEqual(lsOnly?.lsAddress, "localhost:9999")
        XCTAssertNil(lsOnly?.agentPID)
    }

    func testMayRequireTerminalConfirmationForApprovalFiltering() {
        let searchWeb = AgyHookInput(
            conversationId: "c-search",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-search", name: "search_web", args: ["query": .string("swift")])
        )
        XCTAssertFalse(AgyHookTranslator.mayRequireTerminalConfirmation(input: searchWeb))

        let askQuestion = AgyHookInput(
            conversationId: "c-ask",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-ask", name: "ask_question", args: ["question": .string("Continue?")])
        )
        XCTAssertTrue(AgyHookTranslator.mayRequireTerminalConfirmation(input: askQuestion))

        let insideRead = AgyHookInput(
            conversationId: "c-read-in",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-read-in", name: "read_file", args: ["Path": .string("/repo/Package.swift")])
        )
        XCTAssertFalse(AgyHookTranslator.mayRequireTerminalConfirmation(input: insideRead))

        let outsideRead = AgyHookInput(
            conversationId: "c-read-out",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-read-out",
                name: "read_file",
                args: ["Path": .string("/Users/dev/.gemini/config/hooks.json")]
            )
        )
        XCTAssertTrue(AgyHookTranslator.mayRequireTerminalConfirmation(input: outsideRead))

        let sandboxedCommand = AgyHookInput(
            conversationId: "c-cmd-safe",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-cmd-safe",
                name: "run_command",
                args: ["CommandLine": .string("swift test"), "BypassSandbox": .bool(false)]
            )
        )
        XCTAssertFalse(AgyHookTranslator.mayRequireTerminalConfirmation(input: sandboxedCommand))

        let bypassCommand = AgyHookInput(
            conversationId: "c-cmd-bypass",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-cmd-bypass",
                name: "run_command",
                args: ["CommandLine": .string("swift test"), "BypassSandbox": .bool(true)]
            )
        )
        XCTAssertTrue(AgyHookTranslator.mayRequireTerminalConfirmation(input: bypassCommand))

        let mcpInput = AgyHookInput(
            conversationId: "c-mcp",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-mcp",
                name: "call_mcp_tool",
                args: ["ServerName": .string("google-drive"), "ToolName": .string("search")]
            )
        )
        XCTAssertTrue(AgyHookTranslator.mayRequireTerminalConfirmation(input: mcpInput))
        let allowMCP = AgyPermissionSettings(allow: ["mcp(google-drive/*)"])
        XCTAssertFalse(AgyHookTranslator.mayRequireTerminalConfirmation(input: mcpInput, nativeSettings: allowMCP))

        let emptyTool = AgyHookInput(conversationId: "c-empty")
        XCTAssertFalse(AgyHookTranslator.mayRequireTerminalConfirmation(input: emptyTool))
    }

    func testMakeToolActivityEventForwardsMayRequireApproval() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)
        let input = AgyHookInput(
            conversationId: "conv-fwd",
            cwd: "/repo",
            toolCall: AgyToolCall(id: "tc-fwd", name: "read_file", args: ["Path": .string("/repo/README.md")])
        )

        let defaultEvent = AgyHookTranslator.makeToolActivityEvent(from: input, phase: .started, now: fixedDate)
        XCTAssertEqual(defaultEvent?.mayRequireApproval, true)

        let falseEvent = AgyHookTranslator.makeToolActivityEvent(
            from: input,
            phase: .started,
            mayRequireApproval: false,
            now: fixedDate
        )
        XCTAssertEqual(falseEvent?.mayRequireApproval, false)

        let trueEvent = AgyHookTranslator.makeToolActivityEvent(
            from: input,
            phase: .started,
            mayRequireApproval: true,
            now: fixedDate
        )
        XCTAssertEqual(trueEvent?.mayRequireApproval, true)
    }

    func testResolveParentConversationIDAndHierarchyFields() {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        XCTAssertEqual(
            AgyHookTranslator.resolveParentConversationID(
                conversationID: "child-1",
                environment: [
                    "ANTIGRAVITY_ROOT_CONVERSATION_ID": "root-1",
                    "ANTIGRAVITY_PARENT_CONVERSATION_ID": "parent-1"
                ]
            ),
            "root-1"
        )
        XCTAssertEqual(
            AgyHookTranslator.resolveParentConversationID(
                conversationID: "child-1",
                environment: [
                    "ANTIGRAVITY_ROOT_CONVERSATION_ID": "child-1",
                    "ANTIGRAVITY_PARENT_CONVERSATION_ID": "parent-1"
                ]
            ),
            "parent-1"
        )
        XCTAssertNil(
            AgyHookTranslator.resolveParentConversationID(
                conversationID: "child-1",
                environment: [
                    "ANTIGRAVITY_ROOT_CONVERSATION_ID": "child-1",
                    "ANTIGRAVITY_PARENT_CONVERSATION_ID": "child-1"
                ]
            )
        )
        XCTAssertNil(
            AgyHookTranslator.resolveParentConversationID(
                conversationID: "child-1",
                environment: [:]
            )
        )

        let childInput = AgyHookInput(
            conversationId: "sub-42",
            workspacePaths: ["/repo/app"],
            lastUserInput: "  Run   the   verification   suite\nand report back  "
        )
        let subagent = AgyHookTranslator.makeAgentInstance(
            from: childInput,
            event: .PreInvocation,
            agentPID: 777,
            parentConversationID: "root-99",
            isAgentViewSession: true,
            now: fixedDate
        )
        XCTAssertEqual(subagent.conversationID, "sub-42")
        XCTAssertEqual(subagent.parentConversationID, "root-99")
        XCTAssertEqual(subagent.conversationTitle, "Run the verification suite and report back")
        XCTAssertTrue(subagent.isAgentViewSession)
        XCTAssertTrue(subagent.isSubagent)

        let selfParentAgent = AgyHookTranslator.makeAgentInstance(
            from: childInput,
            event: .PreInvocation,
            parentConversationID: "sub-42",
            isAgentViewSession: false,
            now: fixedDate
        )
        XCTAssertEqual(selfParentAgent.conversationID, "sub-42")
        XCTAssertNil(selfParentAgent.parentConversationID)
        XCTAssertFalse(selfParentAgent.isAgentViewSession)
        XCTAssertFalse(selfParentAgent.isSubagent)

        let completionInput = AgyHookInput(
            conversationId: "sub-42",
            lastUserInput: "Finish sub task",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true
        )
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: completionInput, isSubagent: true, now: fixedDate))
        XCTAssertNotNil(AgyHookTranslator.makeCompletionNotice(from: completionInput, isSubagent: false, now: fixedDate))

        let errorInput = AgyHookInput(
            conversationId: "sub-42",
            error: "Boom",
            terminationReason: "ERROR",
            fullyIdle: true
        )
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: errorInput, isSubagent: true, now: fixedDate))
    }

    func testEvaluatePreToolUseAndConfirmationAllowlistEndToEnd() {
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        // 1. Whitelisted BypassSandbox command is silent across all modes.
        let whitelistedBypass = AgyHookInput(
            conversationId: "c-allow-bypass",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-ab",
                name: "run_command",
                args: ["CommandLine": .string("swift test --filter Core"), "BypassSandbox": .bool(true)]
            )
        )
        let allowSwiftTest = AgyPermissionSettings(allow: ["command(swift test)"])
        for mode in allModes {
            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(input: whitelistedBypass, mode: mode, nativeSettings: allowSwiftTest),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: whitelistedBypass,
                    mode: mode,
                    nativeSettings: allowSwiftTest
                ),
                "mode=\(mode)"
            )
        }

        // 2. Compound command: fully whitelisted -> silent; partially whitelisted -> alerts.
        let compoundCommand = AgyHookInput(
            conversationId: "c-compound",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-cmp",
                name: "run_command",
                args: ["CommandLine": .string("git status && git push origin feat"), "BypassSandbox": .bool(true)]
            )
        )
        let allowBoth = AgyPermissionSettings(allow: ["command(git status)", "command(git push)"])
        let allowStatusOnly = AgyPermissionSettings(allow: ["command(git status)"])
        for mode in allModes {
            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(input: compoundCommand, mode: mode, nativeSettings: allowBoth),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: compoundCommand,
                    mode: mode,
                    nativeSettings: allowBoth
                ),
                "mode=\(mode)"
            )

            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: compoundCommand,
                    mode: mode,
                    nativeSettings: allowStatusOnly
                ),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    AgyHookTranslator.evaluatePreToolUse(
                        input: compoundCommand,
                        mode: mode,
                        nativeSettings: allowStatusOnly
                    ),
                    .passThrough
                )
            } else if case .requireApproval(let risk, _) = AgyHookTranslator.evaluatePreToolUse(
                input: compoundCommand,
                mode: mode,
                nativeSettings: allowStatusOnly
            ) {
                XCTAssertEqual(risk, .externalPush)
            } else {
                XCTFail("Expected partially whitelisted compound command to require approval in mode=\(mode)")
            }
        }

        // 3. Sandbox disabled: non-whitelisted command alerts; whitelisted command is silent.
        let normalCmd = AgyHookInput(
            conversationId: "c-sbx-off",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-sbx",
                name: "run_command",
                args: ["CommandLine": .string("swift test"), "BypassSandbox": .bool(false)]
            )
        )
        let sandboxDisabled = AgyPermissionSettings(terminalSandboxEnabled: false)
        let sandboxDisabledWithAllow = AgyPermissionSettings(
            allow: ["command(swift test)"],
            terminalSandboxEnabled: false
        )
        for mode in allModes {
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: normalCmd,
                    mode: mode,
                    nativeSettings: sandboxDisabled
                ),
                "mode=\(mode)"
            )
            if mode == .notifyOnly {
                XCTAssertEqual(
                    AgyHookTranslator.evaluatePreToolUse(input: normalCmd, mode: mode, nativeSettings: sandboxDisabled),
                    .passThrough
                )
            } else if case .requireApproval(let risk, _) = AgyHookTranslator.evaluatePreToolUse(
                input: normalCmd,
                mode: mode,
                nativeSettings: sandboxDisabled
            ) {
                XCTAssertEqual(risk, .shellCommand)
            } else {
                XCTFail("Expected sandbox-disabled command to require approval in mode=\(mode)")
            }

            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(
                    input: normalCmd,
                    mode: mode,
                    nativeSettings: sandboxDisabledWithAllow
                ),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: normalCmd,
                    mode: mode,
                    nativeSettings: sandboxDisabledWithAllow
                ),
                "mode=\(mode)"
            )
        }

        // 4. Sandboxed dynamic shell construct passes through; BypassSandbox disables prefix allow.
        let dynamicCurlSandboxed = AgyHookInput(
            conversationId: "c-dyn",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-dyn",
                name: "run_command",
                args: ["CommandLine": .string("curl https://example.com/$(whoami)")]
            )
        )
        let dynamicCurlBypass = AgyHookInput(
            conversationId: "c-dyn-bypass",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-dyn-bypass",
                name: "run_command",
                args: [
                    "CommandLine": .string("curl https://example.com/$(whoami)"),
                    "BypassSandbox": .bool(true)
                ]
            )
        )
        let allowCurl = AgyPermissionSettings(allow: ["command(curl)"])
        XCTAssertFalse(
            AgyHookTranslator.mayRequireTerminalConfirmation(
                input: dynamicCurlSandboxed,
                mode: .smartManaged,
                nativeSettings: allowCurl
            )
        )
        XCTAssertEqual(
            AgyHookTranslator.evaluatePreToolUse(
                input: dynamicCurlSandboxed,
                mode: .smartManaged,
                nativeSettings: allowCurl
            ),
            .passThrough
        )
        XCTAssertTrue(
            AgyHookTranslator.mayRequireTerminalConfirmation(
                input: dynamicCurlBypass,
                mode: .smartManaged,
                nativeSettings: allowCurl
            )
        )
        if case .requireApproval(let risk, _) = AgyHookTranslator.evaluatePreToolUse(
            input: dynamicCurlBypass,
            mode: .smartManaged,
            nativeSettings: allowCurl
        ) {
            XCTAssertEqual(risk, .externalPush)
        } else {
            XCTFail("Expected dynamic shell construct curl with BypassSandbox to require approval")
        }

        // 5. Whitelisted non-command tools are silent across all modes.
        let nonCommandCases: [(AgyHookInput, [String])] = [
            (
                AgyHookInput(
                    conversationId: "c-edit-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(id: "t-e", name: "edit_file", args: ["Path": .string("/outside/file.swift")])
                ),
                ["write_file(/outside/*)"]
            ),
            (
                AgyHookInput(
                    conversationId: "c-read-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(id: "t-r", name: "read_file", args: ["Path": .string("/outside/notes.md")])
                ),
                ["read_file(/outside/*)"]
            ),
            (
                AgyHookInput(
                    conversationId: "c-del-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(id: "t-d", name: "delete_file", args: ["Path": .string("/repo/tmp/cache.txt")])
                ),
                ["write_file(/repo/tmp/*)"]
            ),
            (
                AgyHookInput(
                    conversationId: "c-mcp-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(
                        id: "t-m",
                        name: "call_mcp_tool",
                        args: ["ServerName": .string("google-drive"), "ToolName": .string("search")]
                    )
                ),
                ["mcp(google-drive/*)"]
            ),
            (
                AgyHookInput(
                    conversationId: "c-url-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(
                        id: "t-u",
                        name: "read_url",
                        args: ["Url": .string("https://docs.antigravity.google/hooks")]
                    )
                ),
                ["read_url(antigravity.google)"]
            ),
            (
                AgyHookInput(
                    conversationId: "c-unk-allow",
                    workspacePaths: ["/repo"],
                    cwd: "/repo",
                    toolCall: AgyToolCall(id: "t-k", name: "custom_tool", args: ["foo": .string("bar")])
                ),
                ["tool(custom_tool)"]
            )
        ]

        for (input, rules) in nonCommandCases {
            let settings = AgyPermissionSettings(allow: rules)
            for mode in allModes {
                XCTAssertEqual(
                    AgyHookTranslator.evaluatePreToolUse(input: input, mode: mode, nativeSettings: settings),
                    .passThrough,
                    "tool=\(input.toolCall?.name ?? "") mode=\(mode)"
                )
                XCTAssertFalse(
                    AgyHookTranslator.mayRequireTerminalConfirmation(input: input, mode: mode, nativeSettings: settings),
                    "tool=\(input.toolCall?.name ?? "") mode=\(mode)"
                )
            }
        }
    }

    func testDecodeContinuationActiveAndIntermediateStop() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

        let truePayload = #"{"conversationId":"conv-cont-1","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","fullyIdle":true,"continuationActive":true}"#
        let trueInput = try AgyHookTranslator.decodeInput(from: Data(truePayload.utf8))
        XCTAssertEqual(trueInput.continuationActive, true)
        XCTAssertEqual(trueInput.fullyIdle, true)

        let falsePayload = #"{"conversationId":"conv-cont-2","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","fullyIdle":true,"continuationActive":false}"#
        let falseInput = try AgyHookTranslator.decodeInput(from: Data(falsePayload.utf8))
        XCTAssertEqual(falseInput.continuationActive, false)

        let absentPayload = #"{"conversationId":"conv-cont-3","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL"}"#
        let absentInput = try AgyHookTranslator.decodeInput(from: Data(absentPayload.utf8))
        XCTAssertNil(absentInput.continuationActive)

        // isIntermediateStop matrix
        let nonIdleOnly = AgyHookInput(
            conversationId: "conv-mid",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: false
        )
        XCTAssertTrue(AgyHookTranslator.isIntermediateStop(nonIdleOnly))

        let continuationWithTrueIdle = AgyHookInput(
            conversationId: "conv-cont-true",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true,
            continuationActive: true
        )
        XCTAssertTrue(AgyHookTranslator.isIntermediateStop(continuationWithTrueIdle))

        let continuationWithNilIdle = AgyHookInput(
            conversationId: "conv-cont-nil",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: nil,
            continuationActive: true
        )
        XCTAssertTrue(AgyHookTranslator.isIntermediateStop(continuationWithNilIdle))

        let completedFalseContinuation = AgyHookInput(
            conversationId: "conv-done-false",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true,
            continuationActive: false
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(completedFalseContinuation))

        let completedNilContinuation = AgyHookInput(
            conversationId: "conv-done-nil",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true,
            continuationActive: nil
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(completedNilContinuation))

        let nonIdleErrorReason = AgyHookInput(
            conversationId: "conv-mid-err-reason",
            terminationReason: "ERROR",
            fullyIdle: false
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(nonIdleErrorReason))

        let nonIdleErrorMessage = AgyHookInput(
            conversationId: "conv-mid-err-msg",
            error: "Build crashed",
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: false
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(nonIdleErrorMessage))

        let continuationErrorReason = AgyHookInput(
            conversationId: "conv-cont-err-reason",
            error: "Fatal error",
            terminationReason: "ERROR",
            continuationActive: true
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(continuationErrorReason))

        let continuationErrorMessage = AgyHookInput(
            conversationId: "conv-cont-err-msg",
            error: "Socket closed",
            terminationReason: "NO_TOOL_CALL",
            continuationActive: true
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(continuationErrorMessage))

        let nonIdleCanceled = AgyHookInput(
            conversationId: "conv-mid-cancel",
            terminationReason: "USER_CANCELED",
            fullyIdle: false
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(nonIdleCanceled))

        let continuationCanceled = AgyHookInput(
            conversationId: "conv-cont-cancel",
            terminationReason: "USER_CANCELED",
            continuationActive: true
        )
        XCTAssertFalse(AgyHookTranslator.isIntermediateStop(continuationCanceled))

        // makeAgentInstance + makeCompletionNotice matrix
        let nonIdleAgent = AgyHookTranslator.makeAgentInstance(from: nonIdleOnly, event: .Stop, now: fixedDate)
        XCTAssertEqual(nonIdleAgent.status, .running)
        XCTAssertEqual(nonIdleAgent.subtitle, "等待后台任务完成")
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: nonIdleOnly, now: fixedDate))

        let continuationAgent = AgyHookTranslator.makeAgentInstance(from: continuationWithTrueIdle, event: .Stop, now: fixedDate)
        XCTAssertEqual(continuationAgent.status, .running)
        XCTAssertEqual(continuationAgent.subtitle, "等待后台任务完成")
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: continuationWithTrueIdle, now: fixedDate))

        let continuationNilIdleAgent = AgyHookTranslator.makeAgentInstance(from: continuationWithNilIdle, event: .Stop, now: fixedDate)
        XCTAssertEqual(continuationNilIdleAgent.status, .running)
        XCTAssertEqual(continuationNilIdleAgent.subtitle, "等待后台任务完成")
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: continuationWithNilIdle, now: fixedDate))

        let nonIdleErrorAgent = AgyHookTranslator.makeAgentInstance(from: nonIdleErrorReason, event: .Stop, now: fixedDate)
        XCTAssertEqual(nonIdleErrorAgent.status, .error)
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: nonIdleErrorReason, now: fixedDate)?.style, .error)

        let nonIdleErrorMsgAgent = AgyHookTranslator.makeAgentInstance(from: nonIdleErrorMessage, event: .Stop, now: fixedDate)
        XCTAssertEqual(nonIdleErrorMsgAgent.status, .error)
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: nonIdleErrorMessage, now: fixedDate)?.style, .error)

        let contErrorAgent = AgyHookTranslator.makeAgentInstance(from: continuationErrorReason, event: .Stop, now: fixedDate)
        XCTAssertEqual(contErrorAgent.status, .error)
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: continuationErrorReason, now: fixedDate)?.style, .error)

        let contErrorMsgAgent = AgyHookTranslator.makeAgentInstance(from: continuationErrorMessage, event: .Stop, now: fixedDate)
        XCTAssertEqual(contErrorMsgAgent.status, .error)
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: continuationErrorMessage, now: fixedDate)?.style, .error)

        let nonIdleCanceledAgent = AgyHookTranslator.makeAgentInstance(from: nonIdleCanceled, event: .Stop, now: fixedDate)
        XCTAssertEqual(nonIdleCanceledAgent.status, .idle)
        XCTAssertEqual(nonIdleCanceledAgent.subtitle, "已中断")
        XCTAssertNil(AgyHookTranslator.makeCompletionNotice(from: nonIdleCanceled, now: fixedDate))

        let completedAgent = AgyHookTranslator.makeAgentInstance(from: completedFalseContinuation, event: .Stop, now: fixedDate)
        XCTAssertEqual(completedAgent.status, .completed)
        XCTAssertEqual(completedAgent.subtitle, "NO_TOOL_CALL")
        XCTAssertEqual(AgyHookTranslator.makeCompletionNotice(from: completedFalseContinuation, now: fixedDate)?.style, .completion)
    }

    func testUnsandboxedAllowlistAndToolPermissionAlwaysProceedEndToEnd() {
        let allModes: [ApprovalManagementMode] = [.notifyOnly, .smartManaged, .strict]

        let pushBypass = AgyHookInput(
            conversationId: "c-unsbx-push",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-up",
                name: "run_command",
                args: ["CommandLine": .string("git push origin main"), "BypassSandbox": .bool(true)]
            )
        )
        let pushSandboxed = AgyHookInput(
            conversationId: "c-sbx-push",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-sp",
                name: "run_command",
                args: ["CommandLine": .string("git push origin main"), "BypassSandbox": .bool(false)]
            )
        )
        let mixedCompoundBypass = AgyHookInput(
            conversationId: "c-unsbx-mixed",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-um",
                name: "run_command",
                args: ["CommandLine": .string("git status && git push origin main"), "BypassSandbox": .bool(true)]
            )
        )
        let dynamicPushBypass = AgyHookInput(
            conversationId: "c-unsbx-dyn",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-ud",
                name: "run_command",
                args: ["CommandLine": .string("git push $(whoami)"), "BypassSandbox": .bool(true)]
            )
        )
        let statusBypass = AgyHookInput(
            conversationId: "c-unsbx-status",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-us",
                name: "run_command",
                args: ["CommandLine": .string("git status"), "BypassSandbox": .bool(true)]
            )
        )
        let statusSandboxed = AgyHookInput(
            conversationId: "c-sbx-status",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-ss",
                name: "run_command",
                args: ["CommandLine": .string("git status"), "BypassSandbox": .bool(false)]
            )
        )
        let insideEdit = AgyHookInput(
            conversationId: "c-edit-in",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-ei", name: "edit_file", args: ["Path": .string("/repo/App.swift")])
        )
        let outsideEdit = AgyHookInput(
            conversationId: "c-edit-out",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-eo", name: "edit_file", args: ["Path": .string("/outside/App.swift")])
        )
        let askQuestion = AgyHookInput(
            conversationId: "c-ask-q",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(id: "t-aq", name: "ask_question", args: ["question": .string("Proceed?")])
        )

        let allowUnsandboxedPush = AgyPermissionSettings(allow: ["unsandboxed(git push)"])
        let allowMixed = AgyPermissionSettings(allow: ["command(git status)", "unsandboxed(git push)"])
        let askUnsandboxed = AgyPermissionSettings(allow: ["command(git)"], ask: ["unsandboxed(*)"])
        let alwaysProceed = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"always-proceed","ask":["unsandboxed(rm -rf)"]}"#.utf8)
        )
        let proceedInSandbox = AgyPermissionSettings.parse(
            data: Data(#"{"toolPermission":"proceed-in-sandbox"}"#.utf8)
        )

        for mode in allModes {
            // unsandboxed(git push) allows both BypassSandbox: true and BypassSandbox: false.
            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(input: pushBypass, mode: mode, nativeSettings: allowUnsandboxedPush),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: pushBypass,
                    mode: mode,
                    nativeSettings: allowUnsandboxedPush
                ),
                "mode=\(mode)"
            )
            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(input: pushSandboxed, mode: mode, nativeSettings: allowUnsandboxedPush),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: pushSandboxed,
                    mode: mode,
                    nativeSettings: allowUnsandboxedPush
                ),
                "mode=\(mode)"
            )

            // Mixed compound command allowed when BypassSandbox: true.
            XCTAssertEqual(
                AgyHookTranslator.evaluatePreToolUse(input: mixedCompoundBypass, mode: mode, nativeSettings: allowMixed),
                .passThrough,
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: mixedCompoundBypass,
                    mode: mode,
                    nativeSettings: allowMixed
                ),
                "mode=\(mode)"
            )

            // Dynamic shell construct blocks unsandboxed prefix allow.
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: dynamicPushBypass,
                    mode: mode,
                    nativeSettings: allowUnsandboxedPush
                ),
                "mode=\(mode)"
            )

            // ask: unsandboxed(*) triggers on BypassSandbox: true, ignored on BypassSandbox: false.
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: statusBypass,
                    mode: mode,
                    nativeSettings: askUnsandboxed
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: statusSandboxed,
                    mode: mode,
                    nativeSettings: askUnsandboxed
                ),
                "mode=\(mode)"
            )

            // toolPermission: "always-proceed" suppresses non-ask alerts while preserving ask_question and explicit ask.
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: pushBypass,
                    mode: mode,
                    nativeSettings: alwaysProceed
                ),
                "mode=\(mode)"
            )
            XCTAssertFalse(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: outsideEdit,
                    mode: mode,
                    nativeSettings: alwaysProceed
                ),
                "mode=\(mode)"
            )
            if mode != .strict {
                XCTAssertEqual(
                    AgyHookTranslator.evaluatePreToolUse(input: pushBypass, mode: mode, nativeSettings: alwaysProceed),
                    .passThrough,
                    "mode=\(mode)"
                )
            }
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: askQuestion,
                    mode: mode,
                    nativeSettings: alwaysProceed
                ),
                "mode=\(mode)"
            )

            // toolPermission: "proceed-in-sandbox" allows workspace edit & sandboxed command silently,
            // while alerting on outside-workspace edit and non-whitelisted BypassSandbox command.
            XCTAssertEqual(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: insideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertEqual(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: statusSandboxed,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                mode == .strict,
                "mode=\(mode)"
            )
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: outsideEdit,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                "mode=\(mode)"
            )
            XCTAssertTrue(
                AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: pushBypass,
                    mode: mode,
                    nativeSettings: proceedInSandbox
                ),
                "mode=\(mode)"
            )
        }

        // Explicit ask: unsandboxed(rm -rf) still overrides always-proceed when BypassSandbox: true.
        let rmBypass = AgyHookInput(
            conversationId: "c-unsbx-rm",
            workspacePaths: ["/repo"],
            cwd: "/repo",
            toolCall: AgyToolCall(
                id: "t-ur",
                name: "run_command",
                args: ["CommandLine": .string("rm -rf /tmp/x"), "BypassSandbox": .bool(true)]
            )
        )
        XCTAssertTrue(
            AgyHookTranslator.mayRequireTerminalConfirmation(
                input: rmBypass,
                mode: .smartManaged,
                nativeSettings: alwaysProceed
            )
        )
        if case .requireApproval(let risk, _) = AgyHookTranslator.evaluatePreToolUse(
            input: rmBypass,
            mode: .smartManaged,
            nativeSettings: alwaysProceed
        ) {
            XCTAssertEqual(risk, .destructive)
        } else {
            XCTFail("Expected explicit unsandboxed ask rule to override always-proceed")
        }
    }
}
