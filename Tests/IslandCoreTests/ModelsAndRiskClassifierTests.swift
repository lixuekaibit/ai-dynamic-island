import XCTest
@testable import IslandCore

final class ModelsAndRiskClassifierTests: XCTestCase {
    func testIslandCoreModuleVersionPreserved() {
        XCTAssertEqual(IslandCoreModule.version, "0.1.0")
    }

    func testAICompanyPropertiesAndPriority() {
        XCTAssertEqual(AICompany.google.key, "google")
        XCTAssertEqual(AICompany.google.displayName, "Google")
        XCTAssertEqual(AICompany.google.sortPriority, 0)

        XCTAssertEqual(AICompany.openai.key, "openai")
        XCTAssertEqual(AICompany.openai.displayName, "OpenAI")
        XCTAssertEqual(AICompany.openai.sortPriority, 1)

        XCTAssertEqual(AICompany.anthropic.key, "anthropic")
        XCTAssertEqual(AICompany.anthropic.displayName, "Anthropic")
        XCTAssertEqual(AICompany.anthropic.sortPriority, 2)

        XCTAssertEqual(AICompany.ollama.key, "ollama")
        XCTAssertEqual(AICompany.ollama.displayName, "Ollama")
        XCTAssertEqual(AICompany.ollama.sortPriority, 3)

        let custom = AICompany.custom("  DeepSeek ")
        XCTAssertEqual(custom.key, "custom:deepseek")
        XCTAssertEqual(custom.displayName, "DeepSeek")
        XCTAssertEqual(custom.sortPriority, 4)

        let collidingCustom = AICompany.custom("google")
        XCTAssertNotEqual(collidingCustom.key, AICompany.google.key)

        let emptyCustom = AICompany.custom("   ")
        XCTAssertEqual(emptyCustom.key, "custom")
        XCTAssertEqual(emptyCustom.displayName, "Custom")
    }

    func testAgentRunStatusLiveFilteringAndLabels() {
        XCTAssertTrue(AgentRunStatus.running.isLiveRunning)
        XCTAssertTrue(AgentRunStatus.thinking.isLiveRunning)
        XCTAssertTrue(AgentRunStatus.waitingApproval.isLiveRunning)
        XCTAssertTrue(AgentRunStatus.active.isLiveRunning)

        XCTAssertFalse(AgentRunStatus.idle.isLiveRunning)
        XCTAssertFalse(AgentRunStatus.completed.isLiveRunning)
        XCTAssertFalse(AgentRunStatus.error.isLiveRunning)

        XCTAssertEqual(AgentRunStatus.running.localizedLabel, "运行中")
        XCTAssertEqual(AgentRunStatus.thinking.localizedLabel, "思考中")
        XCTAssertEqual(AgentRunStatus.waitingApproval.localizedLabel, "等待审批")
        XCTAssertEqual(AgentRunStatus.active.localizedLabel, "活跃")
        XCTAssertEqual(AgentRunStatus.idle.localizedLabel, "空闲")
        XCTAssertEqual(AgentRunStatus.completed.localizedLabel, "已完成")
        XCTAssertEqual(AgentRunStatus.error.localizedLabel, "异常")
    }

    func testApprovalRiskLevelBadges() {
        XCTAssertEqual(ApprovalRiskLevel.normal.localizedBadge, "常规操作")
        XCTAssertEqual(ApprovalRiskLevel.fileWrite.localizedBadge, "文件写入")
        XCTAssertEqual(ApprovalRiskLevel.shellCommand.localizedBadge, "命令执行")
        XCTAssertEqual(ApprovalRiskLevel.externalPush.localizedBadge, "外部推送")
        XCTAssertEqual(ApprovalRiskLevel.destructive.localizedBadge, "高风险")
    }

    func testApprovalRiskClassifier() {
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "git push origin main"),
            .externalPush
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "git -C repo push origin dev"),
            .externalPush
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "git push --force origin main"),
            .destructive
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "rm -rf /tmp/build"),
            .destructive
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "sudo launchctl kickstart system/foo"),
            .destructive
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "curl -X POST https://example.com"),
            .externalPush
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "run_command", commandPreview: "swift test --filter IslandCoreTests"),
            .shellCommand
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "write_file", commandPreview: "/tmp/output.txt"),
            .fileWrite
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "edit_file", commandPreview: "Sources/IslandCore/Models.swift"),
            .fileWrite
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "read_file", commandPreview: "/docs/curl-and-sudo-notes.md"),
            .normal
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "list_dir", commandPreview: "/Users/dev/project"),
            .normal
        )
        XCTAssertEqual(
            ApprovalRiskClassifier.classify(toolName: "delete_file", commandPreview: "/tmp/a.txt"),
            .destructive
        )
    }

    func testApprovalRequestAutoClassifiesRiskWhenOmitted() {
        let request = ApprovalRequest(
            id: "req-1",
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "run_command",
            commandPreview: "git push origin feature"
        )
        XCTAssertEqual(request.riskLevel, .externalPush)

        let overridden = ApprovalRequest(
            id: "req-2",
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "read_file",
            commandPreview: "/tmp/secret",
            riskLevel: .destructive
        )
        XCTAssertEqual(overridden.riskLevel, .destructive)
    }

    func testDockTabTitles() {
        XCTAssertEqual(DockTab.allCases, [.running, .approvals, .extensions])
        XCTAssertEqual(DockTab.running.localizedTitle, "运行中")
        XCTAssertEqual(DockTab.approvals.localizedTitle, "审批")
        XCTAssertEqual(DockTab.extensions.localizedTitle, "扩展")
    }
}
