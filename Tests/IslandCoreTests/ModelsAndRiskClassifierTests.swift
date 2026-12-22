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

        XCTAssertTrue(AgentRunStatus.running.isWorking)
        XCTAssertTrue(AgentRunStatus.thinking.isWorking)
        XCTAssertFalse(AgentRunStatus.waitingApproval.isWorking)
        XCTAssertFalse(AgentRunStatus.active.isWorking)
        XCTAssertFalse(AgentRunStatus.idle.isWorking)
        XCTAssertFalse(AgentRunStatus.completed.isWorking)
        XCTAssertFalse(AgentRunStatus.error.isWorking)

        XCTAssertEqual(AgentRunStatus.running.badgeLabel, "working")
        XCTAssertEqual(AgentRunStatus.thinking.badgeLabel, "working")
        XCTAssertEqual(AgentRunStatus.waitingApproval.badgeLabel, "等待审批")
        XCTAssertEqual(AgentRunStatus.active.badgeLabel, "活跃")
        XCTAssertEqual(AgentRunStatus.idle.badgeLabel, "空闲")
        XCTAssertEqual(AgentRunStatus.completed.badgeLabel, "已完成")
        XCTAssertEqual(AgentRunStatus.error.badgeLabel, "异常")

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
        XCTAssertEqual(DockTab.allCases, [.running, .translate, .unhandled])
        XCTAssertEqual(DockTab.running.localizedTitle, "运行中")
        XCTAssertEqual(DockTab.translate.localizedTitle, "实时翻译")
        XCTAssertEqual(DockTab.unhandled.localizedTitle, "未处理")
    }

    func testExtensionNoticeStyleDefaultsToInfoForLegacyJSON() throws {
        let legacyJSON = #"""
        {
          "id": "legacy-1",
          "source": "legacy-plugin",
          "title": "Old Notice",
          "body": "Sent without style field",
          "company": { "google": {} },
          "priority": "high",
          "autoExpand": true,
          "createdAt": 1700000000
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decodedLegacy = try decoder.decode(ExtensionNotice.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.style, .info)
        XCTAssertEqual(decodedLegacy.priority, .high)
        XCTAssertNil(decodedLegacy.badgeText)
        XCTAssertNil(decodedLegacy.actionLabel)

        let completionNotice = ExtensionNotice(
            id: "comp-1",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "repo · Run tests",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            actionLabel: "聚焦终端",
            actionPayload: "focus-agent:agy:1"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let encoded = try encoder.encode(completionNotice)
        let decoded = try decoder.decode(ExtensionNotice.self, from: encoded)
        XCTAssertEqual(decoded, completionNotice)
        XCTAssertEqual(decoded.style, .completion)
    }

    func testApprovalRequestExpirationHelpers() {
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let req = ApprovalRequest(
            id: "exp-1",
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "run_command",
            commandPreview: "swift test",
            createdAt: createdAt,
            timeoutSeconds: 60
        )

        XCTAssertEqual(req.expiresAt, createdAt.addingTimeInterval(60))
        XCTAssertEqual(req.remainingSeconds(at: createdAt), 60)
        XCTAssertEqual(req.remainingSeconds(at: createdAt.addingTimeInterval(12.2)), 48)
        XCTAssertFalse(req.isExpired(at: createdAt.addingTimeInterval(59.9)))
        XCTAssertEqual(req.remainingSeconds(at: createdAt.addingTimeInterval(60)), 0)
        XCTAssertTrue(req.isExpired(at: createdAt.addingTimeInterval(60)))
        XCTAssertEqual(req.remainingSeconds(at: createdAt.addingTimeInterval(90)), 0)
        XCTAssertTrue(req.isExpired(at: createdAt.addingTimeInterval(90)))

        // Non-positive timeoutSeconds clamps to at least 1 second
        let clamped = ApprovalRequest(
            id: "exp-2",
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "run_command",
            commandPreview: "ls",
            createdAt: createdAt,
            timeoutSeconds: 0
        )
        XCTAssertEqual(clamped.expiresAt, createdAt.addingTimeInterval(1))
        XCTAssertFalse(clamped.isExpired(at: createdAt))
        XCTAssertTrue(clamped.isExpired(at: createdAt.addingTimeInterval(1)))
    }

    func testRetainedApprovalReasonLabelsBadgesAndTaskDefaults() throws {
        XCTAssertEqual(RetainedApprovalReason.timedOut.localizedLabel, "等待超时 · 已交回终端")
        XCTAssertEqual(RetainedApprovalReason.timedOut.shortBadge, "超时保留")

        XCTAssertEqual(RetainedApprovalReason.clientDisconnected.localizedLabel, "终端连接已断开")
        XCTAssertEqual(RetainedApprovalReason.clientDisconnected.shortBadge, "离线保留")

        XCTAssertEqual(RetainedApprovalReason.appRestarted.localizedLabel, "上次退出前未处理")
        XCTAssertEqual(RetainedApprovalReason.appRestarted.shortBadge, "重启保留")

        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let req = ApprovalRequest(
            id: "ret-1",
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "run_command",
            commandPreview: "git push origin main",
            createdAt: createdAt,
            timeoutSeconds: 30
        )
        let task = RetainedApprovalTask(
            request: req,
            retainedAt: createdAt.addingTimeInterval(35),
            reason: .timedOut
        )
        XCTAssertEqual(task.id, "ret-1")
        XCTAssertFalse(task.policyPreApproved)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let roundTripped = try decoder.decode(RetainedApprovalTask.self, from: encoder.encode(task))
        XCTAssertEqual(roundTripped, task)
    }

    func testCLIExecutableNameNormalizerHandlesSelfUpdateSuffixesAndPreservesNonMatches() {
        // Positive cases
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy"), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.1797957813389169000.old"), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("  AGY.1797957813389169000.OLD  "), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.old"), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("codex.12345.bak"), "codex")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("claude.999.tmp"), "claude")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.old.12345"), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize(".agy.12345.old"), "agy")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("/Users/dev/.local/bin/agy.1797957813389169000.old"), "agy")

        // Negative and edge cases
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.sh"), "agy.sh")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.log"), "agy.log")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy.py"), "agy.py")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("agy-web-ui"), "agy-web-ui")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("aidi-hook-bridge"), "aidi-hook-bridge")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize(".old"), ".old")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize(""), "")
        XCTAssertEqual(CLIExecutableNameNormalizer.normalize("   "), "")
    }
}
