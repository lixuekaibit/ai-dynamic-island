import XCTest
@testable import IslandCore

final class IslandStateEngineTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeAgent(
        id: String,
        name: String,
        company: AICompany,
        source: AgentSourceKind,
        status: AgentRunStatus,
        isDeepIntegrated: Bool = false
    ) -> AgentInstance {
        AgentInstance(
            id: id,
            name: name,
            company: company,
            source: source,
            status: status,
            subtitle: status.localizedLabel,
            lastUpdated: fixedDate,
            isDeepIntegrated: isDeepIntegrated
        )
    }

    private func makeApproval(
        id: String,
        toolName: String = "run_command",
        commandPreview: String = "git push origin main",
        agentID: String = "agy-1",
        agentName: String = "AGY CLI",
        company: AICompany = .google
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: id,
            agentID: agentID,
            agentName: agentName,
            company: company,
            conversationID: "conv-1",
            toolName: toolName,
            commandPreview: commandPreview,
            createdAt: fixedDate,
            timeoutSeconds: 60
        )
    }

    private func makeNotice(
        id: String,
        autoExpand: Bool,
        title: String = "Notice"
    ) -> ExtensionNotice {
        ExtensionNotice(
            id: id,
            source: "plugin-a",
            title: title,
            body: "Details",
            badgeText: "New",
            company: .custom("Plugin"),
            priority: .high,
            autoExpand: autoExpand,
            createdAt: fixedDate
        )
    }

    func testVisibleRunningAgentsFilteringSortingAndCompanyDeduplication() {
        var state = IslandState()
        state.upsertAgent(makeAgent(id: "idle-1", name: "Idle Bot", company: .google, source: .cliProcess, status: .idle))
        state.upsertAgent(makeAgent(id: "done-1", name: "Done Bot", company: .openai, source: .macApp, status: .completed))
        state.upsertAgent(makeAgent(id: "err-1", name: "Err Bot", company: .anthropic, source: .cliProcess, status: .error))

        state.upsertAgent(makeAgent(id: "ollama-1", name: "Ollama Local", company: .ollama, source: .cliProcess, status: .running))
        state.upsertAgent(makeAgent(id: "claude-1", name: "Claude Code", company: .anthropic, source: .cliProcess, status: .thinking))
        state.upsertAgent(makeAgent(id: "claude-2", name: "Claude Desktop", company: .anthropic, source: .macApp, status: .active))
        state.upsertAgent(makeAgent(id: "codex-1", name: "Codex", company: .openai, source: .cliProcess, status: .waitingApproval))
        state.upsertAgent(makeAgent(id: "custom-deep", name: "Custom Deep", company: .custom("Acme"), source: .externalPlugin("acme"), status: .running, isDeepIntegrated: true))
        state.upsertAgent(makeAgent(id: "agy-1", name: "AGY CLI", company: .google, source: .agyCLI, status: .running, isDeepIntegrated: true))

        XCTAssertEqual(
            state.visibleRunningAgents.map(\.id),
            ["agy-1", "custom-deep", "codex-1", "claude-1", "claude-2", "ollama-1"]
        )
        XCTAssertEqual(
            state.collapsedRunningCompanies,
            [.google, .openai, .anthropic, .ollama, .custom("Acme")]
        )
    }

    func testReplaceDetectedAgentsPreservesDeepIntegratedAgyAndOtherSources() {
        var state = IslandState()
        let agy = makeAgent(id: "agy-1", name: "AGY CLI", company: .google, source: .agyCLI, status: .running, isDeepIntegrated: true)
        let mac = makeAgent(id: "mac-1", name: "ChatGPT", company: .openai, source: .macApp, status: .active)
        let cliOld = makeAgent(id: "cli-old", name: "Old CLI", company: .anthropic, source: .cliProcess, status: .running)
        let cliNew = makeAgent(id: "cli-new", name: "New CLI", company: .ollama, source: .cliProcess, status: .running)

        state.upsertAgent(agy)
        state.upsertAgent(mac)
        state.upsertAgent(cliOld)

        state.replaceDetectedAgents(
            fromSource: .cliProcess,
            agents: [
                cliNew,
                makeAgent(id: "agy-1", name: "Stale Scanner Copy", company: .google, source: .cliProcess, status: .idle, isDeepIntegrated: false)
            ]
        )

        XCTAssertEqual(state.allAgents["agy-1"], agy)
        XCTAssertEqual(state.allAgents["mac-1"], mac)
        XCTAssertNil(state.allAgents["cli-old"])
        XCTAssertEqual(state.allAgents["cli-new"], cliNew)
    }

    func testTwoStageApprovalFlowAndMultiApprovalQueueing() {
        var state = IslandState()
        let req1 = makeApproval(id: "req-1", commandPreview: "git push origin main")
        let req2 = makeApproval(id: "req-2", commandPreview: "swift test --filter Foo")

        XCTAssertNil(state.enqueueApproval(req1, now: fixedDate))
        XCTAssertEqual(state.presentationMode, .alertPeek(req1))
        XCTAssertEqual(state.pendingApprovalCount, 1)

        // Second request queues without preempting req1 alertPeek
        XCTAssertNil(state.enqueueApproval(req2, now: fixedDate))
        XCTAssertEqual(state.presentationMode, .alertPeek(req1))
        XCTAssertEqual(state.pendingApprovalCount, 2)

        // Wrong ID does not advance
        XCTAssertFalse(state.advanceAlertPeekToApproval(requestID: "req-2"))
        XCTAssertEqual(state.presentationMode, .alertPeek(req1))

        // Correct ID advances alertPeek -> approval
        XCTAssertTrue(state.advanceAlertPeekToApproval(requestID: "req-1"))
        XCTAssertEqual(state.presentationMode, .approval(req1))

        // Resolving req1 enters confirmation banner
        let resp1 = state.resolveCurrentApproval(decision: .allowOnce, now: fixedDate)
        XCTAssertEqual(resp1?.requestID, "req-1")
        XCTAssertEqual(resp1?.decision, .allowOnce)
        XCTAssertEqual(resp1?.permissionOverrides, [])
        if case .confirmation(let banner) = state.presentationMode {
            XCTAssertTrue(banner.isApproved)
        } else {
            XCTFail("Expected confirmation mode")
        }

        // Finishing confirmation opens next queued approval
        state.finishConfirmation()
        XCTAssertEqual(state.presentationMode, .approval(req2))
        XCTAssertEqual(state.pendingApprovalCount, 1)

        // Denying req2 enters negative confirmation and does not add a rule
        let resp2 = state.resolveCurrentApproval(decision: .deny, reason: "Not now", now: fixedDate)
        XCTAssertEqual(resp2?.decision, .deny)
        XCTAssertEqual(resp2?.reason, "Not now")
        XCTAssertTrue(state.policyEngine.rules.isEmpty)
        if case .confirmation(let banner) = state.presentationMode {
            XCTAssertFalse(banner.isApproved)
            XCTAssertEqual(banner.subtitle, "Not now")
        } else {
            XCTFail("Expected confirmation mode")
        }

        // Finishing final confirmation collapses
        state.finishConfirmation()
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertEqual(state.pendingApprovalCount, 0)
    }

    func testApprovalPolicyEngineAndAutoApproval() {
        var engine = ApprovalPolicyEngine()
        let gitPush1 = makeApproval(id: "g1", toolName: "run_command", commandPreview: "git push origin main")
        let gitPush2 = makeApproval(id: "g2", toolName: "run_command", commandPreview: "git   PUSH origin feature")
        let gitStatus = makeApproval(id: "g3", toolName: "run_command", commandPreview: "git status")
        let swiftTest1 = makeApproval(id: "s1", toolName: "run_command", commandPreview: "swift test --filter IslandCoreTests")
        let swiftTest2 = makeApproval(id: "s2", toolName: "run_command", commandPreview: "swift test")
        let lsCmd = makeApproval(id: "l1", toolName: "run_command", commandPreview: "ls -la /tmp")
        let writeFile = makeApproval(id: "w1", toolName: "write_file", commandPreview: "/tmp/a.txt")

        XCTAssertEqual(engine.permissionOverrideToken(for: gitPush1), "command(git push)")
        XCTAssertEqual(engine.permissionOverrideToken(for: swiftTest1), "command(swift test)")
        XCTAssertEqual(engine.permissionOverrideToken(for: lsCmd), "command(ls)")
        XCTAssertEqual(engine.permissionOverrideToken(for: writeFile), "tool(write_file)")

        let rule = engine.addRule(for: gitPush1)
        XCTAssertEqual(rule, SimilarApprovalRule(toolName: "run_command", commandPrefix: "git push"))
        // Adding duplicate rule is idempotent
        _ = engine.addRule(for: gitPush2)
        XCTAssertEqual(engine.rules.count, 1)

        XCTAssertTrue(engine.matches(gitPush2))
        XCTAssertFalse(engine.matches(gitStatus))
        XCTAssertFalse(engine.matches(swiftTest1))

        _ = engine.addRule(for: swiftTest1)
        XCTAssertTrue(engine.matches(swiftTest2))

        _ = engine.addRule(for: writeFile)
        XCTAssertTrue(engine.matches(makeApproval(id: "w2", toolName: "write_file", commandPreview: "/tmp/b.txt")))

        // End-to-end auto-approval in IslandState
        var state = IslandState()
        _ = state.enqueueApproval(gitPush1, now: fixedDate)
        _ = state.advanceAlertPeekToApproval(requestID: gitPush1.id)
        let response = state.resolveCurrentApproval(decision: .allowSimilar, now: fixedDate)
        XCTAssertEqual(response?.permissionOverrides, ["command(git push)"])
        state.finishConfirmation()
        XCTAssertEqual(state.presentationMode, .collapsed)

        let autoResponse = state.enqueueApproval(gitPush2, now: fixedDate)
        XCTAssertNotNil(autoResponse)
        XCTAssertEqual(autoResponse?.requestID, "g2")
        XCTAssertEqual(autoResponse?.decision, .allowOnce)
        XCTAssertEqual(autoResponse?.permissionOverrides, ["command(git push)"])
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertEqual(state.pendingApprovalCount, 0)
    }

    func testExtensionNoticeStorageAndNoApprovalPreemption() {
        var state = IslandState()
        let passive = makeNotice(id: "n1", autoExpand: false, title: "Passive")
        state.pushExtensionNotice(passive)
        XCTAssertEqual(state.extensionNotices.map(\.id), ["n1"])
        XCTAssertEqual(state.presentationMode, .collapsed)

        let activeNotice = makeNotice(id: "n2", autoExpand: true, title: "Alert")
        state.pushExtensionNotice(activeNotice)
        XCTAssertEqual(state.extensionNotices.map(\.id), ["n2", "n1"])
        XCTAssertEqual(state.presentationMode, .extensionAlert(activeNotice))

        // Dismissing active extension alert collapses
        state.dismissExtensionNotice(id: "n2")
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Active approval cannot be preempted by autoExpand notice
        let req = makeApproval(id: "req-active")
        state.enqueueApproval(req, now: fixedDate)
        state.advanceAlertPeekToApproval(requestID: req.id)
        let urgent = makeNotice(id: "n3", autoExpand: true, title: "Urgent")
        state.pushExtensionNotice(urgent)
        XCTAssertEqual(state.extensionNotices.first, urgent)
        XCTAssertEqual(state.presentationMode, .approval(req))
    }

    func testExtensionNoticeCapAtMaxStoredNotices() {
        var state = IslandState()
        for index in 0..<60 {
            state.pushExtensionNotice(makeNotice(id: "n-\(index)", autoExpand: false))
        }
        XCTAssertEqual(state.extensionNotices.count, IslandState.maxStoredNotices)
        XCTAssertEqual(state.extensionNotices.first?.id, "n-59")
    }

    func testToggleExpandedSelectTabAndCollapse() {
        var state = IslandState()
        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .expanded(.running))

        state.selectTab(.approvals)
        XCTAssertEqual(state.selectedTab, .approvals)
        XCTAssertEqual(state.presentationMode, .expanded(.approvals))

        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .collapsed)

        state.selectTab(.extensions)
        XCTAssertEqual(state.presentationMode, .collapsed)
        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .expanded(.extensions))

        state.collapse()
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    @MainActor
    func testIslandStoreTimedTransitionsAndDecisionCallback() async {
        actor DecisionRecorder {
            var responses: [ApprovalResponse] = []
            func append(_ response: ApprovalResponse) {
                responses.append(response)
            }
            func all() -> [ApprovalResponse] {
                responses
            }
        }

        let recorder = DecisionRecorder()
        let store = IslandStore(
            alertPeekDuration: .milliseconds(40),
            confirmationDuration: .milliseconds(60),
            onApprovalDecision: { response in
                await recorder.append(response)
            }
        )

        let req = makeApproval(id: "store-1", commandPreview: "git push origin main")
        store.enqueueApproval(req, now: fixedDate)
        XCTAssertEqual(store.presentationMode, .alertPeek(req))

        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.presentationMode, .approval(req))

        let resolved = store.resolveCurrentApproval(decision: .allowSimilar, now: fixedDate)
        XCTAssertEqual(resolved?.permissionOverrides, ["command(git push)"])
        if case .confirmation = store.presentationMode {
            // Expected
        } else {
            XCTFail("Expected confirmation mode after resolve")
        }

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.presentationMode, .collapsed)

        // Similar request auto-approves immediately and triggers callback
        let similar = makeApproval(id: "store-2", commandPreview: "git push origin release")
        let autoResp = store.enqueueApproval(similar, now: fixedDate)
        XCTAssertNotNil(autoResp)
        XCTAssertEqual(store.presentationMode, .collapsed)

        try? await Task.sleep(for: .milliseconds(40))
        let recorded = await recorder.all()
        XCTAssertEqual(recorded.map(\.requestID), ["store-1", "store-2"])
    }
}
