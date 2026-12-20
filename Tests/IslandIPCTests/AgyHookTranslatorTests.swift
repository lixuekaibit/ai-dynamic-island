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
                .running
            ),
            (
                .PreInvocation,
                #"{"conversationId":"c-1","lastUserInput":"Run unit tests","invocationNum":2,"hookEventName":"PreInvocation"}"#,
                .thinking
            ),
            (
                .PreToolUse,
                #"{"conversationId":"c-1","cwd":"/repo/app","toolCall":{"id":"tc-9","name":"run_command","args":{"CommandLine":"swift test","WaitMsBeforeAsync":5000,"BypassSandbox":false,"Extra":{"nested":[1,true,null]}}},"stepIdx":4,"hookEventName":"PreToolUse"}"#,
                .waitingApproval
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
        XCTAssertEqual(Set(allowOnceObject.keys), Set(["decision"]))
        XCTAssertEqual(allowOnceObject["decision"] as? String, "allow")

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
}
