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
        XCTAssertEqual(resp1?.permissionOverrides, ["command(git push origin main)"])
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
        XCTAssertEqual(engine.permissionOverrideToken(for: writeFile), "write_file(/tmp/*)")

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
        XCTAssertEqual(DockTab.allCases, [.running, .translate, .unhandled])

        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .expanded(.running))

        state.selectTab(.translate)
        XCTAssertEqual(state.selectedTab, .translate)
        XCTAssertEqual(state.presentationMode, .expanded(.translate))

        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .collapsed)

        state.selectTab(.unhandled)
        XCTAssertEqual(state.presentationMode, .collapsed)
        state.toggleExpanded()
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))

        state.collapse()
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    func testMergedUnhandledQueueCountsOpenApprovalAndClearNotices() {
        var state = IslandState()
        let req = makeApproval(id: "req-merge-1")
        let n1 = makeNotice(id: "notice-merge-1", autoExpand: false, title: "Notice 1")
        let n2 = makeNotice(id: "notice-merge-2", autoExpand: false, title: "Notice 2")

        _ = state.enqueueApproval(req, now: fixedDate)
        state.pushExtensionNotice(n1)
        state.pushExtensionNotice(n2)

        XCTAssertEqual(state.pendingApprovalCount, 1)
        XCTAssertEqual(state.unhandledNoticeCount, 2)
        XCTAssertEqual(state.totalUnhandledCount, 3)

        // Clearing unhandled notices must not clear pending approvals.
        state.clearUnhandledNotices()
        XCTAssertEqual(state.unhandledNoticeCount, 0)
        XCTAssertEqual(state.pendingApprovalCount, 1)
        XCTAssertEqual(state.totalUnhandledCount, 1)

        // Opening a queued approval from the merged tab transitions directly into approval mode.
        state.collapse()
        XCTAssertTrue(state.openApproval(id: req.id))
        XCTAssertEqual(state.presentationMode, .approval(req))
        XCTAssertFalse(state.openApproval(id: "missing-id"))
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

    func testWorkingToCompletedAndErrorTransitionsSynthesizeCompletionAlerts() {
        let transitions: [(AgentRunStatus, AgentRunStatus, NoticeStyle, NoticePriority, String)] = [
            (.running, .completed, .completion, .high, "任务完成"),
            (.thinking, .completed, .completion, .high, "任务完成"),
            (.waitingApproval, .error, .error, .urgent, "执行异常")
        ]

        for (index, item) in transitions.enumerated() {
            var state = IslandState()
            let id = "agy:t-\(index)"
            state.upsertAgent(
                AgentInstance(
                    id: id,
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: item.0,
                    subtitle: "Working",
                    workspacePath: "/Users/dev/demo-repo",
                    lastUpdated: fixedDate,
                    isDeepIntegrated: true,
                    quickActionLabel: "聚焦终端"
                ),
                now: fixedDate
            )
            XCTAssertEqual(state.presentationMode, .collapsed)

            state.upsertAgent(
                AgentInstance(
                    id: id,
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: item.1,
                    subtitle: item.1 == .error ? "Build failed" : "All tests passed",
                    workspacePath: "/Users/dev/demo-repo",
                    lastUpdated: fixedDate,
                    isDeepIntegrated: true,
                    quickActionLabel: "聚焦终端"
                ),
                now: fixedDate
            )

            guard case .extensionAlert(let notice) = state.presentationMode else {
                XCTFail("Expected extensionAlert for \(item.0) -> \(item.1)")
                continue
            }
            XCTAssertEqual(notice.id, "completion:\(id)")
            XCTAssertEqual(notice.source, "agy CLI")
            XCTAssertEqual(notice.style, item.2)
            XCTAssertEqual(notice.priority, item.3)
            XCTAssertEqual(notice.badgeText, item.4)
            XCTAssertEqual(notice.title, item.1 == .error ? "agy CLI 执行异常" : "agy CLI 已完成任务")
            XCTAssertEqual(notice.body, item.1 == .error ? "Build failed" : "All tests passed")
            XCTAssertEqual(notice.actionLabel, "聚焦终端")
            XCTAssertEqual(notice.actionPayload, "focus-agent:\(id)")
            XCTAssertTrue(notice.autoExpand)
            XCTAssertEqual(state.extensionNotices.first, notice)
        }
    }

    func testCompletionAlertBodyFallbacksAndOptOutFlag() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/Users/dev/my-app"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "   ",
                workspacePath: "/Users/dev/my-app"
            ),
            now: fixedDate
        )
        if case .extensionAlert(let notice) = state.presentationMode {
            XCTAssertEqual(notice.body, "my-app 已完成本轮任务")
        } else {
            XCTFail("Expected extensionAlert with workspace fallback body")
        }

        state.collapseExtensionAlert(id: "completion:agy:ws")
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertEqual(state.extensionNotices.first?.id, "completion:agy:ws")

        state.upsertAgent(
            AgentInstance(
                id: "agy:no-ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:no-ws",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: ""
            ),
            now: fixedDate
        )
        if case .extensionAlert(let notice) = state.presentationMode {
            XCTAssertEqual(notice.body, "已完成本轮任务")
        } else {
            XCTFail("Expected extensionAlert with generic fallback body")
        }

        state.collapseExtensionAlert()
        state.upsertAgent(
            AgentInstance(
                id: "agy:suppressed",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:suppressed",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done"
            ),
            now: fixedDate,
            emitCompletionAlert: false
        )
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertNil(state.extensionNotices.first(where: { $0.id == "completion:agy:suppressed" }))
    }

    func testIdleOrCompletedToCompletedDoesNotTriggerAlert() {
        var state = IslandState()
        state.upsertAgent(makeAgent(id: "idle-bot", name: "Idle", company: .google, source: .agyCLI, status: .idle), now: fixedDate)
        state.upsertAgent(makeAgent(id: "idle-bot", name: "Idle", company: .google, source: .agyCLI, status: .completed), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        state.upsertAgent(makeAgent(id: "active-app", name: "Active App", company: .openai, source: .macApp, status: .active), now: fixedDate)
        state.upsertAgent(makeAgent(id: "active-app", name: "Active App", company: .openai, source: .macApp, status: .completed), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        state.upsertAgent(makeAgent(id: "active-err", name: "Active Err", company: .anthropic, source: .cliProcess, status: .active), now: fixedDate)
        state.upsertAgent(makeAgent(id: "active-err", name: "Active Err", company: .anthropic, source: .cliProcess, status: .error), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        state.upsertAgent(makeAgent(id: "active-idle", name: "Active Idle", company: .ollama, source: .cliProcess, status: .active), now: fixedDate)
        state.upsertAgent(makeAgent(id: "active-idle", name: "Active Idle", company: .ollama, source: .cliProcess, status: .idle), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        state.upsertAgent(makeAgent(id: "idle-bot", name: "Idle", company: .google, source: .agyCLI, status: .completed), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        state.upsertAgent(makeAgent(id: "new-done", name: "New Done", company: .google, source: .agyCLI, status: .completed), now: fixedDate)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)
    }

    @MainActor
    func testHasWorkingAgentTracksOnlyRunningAndThinking() {
        let store = IslandStore()
        XCTAssertFalse(store.state.hasWorkingAgent)
        XCTAssertFalse(store.hasWorkingAgent)

        store.upsertAgent(makeAgent(id: "app-1", name: "ChatGPT", company: .openai, source: .macApp, status: .active), now: fixedDate)
        store.upsertAgent(makeAgent(id: "wait-1", name: "agy", company: .google, source: .agyCLI, status: .waitingApproval), now: fixedDate)
        store.upsertAgent(makeAgent(id: "idle-1", name: "Idle", company: .ollama, source: .cliProcess, status: .idle), now: fixedDate)
        XCTAssertFalse(store.state.hasWorkingAgent)
        XCTAssertFalse(store.hasWorkingAgent)

        store.upsertAgent(makeAgent(id: "think-1", name: "agy CLI", company: .google, source: .agyCLI, status: .thinking), now: fixedDate)
        XCTAssertTrue(store.state.hasWorkingAgent)
        XCTAssertTrue(store.hasWorkingAgent)

        store.upsertAgent(makeAgent(id: "think-1", name: "agy CLI", company: .google, source: .agyCLI, status: .running), now: fixedDate)
        XCTAssertTrue(store.hasWorkingAgent)

        store.upsertAgent(makeAgent(id: "think-1", name: "agy CLI", company: .google, source: .agyCLI, status: .completed), now: fixedDate, emitCompletionAlert: false)
        XCTAssertFalse(store.hasWorkingAgent)
    }

    @MainActor
    func testInPlaceUpgradeDoesNotRefirePresentedCallback() {
        var presented: [ExtensionNotice] = []
        let store = IslandStore(
            extensionAutoDismissDuration: .seconds(10),
            onExtensionAlertPresented: { notice in
                presented.append(notice)
            }
        )

        store.upsertAgent(
            makeAgent(id: "agy:u1", name: "agy CLI", company: .google, source: .agyCLI, status: .running, isDeepIntegrated: true),
            now: fixedDate
        )
        store.upsertAgent(
            makeAgent(id: "agy:u1", name: "agy CLI", company: .google, source: .agyCLI, status: .completed, isDeepIntegrated: true),
            now: fixedDate
        )
        XCTAssertEqual(presented.count, 1)
        XCTAssertEqual(presented.first?.id, "completion:agy:u1")

        let richerNotice = ExtensionNotice(
            id: "completion:agy:u1",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "ai-dynamic-island · Implement completion alert",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate,
            actionLabel: "聚焦终端",
            actionPayload: "focus-agent:agy:u1"
        )
        var directState = IslandState()
        XCTAssertTrue(directState.pushExtensionNotice(richerNotice))
        XCTAssertFalse(directState.pushExtensionNotice(richerNotice))

        store.pushExtensionNotice(richerNotice)
        XCTAssertEqual(presented.count, 1)
        XCTAssertEqual(store.presentationMode, .extensionAlert(richerNotice))
        XCTAssertEqual(store.extensionNotices.count, 1)
        XCTAssertEqual(store.extensionNotices.first, richerNotice)
        store.cancelPendingTransitions()
    }

    @MainActor
    func testCompletionAlertDoesNotPreemptActiveApproval() {
        var presented: [ExtensionNotice] = []
        let store = IslandStore(
            extensionAutoDismissDuration: .seconds(10),
            onExtensionAlertPresented: { notice in
                presented.append(notice)
            }
        )

        store.upsertAgent(
            makeAgent(id: "agy:busy", name: "agy CLI", company: .google, source: .agyCLI, status: .running, isDeepIntegrated: true),
            now: fixedDate
        )
        let req = makeApproval(id: "req-lock")
        store.enqueueApproval(req, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: req.id)
        XCTAssertEqual(store.presentationMode, .approval(req))

        store.upsertAgent(
            makeAgent(id: "agy:busy", name: "agy CLI", company: .google, source: .agyCLI, status: .completed, isDeepIntegrated: true),
            now: fixedDate
        )
        XCTAssertEqual(store.presentationMode, .approval(req))
        XCTAssertTrue(presented.isEmpty)
        XCTAssertEqual(store.extensionNotices.first?.id, "completion:agy:busy")
        XCTAssertEqual(store.extensionNotices.first?.style, .completion)

        var blockedState = IslandState()
        blockedState.enqueueApproval(req, now: fixedDate)
        blockedState.advanceAlertPeekToApproval(requestID: req.id)
        let blockedNotice = ExtensionNotice(
            id: "completion:agy:blocked",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "repo · Done",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        XCTAssertFalse(blockedState.pushExtensionNotice(blockedNotice))
        XCTAssertEqual(blockedState.presentationMode, .approval(req))
        XCTAssertEqual(blockedState.extensionNotices.first, blockedNotice)
    }

    @MainActor
    func testExtensionAlertAutoDismissHoverPauseAndHistoryRetention() async {
        let store = IslandStore(extensionAutoDismissDuration: .milliseconds(80))
        let notice = ExtensionNotice(
            id: "completion:agy:timer",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "repo · Run tests",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )

        store.pushExtensionNotice(notice)
        XCTAssertEqual(store.presentationMode, .extensionAlert(notice))

        // Hover pauses auto-collapse
        store.setExtensionAlertHovered(true)
        XCTAssertTrue(store.isExtensionAlertHovered)
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(store.presentationMode, .extensionAlert(notice))

        // Unhover resumes auto-collapse while keeping notice in history
        store.setExtensionAlertHovered(false)
        XCTAssertFalse(store.isExtensionAlertHovered)
        try? await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.extensionNotices.first, notice)
    }

    @MainActor
    func testLeavingExtensionAlertCancelsTimerAndResetsHover() async {
        let store = IslandStore(extensionAutoDismissDuration: .milliseconds(60))
        let notice = ExtensionNotice(
            id: "completion:agy:hover-reset",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "repo · Done",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )

        store.pushExtensionNotice(notice)
        store.setExtensionAlertHovered(true)
        store.toggleExpanded()
        XCTAssertEqual(store.presentationMode, .expanded(.running))
        XCTAssertFalse(store.isExtensionAlertHovered)

        // Next alert should auto-dismiss normally because hover was reset
        let nextNotice = ExtensionNotice(
            id: "completion:agy:hover-reset-2",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "repo · Done 2",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        store.pushExtensionNotice(nextNotice)
        XCTAssertEqual(store.presentationMode, .extensionAlert(nextNotice))
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.extensionNotices.first, nextNotice)
    }

    func testVisibleRunningAgentsDeduplicatesFallbackAgyAgainstDeepSocketSessionByWorkspace() {
        var state = IslandState()
        let workspace = "/tmp/python-exe"

        let fallbackA = AgentInstance(
            id: "cli:agy:84605",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "python-exe · 终端会话",
            workspacePath: workspace,
            processIdentifier: 84605,
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(fallbackA, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["cli:agy:84605"])
        XCTAssertFalse(state.hasWorkingAgent)

        // Deep socket session in the same workspace supersedes the fallback row immediately.
        let deepWorking = AgentInstance(
            id: "agy:conv-python",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "python-exe · 正在思考",
            workspacePath: workspace + "/",
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(deepWorking, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["agy:conv-python"])
        XCTAssertTrue(state.hasWorkingAgent)

        // A second terminal in the same workspace still remains visible alongside the working one.
        let fallbackB = AgentInstance(
            id: "cli:agy:99999",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "python-exe · 终端会话",
            workspacePath: workspace,
            processIdentifier: 99999,
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(fallbackB, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.count, 2)
        XCTAssertEqual(state.visibleRunningAgents.first?.id, "agy:conv-python")

        // When the deep socket session finishes (Stop -> completed), both open terminals remain visible as active.
        var deepDone = deepWorking
        deepDone.status = .completed
        state.upsertAgent(deepDone, now: fixedDate)
        XCTAssertFalse(state.hasWorkingAgent)
        XCTAssertEqual(Set(state.visibleRunningAgents.map(\.id)), ["cli:agy:84605", "cli:agy:99999"])
    }

    func testUpsertAgentPreservesMetadataWhenOmittedAndUpdatesWhenProvided() {
        var state = IslandState()
        let initial = AgentInstance(
            id: "agy:session-meta",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "SessionStart",
            workspacePath: "/tmp/repo",
            processIdentifier: 4242,
            bundleIdentifier: "com.apple.Terminal",
            lastUpdated: fixedDate,
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(initial, now: fixedDate)

        // Hook event omitting workspacePath, processIdentifier, and bundleIdentifier keeps previous values.
        let omittedUpdate = AgentInstance(
            id: "agy:session-meta",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "PreInvocation",
            workspacePath: nil,
            processIdentifier: nil,
            bundleIdentifier: nil,
            lastUpdated: fixedDate.addingTimeInterval(1),
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(omittedUpdate, now: fixedDate.addingTimeInterval(1))
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.workspacePath, "/tmp/repo")
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.processIdentifier, 4242)
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.bundleIdentifier, "com.apple.Terminal")

        // Whitespace-only workspacePath and empty bundleIdentifier also inherit previous values.
        let blankUpdate = AgentInstance(
            id: "agy:session-meta",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "PostToolUse",
            workspacePath: "   ",
            processIdentifier: nil,
            bundleIdentifier: "  ",
            lastUpdated: fixedDate.addingTimeInterval(2),
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(blankUpdate, now: fixedDate.addingTimeInterval(2))
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.workspacePath, "/tmp/repo")
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.processIdentifier, 4242)
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.bundleIdentifier, "com.apple.Terminal")

        // Explicit non-empty values replace the stored metadata.
        let updated = AgentInstance(
            id: "agy:session-meta",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "PostInvocation",
            workspacePath: "/tmp/repo-next",
            processIdentifier: 9001,
            bundleIdentifier: "com.googlecode.iterm2",
            lastUpdated: fixedDate.addingTimeInterval(3),
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(updated, now: fixedDate.addingTimeInterval(3))
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.workspacePath, "/tmp/repo-next")
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.processIdentifier, 9001)
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.bundleIdentifier, "com.googlecode.iterm2")

        // Completion update omitting workspacePath and subtitle still uses inherited folder name in alert body.
        let completedWithoutPath = AgentInstance(
            id: "agy:session-meta",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .completed,
            subtitle: " ",
            workspacePath: nil,
            processIdentifier: nil,
            bundleIdentifier: nil,
            lastUpdated: fixedDate.addingTimeInterval(4),
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
        state.upsertAgent(completedWithoutPath, now: fixedDate.addingTimeInterval(4))
        XCTAssertEqual(state.allAgents["agy:session-meta"]?.workspacePath, "/tmp/repo-next")
        if case .extensionAlert(let notice) = state.presentationMode {
            XCTAssertEqual(notice.body, "repo-next 已完成本轮任务")
        } else {
            XCTFail("Expected completion extensionAlert")
        }
    }

    func testVisibleRunningAgentsUnscopedDeepAgySupersedesFallbackRows() {
        var state = IslandState()
        let fallbackA = AgentInstance(
            id: "cli:agy:1001",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "repo-a · 终端会话",
            workspacePath: "/tmp/repo-a",
            processIdentifier: 1001,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        let unscopedDeep = AgentInstance(
            id: "agy:late-attach",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "PreInvocation",
            workspacePath: nil,
            lastUpdated: fixedDate,
            isDeepIntegrated: true
        )

        // 1 fallback + 1 unscoped deep -> 1 visible row (deep row).
        state.upsertAgent(fallbackA, now: fixedDate)
        state.upsertAgent(unscopedDeep, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["agy:late-attach"])

        // 2 fallbacks + 1 unscoped deep -> 2 visible rows (deep row + 1 remaining fallback).
        let fallbackB = AgentInstance(
            id: "cli:agy:1002",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "repo-b · 终端会话",
            workspacePath: "/tmp/repo-b",
            processIdentifier: 1002,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        state.upsertAgent(fallbackB, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.count, 2)
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["agy:late-attach", "cli:agy:1002"])

        // Adding a scoped deep row for repo-b matches fallbackB in Stage 1, and unscopedDeep
        // matches fallbackA in Stage 2 -> only the 2 deep rows remain visible.
        let scopedDeepB = AgentInstance(
            id: "agy:scoped-b",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "Working",
            workspacePath: "/tmp/repo-b",
            lastUpdated: fixedDate,
            isDeepIntegrated: true
        )
        state.upsertAgent(scopedDeepB, now: fixedDate)
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["agy:late-attach", "agy:scoped-b"])

        // Once the deep sessions finish, both fallback terminals become visible again.
        var doneUnscoped = unscopedDeep
        doneUnscoped.status = .completed
        var doneScoped = scopedDeepB
        doneScoped.status = .completed
        state.upsertAgent(doneUnscoped, now: fixedDate, emitCompletionAlert: false)
        state.upsertAgent(doneScoped, now: fixedDate, emitCompletionAlert: false)
        XCTAssertEqual(Set(state.visibleRunningAgents.map(\.id)), ["cli:agy:1001", "cli:agy:1002"])
    }

    func testVisibleRunningAgentsSubdirectoryAndParentWorkspaceMatching() {
        // Deep session in subdirectory supersedes fallback process at parent repo root.
        var subdirState = IslandState()
        subdirState.upsertAgent(
            AgentInstance(
                id: "cli:agy:2001",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 2001,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        subdirState.upsertAgent(
            AgentInstance(
                id: "agy:subdir-session",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "PostToolUse",
                workspacePath: "/tmp/repo/subdir",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        XCTAssertEqual(subdirState.visibleRunningAgents.map(\.id), ["agy:subdir-session"])

        // Sibling directory sharing a string prefix does NOT match.
        subdirState.upsertAgent(
            AgentInstance(
                id: "cli:agy:2002",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-other",
                workspacePath: "/tmp/repo-other",
                processIdentifier: 2002,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        XCTAssertEqual(
            subdirState.visibleRunningAgents.map(\.id),
            ["agy:subdir-session", "cli:agy:2002"]
        )

        // Exact match takes priority over parent/child prefix match regardless of fallback sort order.
        var exactPriorityState = IslandState()
        exactPriorityState.upsertAgent(
            AgentInstance(
                id: "cli:agy:1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 1,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        exactPriorityState.upsertAgent(
            AgentInstance(
                id: "cli:agy:2",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "subdir",
                workspacePath: "/tmp/repo/subdir",
                processIdentifier: 2,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        exactPriorityState.upsertAgent(
            AgentInstance(
                id: "agy:exact-sub",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo/subdir",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        XCTAssertEqual(
            exactPriorityState.visibleRunningAgents.map(\.id),
            ["agy:exact-sub", "cli:agy:1"]
        )

        // Parent deep session supersedes child fallback row.
        var parentState = IslandState()
        parentState.upsertAgent(
            AgentInstance(
                id: "cli:agy:3001",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "subdir",
                workspacePath: "/tmp/repo/subdir",
                processIdentifier: 3001,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        parentState.upsertAgent(
            AgentInstance(
                id: "agy:parent-session",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        XCTAssertEqual(parentState.visibleRunningAgents.map(\.id), ["agy:parent-session"])
    }

    func testVisibleRunningAgentsCrossWorkspaceResumedDeepAgySupersedesFallback() {
        var state = IslandState()
        let fallback1 = AgentInstance(
            id: "cli:agy:7001",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "ai-dynamic-island · 终端会话",
            workspacePath: "/tmp/ai-dynamic-island",
            processIdentifier: 7001,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        let fallback2 = AgentInstance(
            id: "cli:agy:7002",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "ai-dynamic-island · 终端会话",
            workspacePath: "/tmp/ai-dynamic-island",
            processIdentifier: 7002,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        let resumedDeep = AgentInstance(
            id: "agy:resumed-python",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "python-exe · Working",
            workspacePath: "/tmp/python-exe",
            lastUpdated: fixedDate,
            isDeepIntegrated: true
        )

        state.upsertAgent(fallback1, now: fixedDate)
        state.upsertAgent(fallback2, now: fixedDate)
        state.upsertAgent(resumedDeep, now: fixedDate)

        // Stage 2 supersedes one fallback terminal with the unmatched cross-workspace deep session.
        XCTAssertEqual(state.visibleRunningAgents.count, 2)
        XCTAssertEqual(state.visibleRunningAgents.first?.id, "agy:resumed-python")
        XCTAssertEqual(state.visibleRunningAgents.map(\.id), ["agy:resumed-python", "cli:agy:7002"])

        // When the resumed deep session completes (Stop), both fallback terminals are visible again.
        var resumedDone = resumedDeep
        resumedDone.status = .completed
        state.upsertAgent(resumedDone, now: fixedDate, emitCompletionAlert: false)
        XCTAssertEqual(state.visibleRunningAgents.count, 2)
        XCTAssertEqual(Set(state.visibleRunningAgents.map(\.id)), ["cli:agy:7001", "cli:agy:7002"])

        // Stage 1a exact workspace match still takes precedence when distinct workspaces exist.
        var distinctState = IslandState()
        distinctState.upsertAgent(
            AgentInstance(
                id: "cli:agy:8001",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-a · 终端会话",
                workspacePath: "/tmp/repo-a",
                processIdentifier: 8001,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        distinctState.upsertAgent(
            AgentInstance(
                id: "cli:agy:8002",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-b · 终端会话",
                workspacePath: "/tmp/repo-b",
                processIdentifier: 8002,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        distinctState.upsertAgent(
            AgentInstance(
                id: "agy:scoped-b",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "repo-b · Working",
                workspacePath: "/tmp/repo-b",
                lastUpdated: fixedDate,
                isDeepIntegrated: true
            ),
            now: fixedDate
        )
        XCTAssertEqual(
            distinctState.visibleRunningAgents.map(\.id),
            ["agy:scoped-b", "cli:agy:8001"]
        )
    }

    @MainActor
    func testPruneOrphanedDeepAgySessions() {
        let now = fixedDate.addingTimeInterval(10)
        let staleDate = fixedDate
        let freshDate = now.addingTimeInterval(-2)

        func makeDeep(
            id: String,
            status: AgentRunStatus = .running,
            workspacePath: String? = "/tmp/repo",
            lastUpdated: Date = staleDate
        ) -> AgentInstance {
            AgentInstance(
                id: id,
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: status,
                subtitle: status.localizedLabel,
                workspacePath: workspacePath,
                lastUpdated: lastUpdated,
                isDeepIntegrated: true
            )
        }

        // Case 1: Empty fallback list prunes stale live deep sessions past graceInterval,
        // while keeping fresh, excluded, waitingApproval, non-live, and non-agy rows.
        var emptyFallbackState = IslandState()
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:stale-scoped", workspacePath: "/tmp/a"), now: staleDate)
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:stale-unscoped", workspacePath: nil), now: staleDate)
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:fresh", lastUpdated: freshDate), now: freshDate)
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:demo", workspacePath: "/tmp/demo"), now: staleDate)
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:waiting", status: .waitingApproval), now: staleDate)
        emptyFallbackState.upsertAgent(makeDeep(id: "agy:completed", status: .completed), now: staleDate)
        emptyFallbackState.upsertAgent(makeAgent(id: "mac:app", name: "ChatGPT", company: .openai, source: .macApp, status: .active), now: staleDate)

        emptyFallbackState.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [],
            excludingIDs: ["agy:demo"],
            now: now,
            graceInterval: 5.0
        )

        XCTAssertNil(emptyFallbackState.allAgents["agy:stale-scoped"])
        XCTAssertNil(emptyFallbackState.allAgents["agy:stale-unscoped"])
        XCTAssertNotNil(emptyFallbackState.allAgents["agy:fresh"])
        XCTAssertNotNil(emptyFallbackState.allAgents["agy:demo"])
        XCTAssertNotNil(emptyFallbackState.allAgents["agy:waiting"])
        XCTAssertNotNil(emptyFallbackState.allAgents["agy:completed"])
        XCTAssertNotNil(emptyFallbackState.allAgents["mac:app"])

        // Case 2: Non-empty fallback list does NOT falsely prune a stale deep session
        // from another workspace (e.g. cross-workspace resumed conversation).
        let fallbackIsland = AgentInstance(
            id: "cli:agy:5001",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "ai-dynamic-island",
            workspacePath: "/tmp/ai-dynamic-island",
            processIdentifier: 5001,
            lastUpdated: now,
            isDeepIntegrated: false
        )
        var crossWorkspaceState = IslandState()
        crossWorkspaceState.upsertAgent(makeDeep(id: "agy:exact", workspacePath: "/tmp/ai-dynamic-island"), now: staleDate)
        crossWorkspaceState.upsertAgent(makeDeep(id: "agy:resumed-other", workspacePath: "/tmp/python-exe"), now: staleDate)
        crossWorkspaceState.upsertAgent(makeDeep(id: "agy:unscoped", workspacePath: nil), now: staleDate)
        crossWorkspaceState.upsertAgent(makeDeep(id: "agy:waiting", status: .waitingApproval, workspacePath: "/tmp/python-exe"), now: staleDate)

        crossWorkspaceState.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [fallbackIsland],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0
        )

        XCTAssertNotNil(crossWorkspaceState.allAgents["agy:exact"])
        XCTAssertNotNil(crossWorkspaceState.allAgents["agy:resumed-other"])
        XCTAssertNotNil(crossWorkspaceState.allAgents["agy:unscoped"])
        XCTAssertNotNil(crossWorkspaceState.allAgents["agy:waiting"])

        // Case 3: IslandStore forwards pruneOrphanedDeepAgySessions to IslandState.
        let store = IslandStore()
        store.upsertAgent(makeDeep(id: "agy:store-orphan", workspacePath: "/tmp/gone"), now: staleDate)
        store.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0
        )
        XCTAssertNil(store.allAgents["agy:store-orphan"])
    }

    func testVisibleAgentTreeIdleAgyAndAgentViewAlwaysHaveSingleCurrentConversation() {
        var state = IslandState()
        state.upsertAgent(
            makeAgent(id: "desktop:gemini", name: "Gemini", company: .google, source: .macApp, status: .active),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:101",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-plain · 终端会话",
                workspacePath: "/tmp/repo-plain",
                processIdentifier: 101,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "1",
                    paneTitle: "agy-plain",
                    programTitle: "Fix notch animation",
                    programState: "idle"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:102",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-agentview · agentview 会话",
                workspacePath: "/tmp/repo-agentview",
                processIdentifier: 102,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "2",
                    paneTitle: "agy-view"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )

        let tree = state.visibleAgentTree
        XCTAssertEqual(tree.count, 3)
        let byID = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, $0) })

        let desktopNode = byID["desktop:gemini"]
        XCTAssertEqual(desktopNode?.conversations.count, 0)

        let plainNode = byID["cli:agy:101"]
        XCTAssertEqual(plainNode?.isAgentView, false)
        XCTAssertEqual(plainNode?.conversations.count, 1)
        XCTAssertEqual(plainNode?.conversations.first?.isCurrent, true)
        XCTAssertEqual(plainNode?.conversations.first?.status, .active)
        XCTAssertEqual(plainNode?.conversations.first?.title, "Fix notch animation")
        XCTAssertTrue(plainNode?.conversations.first?.subagents.isEmpty == true)

        let viewNode = byID["cli:agy:102"]
        XCTAssertEqual(viewNode?.isAgentView, true)
        XCTAssertEqual(viewNode?.conversations.count, 1)
        XCTAssertEqual(viewNode?.conversations.first?.isCurrent, true)
        XCTAssertEqual(viewNode?.conversations.first?.status, .active)
        XCTAssertEqual(viewNode?.conversations.first?.title, "repo-agentview")
    }

    @MainActor
    func testVisibleAgentTreeAgentViewSwitchingConcurrentWorkAndRollup() {
        let store = IslandStore()
        store.upsertAgent(
            makeAgent(id: "desktop:gemini", name: "Gemini", company: .google, source: .macApp, status: .active),
            now: fixedDate
        )
        store.upsertAgent(
            AgentInstance(
                id: "cli:agy:100",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "ai-dynamic-island · agentview 会话",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )

        // Conv A starts thinking, then switches to Conv B via SessionStart while Conv A runs in background.
        store.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "Thinking",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-A",
                conversationTitle: "Task A",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertEqual(store.visibleAgentTree.count, 2)
        XCTAssertEqual(store.visibleAgentTree.first(where: { $0.id == "cli:agy:100" })?.agent.status, .thinking)

        store.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running tool",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "conv-A",
                conversationTitle: "Task A",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        store.upsertAgent(
            AgentInstance(
                id: "agy:conv-B",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "SessionStart",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "conv-B",
                conversationTitle: "Task B",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(3)
        )

        // Conv A spawns 2 Level-3 subagents (1 hook-based, 1 probe-discovered).
        store.upsertAgent(
            AgentInstance(
                id: "agy:sub-hook",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Run tests",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(4),
                isDeepIntegrated: true,
                conversationID: "sub-hook",
                parentConversationID: "conv-A",
                conversationTitle: "Hook Subagent"
            ),
            now: fixedDate.addingTimeInterval(4)
        )
        store.syncDiscoveredSubagents(
            parentConversationID: "conv-A",
            subagents: [
                AgentSubagentNode(
                    id: "agy:sub-disc",
                    conversationID: "sub-disc",
                    parentConversationID: "conv-A",
                    title: "Discovered Subagent",
                    status: .running,
                    lastUpdated: fixedDate.addingTimeInterval(5)
                )
            ]
        )
        store.updateConversationMetadata(
            conversationID: "sub-disc",
            title: "Renamed Discovered Subagent",
            parentConversationID: "conv-A"
        )

        // Level-1 count stays constant at 2 (1 desktop + 1 real terminal).
        let tree = store.visibleAgentTree
        XCTAssertEqual(tree.count, 2)
        guard let root = tree.first(where: { $0.id == "cli:agy:100" }) else {
            return XCTFail("Expected cli:agy:100 root")
        }
        XCTAssertTrue(root.isAgentView)
        XCTAssertEqual(root.agent.status, .running)
        XCTAssertEqual(root.conversations.count, 2)

        XCTAssertEqual(root.conversations[0].conversationID, "conv-B")
        XCTAssertTrue(root.conversations[0].isCurrent)
        XCTAssertEqual(root.conversations[0].status, .active)
        XCTAssertTrue(root.conversations[0].subagents.isEmpty)

        XCTAssertEqual(root.conversations[1].conversationID, "conv-A")
        XCTAssertFalse(root.conversations[1].isCurrent)
        XCTAssertEqual(root.conversations[1].status, .running)
        XCTAssertEqual(
            Set(root.conversations[1].subagents.map(\.conversationID)),
            Set(["sub-hook", "sub-disc"])
        )
        XCTAssertEqual(
            root.conversations[1].subagents.first(where: { $0.conversationID == "sub-disc" })?.title,
            "Renamed Discovered Subagent"
        )

        // Subagent entering waitingApproval rolls up both Conv A and Level-1 root.
        store.upsertAgent(
            AgentInstance(
                id: "agy:sub-hook",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .waitingApproval,
                subtitle: "Needs approval",
                workspacePath: "/tmp/ai-dynamic-island",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(6),
                isDeepIntegrated: true,
                conversationID: "sub-hook",
                parentConversationID: "conv-A",
                conversationTitle: "Hook Subagent"
            ),
            now: fixedDate.addingTimeInterval(6)
        )
        let rollupRoot = store.visibleAgentTree.first(where: { $0.id == "cli:agy:100" })
        XCTAssertEqual(store.visibleAgentTree.count, 2)
        XCTAssertEqual(rollupRoot?.agent.status, .waitingApproval)
        XCTAssertEqual(rollupRoot?.conversations[1].status, .waitingApproval)
    }

    func testVisibleAgentTreeAutoRemovesCompletedSubagentsAndBackgroundConversations() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:100",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working A",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-A",
                conversationTitle: "Conv A",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-B",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "SessionStart",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "conv-B",
                conversationTitle: "Conv B",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-hook",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Hook sub",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "sub-hook",
                parentConversationID: "conv-A",
                conversationTitle: "Hook Sub"
            ),
            now: fixedDate.addingTimeInterval(3)
        )
        state.syncDiscoveredSubagents(
            parentConversationID: "conv-A",
            subagents: [
                AgentSubagentNode(
                    id: "agy:sub-disc",
                    conversationID: "sub-disc",
                    parentConversationID: "conv-A",
                    title: "Disc Sub",
                    status: .running,
                    lastUpdated: fixedDate.addingTimeInterval(4)
                )
            ]
        )

        // Hook subagent finishes -> disappears from Level 3, discovered subagent remains.
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-hook",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(5),
                isDeepIntegrated: true,
                conversationID: "sub-hook",
                parentConversationID: "conv-A"
            ),
            now: fixedDate.addingTimeInterval(5)
        )
        let afterHookDone = state.visibleAgentTree.first?.conversations.first(where: { $0.conversationID == "conv-A" })
        XCTAssertEqual(afterHookDone?.subagents.map(\.conversationID), ["sub-disc"])

        // Probe reports no active subagents -> discovered subagent disappears.
        state.syncDiscoveredSubagents(parentConversationID: "conv-A", subagents: [])
        let afterSyncEmpty = state.visibleAgentTree.first?.conversations.first(where: { $0.conversationID == "conv-A" })
        XCTAssertTrue(afterSyncEmpty?.subagents.isEmpty == true)

        // Background Conv A finishes via Stop/.completed -> disappears leaving only current Conv B.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done A",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(6),
                isDeepIntegrated: true,
                conversationID: "conv-A"
            ),
            now: fixedDate.addingTimeInterval(6),
            emitCompletionAlert: false
        )
        XCTAssertEqual(
            state.visibleAgentTree.first?.conversations.map(\.conversationID),
            ["conv-B"]
        )

        // Restart background Conv A with a discovered subagent, then interrupt it -> disappears again.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working again",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(7),
                isDeepIntegrated: true,
                conversationID: "conv-A"
            ),
            now: fixedDate.addingTimeInterval(7)
        )
        state.syncDiscoveredSubagents(
            parentConversationID: "conv-A",
            subagents: [
                AgentSubagentNode(
                    id: "agy:sub-stale",
                    conversationID: "sub-stale",
                    parentConversationID: "conv-A",
                    title: "Stale Sub",
                    status: .running,
                    lastUpdated: fixedDate.addingTimeInterval(7)
                )
            ]
        )
        XCTAssertTrue(state.markAgentInterrupted(id: "agy:conv-A", now: fixedDate.addingTimeInterval(8)))
        XCTAssertEqual(
            state.visibleAgentTree.first?.conversations.map(\.conversationID),
            ["conv-B"]
        )
        XCTAssertNil(state.discoveredSubagentsByParentID["conv-A"])

        // Current Conv B finishes -> stays in Level 2 as .active (idle).
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-B",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done B",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(9),
                isDeepIntegrated: true,
                conversationID: "conv-B"
            ),
            now: fixedDate.addingTimeInterval(9),
            emitCompletionAlert: false
        )
        let finalConvs = state.visibleAgentTree.first?.conversations ?? []
        XCTAssertEqual(finalConvs.count, 1)
        XCTAssertEqual(finalConvs.first?.conversationID, "conv-B")
        XCTAssertEqual(finalConvs.first?.isCurrent, true)
        XCTAssertEqual(finalConvs.first?.status, .active)
    }

    func testVisibleAgentTreeCrossPIDIsolationInSameWorkspace() {
        var state = IslandState()
        let term100 = TerminalSessionInfo(
            terminalApp: "Ghostty",
            multiplexer: "Zellij",
            multiplexerSession: "work",
            paneID: "0",
            paneTitle: "agy-100",
            tty: "ttys001",
            isSplitPane: true
        )
        let term200 = TerminalSessionInfo(
            terminalApp: "Ghostty",
            multiplexer: "Zellij",
            multiplexerSession: "work",
            paneID: "1",
            paneTitle: "agy-200",
            tty: "ttys002",
            isSplitPane: true
        )
        let fallback100 = AgentInstance(
            id: "cli:agy:100",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "shared-repo",
            workspacePath: "/tmp/shared-repo",
            processIdentifier: 100,
            terminalInfo: term100,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        let fallback200 = AgentInstance(
            id: "cli:agy:200",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "shared-repo",
            workspacePath: "/tmp/shared-repo",
            processIdentifier: 200,
            terminalInfo: term200,
            lastUpdated: fixedDate,
            isDeepIntegrated: false
        )
        state.upsertAgent(fallback100, now: fixedDate)
        state.upsertAgent(fallback200, now: fixedDate)

        state.upsertAgent(
            AgentInstance(
                id: "agy:pid100-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Conv A",
                workspacePath: "/tmp/shared-repo",
                processIdentifier: 100,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "pid100-A"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:pid100-B",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "Conv B",
                workspacePath: "/tmp/shared-repo",
                processIdentifier: 100,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "pid100-B"
            ),
            now: fixedDate.addingTimeInterval(2)
        )

        state.enrichDeepAgentTerminalInfo(from: [fallback100, fallback200])

        XCTAssertEqual(state.allAgents["agy:pid100-A"]?.terminalInfo?.paneID, "0")
        XCTAssertEqual(state.allAgents["agy:pid100-A"]?.terminalInfo?.paneTitle, "agy-100")
        XCTAssertEqual(state.allAgents["agy:pid100-B"]?.terminalInfo?.paneID, "0")
        XCTAssertEqual(state.allAgents["agy:pid100-B"]?.terminalInfo?.paneTitle, "agy-100")

        let tree = state.visibleAgentTree
        XCTAssertEqual(tree.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, $0) })

        XCTAssertEqual(byID["cli:agy:100"]?.agent.terminalInfo?.paneID, "0")
        XCTAssertEqual(byID["cli:agy:100"]?.conversations.count, 2)

        XCTAssertEqual(byID["cli:agy:200"]?.agent.terminalInfo?.paneID, "1")
        XCTAssertEqual(byID["cli:agy:200"]?.agent.terminalInfo?.paneTitle, "agy-200")
        XCTAssertEqual(byID["cli:agy:200"]?.conversations.count, 1)
    }

    func testPruneOrphanedDeepAgySessionsRespectsIsProcessAliveAndCleansHierarchyState() {
        let now = fixedDate.addingTimeInterval(10)
        let recent = now.addingTimeInterval(-2)

        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-500",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "SessionStart",
                workspacePath: "/tmp/repo",
                processIdentifier: 500,
                lastUpdated: recent,
                isDeepIntegrated: true,
                conversationID: "conv-500"
            ),
            now: recent
        )
        state.syncDiscoveredSubagents(
            parentConversationID: "conv-500",
            subagents: [
                AgentSubagentNode(
                    id: "agy:sub-500",
                    conversationID: "sub-500",
                    parentConversationID: "conv-500",
                    title: "Sub 500",
                    status: .running,
                    lastUpdated: recent
                )
            ]
        )

        XCTAssertEqual(state.currentConversationIDByPID[500], "conv-500")
        XCTAssertEqual(state.discoveredSubagentsByParentID["conv-500"]?.count, 1)

        // Alive process within graceInterval is NOT pruned.
        state.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0,
            isProcessAlive: { $0 == 500 }
        )
        XCTAssertNotNil(state.allAgents["agy:conv-500"])
        XCTAssertEqual(state.currentConversationIDByPID[500], "conv-500")
        XCTAssertEqual(state.discoveredSubagentsByParentID["conv-500"]?.count, 1)

        // Dead process IS pruned and cleans up tracking maps.
        state.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: [],
            excludingIDs: [],
            now: now,
            graceInterval: 5.0,
            isProcessAlive: { _ in false }
        )
        XCTAssertNil(state.allAgents["agy:conv-500"])
        XCTAssertNil(state.currentConversationIDByPID[500])
        XCTAssertNil(state.discoveredSubagentsByParentID["conv-500"])
    }

    func testPreferredExpandedHeightElasticBounds() {
        var state = IslandState()
        XCTAssertEqual(state.preferredExpandedHeight, 264)

        state.selectTab(.translate)
        XCTAssertEqual(state.preferredExpandedHeight, 264)
        state.selectTab(.unhandled)
        XCTAssertEqual(state.preferredExpandedHeight, 264)

        state.selectTab(.running)
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-1",
                workspacePath: "/tmp/repo-1",
                processIdentifier: 1,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        XCTAssertEqual(state.preferredExpandedHeight, 264)

        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:2",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo-2",
                workspacePath: "/tmp/repo-2",
                processIdentifier: 2,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        let twoTerminalsHeight = state.preferredExpandedHeight
        XCTAssertGreaterThanOrEqual(twoTerminalsHeight, 304)

        // Switching off .running always resets to 264.
        state.selectTab(.translate)
        XCTAssertEqual(state.preferredExpandedHeight, 264)
        state.selectTab(.running)

        // Expanding tree with extra conversations and subagents grows elastically up to 386.
        for idx in 1...3 {
            let convID = "conv-grow-\(idx)"
            state.upsertAgent(
                AgentInstance(
                    id: "agy:\(convID)",
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .running,
                    subtitle: "Working \(idx)",
                    workspacePath: "/tmp/repo-1",
                    processIdentifier: 1,
                    lastUpdated: fixedDate.addingTimeInterval(Double(idx)),
                    isDeepIntegrated: true,
                    conversationID: convID
                ),
                now: fixedDate.addingTimeInterval(Double(idx))
            )
            state.syncDiscoveredSubagents(
                parentConversationID: convID,
                subagents: (1...3).map { subIdx in
                    AgentSubagentNode(
                        id: "agy:\(convID)-sub-\(subIdx)",
                        conversationID: "\(convID)-sub-\(subIdx)",
                        parentConversationID: convID,
                        title: "Sub \(subIdx)",
                        status: .running,
                        lastUpdated: fixedDate.addingTimeInterval(Double(idx))
                    )
                }
            )
        }
        XCTAssertGreaterThan(state.preferredExpandedHeight, twoTerminalsHeight)
        XCTAssertEqual(state.preferredExpandedHeight, 386)
    }

    func testSubagentCompletionDoesNotEmitTopLevelAlert() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:parent-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Parent working",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "parent-1"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Sub working",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "sub-1",
                parentConversationID: "parent-1"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Sub done",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "sub-1",
                parentConversationID: "parent-1"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)

        // Error transition on subagent also suppresses top-level alert.
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Sub retry",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "sub-1",
                parentConversationID: "parent-1"
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .error,
                subtitle: "Sub error",
                workspacePath: "/tmp/repo",
                processIdentifier: 100,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "sub-1",
                parentConversationID: "parent-1"
            ),
            now: fixedDate.addingTimeInterval(3)
        )
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertTrue(state.extensionNotices.isEmpty)
    }

    func testVisibleAgentTreeSharedServerMatchesByProgramTitleAndProgramState() {
        // Subcase 1: programTitle match locks shared-server conversation onto agy 1 (higher PID) instead of idle agy 2.
        var titleState = IslandState()
        let idleFallback = AgentInstance(
            id: "cli:agy:14551",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .active,
            subtitle: "repo · 终端会话",
            workspacePath: "/tmp/repo",
            processIdentifier: 14551,
            terminalInfo: TerminalSessionInfo(
                multiplexer: "Zellij",
                multiplexerSession: "work",
                paneID: "2",
                paneTitle: "agy 2",
                programTitle: "Idle helper",
                programState: "Idle"
            ),
            lastUpdated: fixedDate,
            isDeepIntegrated: false,
            isAgentViewSession: false
        )
        let workingAgentView = AgentInstance(
            id: "cli:agy:31555",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "repo · agentview 会话",
            workspacePath: "/tmp/repo",
            processIdentifier: 31555,
            terminalInfo: TerminalSessionInfo(
                multiplexer: "Zellij",
                multiplexerSession: "work",
                paneID: "1",
                paneTitle: "agy 1",
                programTitle: "Refactor tree hierarchy",
                programState: "Working"
            ),
            lastUpdated: fixedDate,
            isDeepIntegrated: false,
            isAgentViewSession: true
        )
        titleState.upsertAgent(idleFallback, now: fixedDate)
        titleState.upsertAgent(workingAgentView, now: fixedDate)
        titleState.upsertAgent(
            AgentInstance(
                id: "agy:shared-title",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "PreToolUse",
                workspacePath: "/tmp/repo-other",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "shared-title",
                conversationTitle: "Refactor tree hierarchy"
            ),
            now: fixedDate.addingTimeInterval(1)
        )

        let titleTree = Dictionary(uniqueKeysWithValues: titleState.visibleAgentTree.map { ($0.id, $0) })
        XCTAssertEqual(titleTree.count, 2)
        XCTAssertEqual(titleTree["cli:agy:31555"]?.agent.status, .running)
        XCTAssertEqual(titleTree["cli:agy:31555"]?.conversations.map(\.conversationID), ["shared-title"])
        XCTAssertEqual(titleTree["cli:agy:14551"]?.agent.status, .active)
        XCTAssertEqual(titleTree["cli:agy:14551"]?.conversations.first?.title, "Idle helper")

        // Subcase 2: Without conversation title yet, programState == "Working" disambiguates agy 1 from idle agy 2.
        var stateMatch = IslandState()
        stateMatch.upsertAgent(idleFallback, now: fixedDate)
        stateMatch.upsertAgent(workingAgentView, now: fixedDate)
        stateMatch.upsertAgent(
            AgentInstance(
                id: "agy:shared-untitled",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "PreToolUse",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "shared-untitled",
                conversationTitle: nil
            ),
            now: fixedDate.addingTimeInterval(1)
        )

        let stateTree = Dictionary(uniqueKeysWithValues: stateMatch.visibleAgentTree.map { ($0.id, $0) })
        XCTAssertEqual(stateTree.count, 2)
        XCTAssertEqual(stateTree["cli:agy:31555"]?.agent.status, .running)
        XCTAssertEqual(stateTree["cli:agy:31555"]?.conversations.count, 1)
        XCTAssertEqual(stateTree["cli:agy:31555"]?.conversations.first?.conversationID, "shared-untitled")
        XCTAssertEqual(stateTree["cli:agy:31555"]?.conversations.first?.isCurrent, true)
        XCTAssertEqual(stateTree["cli:agy:14551"]?.agent.status, .active)
        XCTAssertEqual(stateTree["cli:agy:14551"]?.conversations.first?.title, "Idle helper")

        // Subcase 3: Truncated programTitle (>= 8 chars prefix match) still locks onto agy 1.
        var prefixState = IslandState()
        var truncatedView = workingAgentView
        truncatedView.terminalInfo?.programTitle = "Refactor tree hi"
        prefixState.upsertAgent(idleFallback, now: fixedDate)
        prefixState.upsertAgent(truncatedView, now: fixedDate)
        prefixState.upsertAgent(
            AgentInstance(
                id: "agy:shared-prefix",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "PreToolUse",
                workspacePath: "/tmp/repo-other",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "shared-prefix",
                conversationTitle: "Refactor tree hierarchy and synthesis"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        let prefixTree = Dictionary(uniqueKeysWithValues: prefixState.visibleAgentTree.map { ($0.id, $0) })
        XCTAssertEqual(prefixTree["cli:agy:31555"]?.conversations.map(\.conversationID), ["shared-prefix"])
        XCTAssertEqual(prefixTree["cli:agy:14551"]?.agent.status, .active)
    }

    func testVisibleAgentTreeSharedServerAgentViewSwitchAwaySynthesizesCurrentIdle() {
        var state = IslandState()
        state.upsertAgent(
            makeAgent(id: "desktop:gemini", name: "Gemini", company: .google, source: .macApp, status: .active),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:14551",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 14551,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "2",
                    paneTitle: "agy 2",
                    programTitle: "Other chat",
                    programState: "Idle"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:31555",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · agentview 会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 31555,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "1",
                    paneTitle: "agy 1",
                    programTitle: "Conv B",
                    programState: "Idle"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )

        // Shared-server Conv A keeps working while agentview is switched to idle Conv B.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-A",
                conversationTitle: "Conv A"
            ),
            now: fixedDate.addingTimeInterval(1)
        )

        let tree = state.visibleAgentTree
        XCTAssertEqual(tree.count, 3)
        let byID = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, $0) })

        guard let viewNode = byID["cli:agy:31555"] else {
            return XCTFail("Expected cli:agy:31555 root")
        }
        XCTAssertEqual(viewNode.agent.status, .running)
        XCTAssertEqual(viewNode.conversations.count, 2)
        XCTAssertEqual(viewNode.conversations[0].title, "Conv B")
        XCTAssertTrue(viewNode.conversations[0].isCurrent)
        XCTAssertEqual(viewNode.conversations[0].status, .active)
        XCTAssertEqual(viewNode.conversations[1].conversationID, "conv-A")
        XCTAssertEqual(viewNode.conversations[1].title, "Conv A")
        XCTAssertFalse(viewNode.conversations[1].isCurrent)
        XCTAssertEqual(viewNode.conversations[1].status, .running)

        XCTAssertEqual(byID["cli:agy:14551"]?.agent.status, .active)
        XCTAssertEqual(byID["cli:agy:14551"]?.conversations.count, 1)
        XCTAssertEqual(byID["cli:agy:14551"]?.conversations.first?.title, "Other chat")

        // When Conv A finishes, only idle Conv B remains under agy 1.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-A",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "conv-A",
                conversationTitle: "Conv A"
            ),
            now: fixedDate.addingTimeInterval(2),
            emitCompletionAlert: false
        )

        let afterDoneTree = state.visibleAgentTree
        XCTAssertEqual(afterDoneTree.count, 3)
        let afterDoneView = afterDoneTree.first(where: { $0.id == "cli:agy:31555" })
        XCTAssertEqual(afterDoneView?.agent.status, .active)
        XCTAssertEqual(afterDoneView?.conversations.count, 1)
        XCTAssertEqual(afterDoneView?.conversations.first?.title, "Conv B")
        XCTAssertTrue(afterDoneView?.conversations.first?.isCurrent == true)
        XCTAssertEqual(afterDoneView?.conversations.first?.status, .active)
    }

    func testVisibleAgentTreeMultipleSharedServerConversationsAttachToAgentViewWithoutPhantomRoots() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:14551",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 14551,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "2",
                    paneTitle: "agy 2",
                    programTitle: "Idle terminal",
                    programState: "Idle"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: false
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:31555",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "repo · agentview 会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 31555,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "1",
                    paneTitle: "agy 1",
                    programTitle: "Task Alpha",
                    programState: "Working"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )

        state.upsertAgent(
            AgentInstance(
                id: "agy:alpha",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "alpha",
                conversationTitle: "Task Alpha"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:beta",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Working",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "beta",
                conversationTitle: "Task Beta"
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:gamma",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "Thinking",
                workspacePath: "/tmp/other-repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "gamma",
                conversationTitle: "Task Gamma"
            ),
            now: fixedDate.addingTimeInterval(3)
        )

        let tree = state.visibleAgentTree
        XCTAssertEqual(tree.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, $0) })

        guard let viewNode = byID["cli:agy:31555"] else {
            return XCTFail("Expected cli:agy:31555 root")
        }
        XCTAssertEqual(viewNode.agent.status, .running)
        XCTAssertEqual(viewNode.conversations.count, 3)
        // programTitle match marks Task Alpha as current even though Task Gamma is newer.
        XCTAssertEqual(viewNode.conversations.first?.conversationID, "alpha")
        XCTAssertTrue(viewNode.conversations.first?.isCurrent == true)
        XCTAssertEqual(
            Set(viewNode.conversations.dropFirst().compactMap(\.conversationID)),
            Set(["beta", "gamma"])
        )
        XCTAssertTrue(viewNode.conversations.dropFirst().allSatisfy { !$0.isCurrent })

        // Idle agy 2 stays completely untouched.
        XCTAssertEqual(byID["cli:agy:14551"]?.agent.status, .active)
        XCTAssertEqual(byID["cli:agy:14551"]?.conversations.count, 1)
        XCTAssertEqual(byID["cli:agy:14551"]?.conversations.first?.title, "Idle terminal")

        // Single agentview fallback with multiple working conversations also stays at 1 root.
        var singleState = IslandState()
        singleState.upsertAgent(
            AgentInstance(
                id: "cli:agy:31555",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "repo · agentview 会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 31555,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "1",
                    paneTitle: "agy 1",
                    programTitle: "Task Alpha",
                    programState: "Working"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        for (id, title) in [("c1", "Task Alpha"), ("c2", "Task Two"), ("c3", "Task Three")] {
            singleState.upsertAgent(
                AgentInstance(
                    id: "agy:\(id)",
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .running,
                    subtitle: "Working",
                    workspacePath: "/tmp/repo",
                    processIdentifier: nil,
                    terminalInfo: nil,
                    lastUpdated: fixedDate.addingTimeInterval(1),
                    isDeepIntegrated: true,
                    conversationID: id,
                    conversationTitle: title
                ),
                now: fixedDate.addingTimeInterval(1)
            )
        }
        XCTAssertEqual(singleState.visibleAgentTree.count, 1)
        XCTAssertEqual(singleState.visibleAgentTree.first?.conversations.count, 3)
        XCTAssertEqual(singleState.visibleAgentTree.first?.conversations.first?.conversationID, "c1")
    }

    func testConversationTitlePrecedenceAndProtectionAgainstRawPrompt() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:200",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · agentview 会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 200,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "main",
                    paneID: "1",
                    paneTitle: "agy 1",
                    programTitle: "[ai-dynamic-island] fix agent treeview",
                    programState: "Working"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )

        // Hook upsert with raw chat prompt must NOT pollute conversationTitleByID.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-title-test",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "PreInvocation",
                workspacePath: "/tmp/repo",
                processIdentifier: 200,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-title-test",
                conversationTitle: "方案b",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertNil(state.conversationTitleByID["conv-title-test"])
        // programTitle beats raw entry.conversationTitle.
        XCTAssertEqual(
            state.visibleAgentTree.first?.conversations.first?.title,
            "[ai-dynamic-island] fix agent treeview"
        )

        // Official GetConversation title beats both programTitle and entry.conversationTitle.
        state.updateConversationMetadata(
            conversationID: "conv-title-test",
            title: "[ai-dynamic-island] official title",
            parentConversationID: nil
        )
        XCTAssertEqual(state.conversationTitleByID["conv-title-test"], "[ai-dynamic-island] official title")
        XCTAssertEqual(
            state.visibleAgentTree.first?.conversations.first?.title,
            "[ai-dynamic-island] official title"
        )

        // Subsequent hook upsert with raw prompt must NOT overwrite conversationTitleByID.
        state.upsertAgent(
            AgentInstance(
                id: "agy:conv-title-test",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "PostToolUse",
                workspacePath: "/tmp/repo",
                processIdentifier: 200,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "conv-title-test",
                conversationTitle: "在空闲时候显示对话名字",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(2)
        )
        XCTAssertEqual(state.conversationTitleByID["conv-title-test"], "[ai-dynamic-island] official title")
        XCTAssertEqual(
            state.visibleAgentTree.first?.conversations.first?.title,
            "[ai-dynamic-island] official title"
        )

        // Without programTitle or official title, entry.conversationTitle is still used as fallback.
        var fallbackState = IslandState()
        fallbackState.upsertAgent(
            AgentInstance(
                id: "cli:agy:201",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 201,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        fallbackState.upsertAgent(
            AgentInstance(
                id: "agy:conv-entry-only",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "PreInvocation",
                workspacePath: "/tmp/repo",
                processIdentifier: 201,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-entry-only",
                conversationTitle: "临时用户输入"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertNil(fallbackState.conversationTitleByID["conv-entry-only"])
        XCTAssertEqual(
            fallbackState.visibleAgentTree.first?.conversations.first?.title,
            "临时用户输入"
        )
    }

    func testIdleTerminalConversationTitleAndCleanSubtitleAfterStop() {
        // Subcase A: Zellij idle terminal after Stop (shared server, dedupedDeepByKey empty) displays programTitle.
        var zellijState = IslandState()
        zellijState.upsertAgent(
            AgentInstance(
                id: "cli:agy:301",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 301,
                terminalInfo: TerminalSessionInfo(
                    multiplexer: "Zellij",
                    multiplexerSession: "work",
                    paneID: "1",
                    paneTitle: "agy 1",
                    programTitle: "[agy-harness] learn,loop optimization",
                    programState: "Idle"
                ),
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        zellijState.upsertAgent(
            AgentInstance(
                id: "agy:shared-done",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "shared-done",
                conversationTitle: "方案b"
            ),
            now: fixedDate.addingTimeInterval(1),
            emitCompletionAlert: false
        )
        let zellijNode = zellijState.visibleAgentTree.first
        XCTAssertEqual(zellijNode?.agent.subtitle, "repo · 终端会话")
        XCTAssertEqual(zellijNode?.conversations.first?.title, "[agy-harness] learn,loop optimization")
        XCTAssertNil(zellijNode?.conversations.first?.subtitle)

        // Subcase B: Non-Zellij idle terminal (programTitle nil) after Stop falls back to official conversationTitleByID.
        var nonZellijState = IslandState()
        nonZellijState.upsertAgent(
            AgentInstance(
                id: "cli:agy:302",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/unique-repo",
                processIdentifier: 302,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        nonZellijState.upsertAgent(
            AgentInstance(
                id: "agy:non-zellij-old",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/unique-repo",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "non-zellij-old",
                conversationTitle: "旧问题"
            ),
            now: fixedDate.addingTimeInterval(1),
            emitCompletionAlert: false
        )
        nonZellijState.updateConversationMetadata(
            conversationID: "non-zellij-old",
            title: "[unique-repo] older official",
            parentConversationID: nil
        )
        nonZellijState.upsertAgent(
            AgentInstance(
                id: "agy:non-zellij-latest",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/unique-repo",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "non-zellij-latest",
                conversationTitle: "方案b"
            ),
            now: fixedDate.addingTimeInterval(2),
            emitCompletionAlert: false
        )
        nonZellijState.updateConversationMetadata(
            conversationID: "non-zellij-latest",
            title: "[unique-repo] latest official",
            parentConversationID: nil
        )
        // Entry with raw prompt only and no official conversationTitleByID must be skipped.
        nonZellijState.upsertAgent(
            AgentInstance(
                id: "agy:non-zellij-unofficial",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/unique-repo",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "non-zellij-unofficial",
                conversationTitle: "在空闲时候显示对话名字"
            ),
            now: fixedDate.addingTimeInterval(3),
            emitCompletionAlert: false
        )
        let nonZellijNode = nonZellijState.visibleAgentTree.first
        XCTAssertEqual(nonZellijNode?.agent.subtitle, "repo · 终端会话")
        XCTAssertEqual(nonZellijNode?.conversations.first?.title, "[unique-repo] latest official")

        // Subcase C: Interactive idle/stopped terminals in the same workspace stay isolated by PID.
        var multiState = IslandState()
        multiState.upsertAgent(
            AgentInstance(
                id: "cli:agy:401",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "shared · agentview 会话",
                workspacePath: "/tmp/shared",
                processIdentifier: 401,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        multiState.upsertAgent(
            AgentInstance(
                id: "cli:agy:402",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "shared · 终端会话",
                workspacePath: "/tmp/shared",
                processIdentifier: 402,
                lastUpdated: fixedDate,
                isDeepIntegrated: false
            ),
            now: fixedDate
        )
        multiState.upsertAgent(
            AgentInstance(
                id: "agy:pid-401-conv",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/shared",
                processIdentifier: 401,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "pid-401-conv",
                conversationTitle: "方案b",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(1),
            emitCompletionAlert: false
        )
        multiState.updateConversationMetadata(
            conversationID: "pid-401-conv",
            title: "[shared] terminal 401 official",
            parentConversationID: nil
        )
        multiState.upsertAgent(
            AgentInstance(
                id: "agy:nil-pid-shared",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/shared",
                processIdentifier: nil,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "nil-pid-shared"
            ),
            now: fixedDate.addingTimeInterval(2),
            emitCompletionAlert: false
        )
        multiState.updateConversationMetadata(
            conversationID: "nil-pid-shared",
            title: "[shared] ambiguous nil-pid",
            parentConversationID: nil
        )
        let multiByID = Dictionary(uniqueKeysWithValues: multiState.visibleAgentTree.map { ($0.id, $0) })
        XCTAssertEqual(multiByID["cli:agy:401"]?.conversations.first?.title, "[shared] terminal 401 official")
        XCTAssertEqual(multiByID["cli:agy:402"]?.conversations.first?.title, "shared")

        // Subcase D: Attached idle deep entry with NO_TOOL_CALL / generic stop codes keeps Level 1 & Level 2 clean.
        var attachedState = IslandState()
        attachedState.upsertAgent(
            AgentInstance(
                id: "cli:agy:501",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "demo · agentview 会话",
                workspacePath: "/tmp/demo",
                processIdentifier: 501,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        attachedState.upsertAgent(
            AgentInstance(
                id: "agy:attached-stop",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "会话已启动",
                workspacePath: "/tmp/demo",
                processIdentifier: 501,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "attached-stop",
                conversationTitle: "方案b",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        attachedState.upsertAgent(
            AgentInstance(
                id: "agy:attached-stop",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "NO_TOOL_CALL",
                workspacePath: "/tmp/demo",
                processIdentifier: 501,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "attached-stop",
                conversationTitle: "方案b",
                isAgentViewSession: true
            ),
            now: fixedDate.addingTimeInterval(2),
            emitCompletionAlert: false
        )
        attachedState.updateConversationMetadata(
            conversationID: "attached-stop",
            title: "[demo] real idle conversation",
            parentConversationID: nil
        )
        let attachedNode = attachedState.visibleAgentTree.first
        XCTAssertEqual(attachedNode?.agent.subtitle, "demo · agentview 会话")
        XCTAssertEqual(attachedNode?.conversations.first?.title, "[demo] real idle conversation")
        XCTAssertNil(attachedNode?.conversations.first?.subtitle)

        // Subcase E: Generic termination subtitles ("NO_TOOL_CALL", "会话已结束", "会话已启动", "已中断") never become titles.
        for genericSub in ["NO_TOOL_CALL", "会话已结束", "会话已启动", "已中断"] {
            var genState = IslandState()
            genState.upsertAgent(
                AgentInstance(
                    id: "cli:agy:601",
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .active,
                    subtitle: "demo · agentview 会话",
                    workspacePath: "/tmp/demo",
                    processIdentifier: 601,
                    lastUpdated: fixedDate,
                    isDeepIntegrated: false,
                    isAgentViewSession: true
                ),
                now: fixedDate
            )
            genState.upsertAgent(
                AgentInstance(
                    id: "agy:abcdef123456",
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .active,
                    subtitle: genericSub,
                    workspacePath: "/tmp/demo",
                    processIdentifier: 601,
                    lastUpdated: fixedDate.addingTimeInterval(1),
                    isDeepIntegrated: true,
                    conversationID: "abcdef123456",
                    conversationTitle: nil,
                    isAgentViewSession: true
                ),
                now: fixedDate.addingTimeInterval(1)
            )
            let node = genState.visibleAgentTree.first
            XCTAssertEqual(node?.agent.subtitle, "demo · agentview 会话", "Expected clean fallback subtitle for \(genericSub)")
            XCTAssertEqual(node?.conversations.first?.title, "abcdef12", "Unexpected generic title for \(genericSub)")
            XCTAssertNil(node?.conversations.first?.subtitle, "Expected nil Level-2 subtitle for \(genericSub)")
        }
    }

    func testIntermediateStopPreservesSubagentsAndInFlightToolsThenFinalStopAlerts() {
        var state = IslandState()
        state.upsertAgent(
            AgentInstance(
                id: "agy:main",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "Thinking",
                workspacePath: "/tmp/repo",
                processIdentifier: 700,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "conv-main"
            ),
            now: fixedDate
        )
        state.upsertAgent(
            AgentInstance(
                id: "agy:hook-sub",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Subagent running",
                workspacePath: "/tmp/repo",
                processIdentifier: 700,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "conv-hook-sub",
                parentConversationID: "conv-main"
            ),
            now: fixedDate
        )
        state.syncDiscoveredSubagents(
            parentConversationID: "conv-main",
            subagents: [
                AgentSubagentNode(
                    id: "agy:ls-sub",
                    conversationID: "conv-ls-sub",
                    parentConversationID: "conv-main",
                    title: "LS Sub",
                    status: .running,
                    lastUpdated: fixedDate
                )
            ]
        )
        state.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tool-mid-1",
                agentID: "agy:main",
                agentName: "agy CLI",
                company: .google,
                conversationID: "conv-main",
                toolName: "run_command",
                preview: "swift test",
                phase: .started,
                isCommandTool: true,
                timestamp: fixedDate
            )
        )

        // Intermediate Stop keeping status .running after .thinking preserves subagents and tools.
        state.upsertAgent(
            AgentInstance(
                id: "agy:main",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Waiting for subagent",
                workspacePath: "/tmp/repo",
                processIdentifier: 700,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-main"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        // Second intermediate Stop keeping status .running after .running also stays quiet.
        state.upsertAgent(
            AgentInstance(
                id: "agy:main",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Still waiting",
                workspacePath: "/tmp/repo",
                processIdentifier: 700,
                lastUpdated: fixedDate.addingTimeInterval(2),
                isDeepIntegrated: true,
                conversationID: "conv-main"
            ),
            now: fixedDate.addingTimeInterval(2)
        )

        XCTAssertEqual(state.allAgents["agy:hook-sub"]?.status, .running)
        XCTAssertEqual(state.discoveredSubagentsByParentID["conv-main"]?.count, 1)
        XCTAssertEqual(state.inFlightTools.count, 1)
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Final Stop (.completed) cleans up hierarchy/tools and emits the single real completion alert.
        state.upsertAgent(
            AgentInstance(
                id: "agy:main",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "All done",
                workspacePath: "/tmp/repo",
                processIdentifier: 700,
                lastUpdated: fixedDate.addingTimeInterval(3),
                isDeepIntegrated: true,
                conversationID: "conv-main"
            ),
            now: fixedDate.addingTimeInterval(3)
        )

        XCTAssertEqual(state.allAgents["agy:hook-sub"]?.status, .idle)
        XCTAssertNil(state.discoveredSubagentsByParentID["conv-main"])
        XCTAssertTrue(state.inFlightTools.isEmpty)
        XCTAssertEqual(state.extensionNotices.count, 1)
        XCTAssertEqual(state.extensionNotices.first?.id, "completion:agy:main")
        guard case .extensionAlert(let notice) = state.presentationMode else {
            return XCTFail("Expected extensionAlert on final completion")
        }
        XCTAssertEqual(notice.id, "completion:agy:main")
        XCTAssertEqual(notice.style, .completion)
    }

    func testPushExtensionNoticeDropsSubagentCompletionNotices() {
        var state = IslandState()
        // Subagent initially inserted without parentConversationID (simulating missing env var in HookBridgeMain).
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .completed,
                subtitle: "Done",
                workspacePath: "/tmp/repo",
                processIdentifier: 701,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "sub-1"
            ),
            now: fixedDate,
            emitCompletionAlert: false
        )
        // LS probe populates parentConversationID afterwards.
        state.updateConversationMetadata(
            conversationID: "sub-1",
            title: "Worker Subagent",
            parentConversationID: "parent-1"
        )
        XCTAssertTrue(state.allAgents["agy:sub-1"]?.isSubagent == true)

        let completionNotice = ExtensionNotice(
            id: "completion:agy:sub-1",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "Subagent finished",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        let errorNotice = ExtensionNotice(
            id: "completion:agy:sub-1",
            source: "agy CLI",
            title: "agy CLI 执行异常",
            body: "Subagent failed",
            badgeText: "执行异常",
            company: .google,
            priority: .urgent,
            style: .error,
            autoExpand: true,
            createdAt: fixedDate
        )

        XCTAssertFalse(state.pushExtensionNotice(completionNotice))
        XCTAssertFalse(state.pushExtensionNotice(errorNotice))
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Direct subagent with parentConversationID already set behaves identically.
        state.upsertAgent(
            AgentInstance(
                id: "agy:sub-2",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .error,
                subtitle: "Failed",
                workspacePath: "/tmp/repo",
                processIdentifier: 701,
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "sub-2",
                parentConversationID: "parent-1"
            ),
            now: fixedDate
        )
        let directCompletion = ExtensionNotice(
            id: "completion:agy:sub-2",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "Direct subagent finished",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        let directError = ExtensionNotice(
            id: "completion:agy:sub-2",
            source: "agy CLI",
            title: "agy CLI 执行异常",
            body: "Direct subagent failed",
            badgeText: "执行异常",
            company: .google,
            priority: .urgent,
            style: .error,
            autoExpand: true,
            createdAt: fixedDate
        )

        XCTAssertFalse(state.pushExtensionNotice(directCompletion))
        XCTAssertFalse(state.pushExtensionNotice(directError))
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)
    }

    func testPushExtensionNoticeDropsStaleCompletionWhileWorkingButAllowsErrorAndFinalCompletion() {
        var state = IslandState()
        let completionNotice = ExtensionNotice(
            id: "completion:agy:main-1",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "Stale completion",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        let errorNotice = ExtensionNotice(
            id: "completion:agy:main-1",
            source: "agy CLI",
            title: "agy CLI 执行异常",
            body: "Real error",
            badgeText: "执行异常",
            company: .google,
            priority: .urgent,
            style: .error,
            autoExpand: true,
            createdAt: fixedDate
        )

        // While .running, .completion is dropped while .error passes through.
        state.upsertAgent(
            makeAgent(id: "agy:main-1", name: "agy CLI", company: .google, source: .agyCLI, status: .running, isDeepIntegrated: true),
            now: fixedDate
        )
        XCTAssertFalse(state.pushExtensionNotice(completionNotice))
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        XCTAssertTrue(state.pushExtensionNotice(errorNotice))
        XCTAssertEqual(state.extensionNotices, [errorNotice])
        XCTAssertEqual(state.presentationMode, .extensionAlert(errorNotice))
        state.dismissExtensionNotice(id: errorNotice.id)

        // While .thinking, .completion is also dropped while .error passes through.
        state.upsertAgent(
            makeAgent(id: "agy:main-1", name: "agy CLI", company: .google, source: .agyCLI, status: .thinking, isDeepIntegrated: true),
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertFalse(state.pushExtensionNotice(completionNotice))
        XCTAssertTrue(state.extensionNotices.isEmpty)
        XCTAssertEqual(state.presentationMode, .collapsed)

        XCTAssertTrue(state.pushExtensionNotice(errorNotice))
        XCTAssertEqual(state.extensionNotices, [errorNotice])
        XCTAssertEqual(state.presentationMode, .extensionAlert(errorNotice))
        state.dismissExtensionNotice(id: errorNotice.id)

        // Once .completed, .completion passes through normally.
        state.upsertAgent(
            makeAgent(id: "agy:main-1", name: "agy CLI", company: .google, source: .agyCLI, status: .completed, isDeepIntegrated: true),
            now: fixedDate.addingTimeInterval(2),
            emitCompletionAlert: false
        )
        XCTAssertTrue(state.pushExtensionNotice(completionNotice))
        XCTAssertEqual(state.extensionNotices, [completionNotice])
        XCTAssertEqual(state.presentationMode, .extensionAlert(completionNotice))
        state.dismissExtensionNotice(id: completionNotice.id)

        // Unknown agent IDs (such as demo-complete) are unaffected.
        let demoNotice = ExtensionNotice(
            id: "completion:demo-complete",
            source: "Demo",
            title: "Demo 已完成任务",
            body: "Completed",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            createdAt: fixedDate
        )
        XCTAssertTrue(state.pushExtensionNotice(demoNotice))
        XCTAssertEqual(state.extensionNotices, [demoNotice])
        XCTAssertEqual(state.presentationMode, .extensionAlert(demoNotice))
    }

    @MainActor
    func testHandleTerminalPaneStateAndZeroFPGuard() {
        let store = IslandStore(
            extensionAutoDismissDuration: .milliseconds(40),
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil
        )

        // Pane with no matching AI agent never pops up.
        XCTAssertNil(
            store.handleTerminalPaneState(paneID: "nvim-pane", multiplexer: "Tern", state: "waiting_input", now: fixedDate)
        )
        XCTAssertTrue(store.extensionNotices.isEmpty)
        XCTAssertEqual(store.presentationMode, .collapsed)

        // Add Tern fallback root + shared-server deep conversation (terminalInfo == nil).
        let ternInfo = TerminalSessionInfo(
            terminalApp: "Tern",
            terminalID: "tern-win-1",
            multiplexer: "Tern",
            multiplexerSession: "win-1",
            paneID: "p-42",
            paneTitle: "agy main",
            isSplitPane: true,
            programTitle: "Fix zero FP",
            programState: "working"
        )
        store.upsertAgent(
            AgentInstance(
                id: "cli:agy:4200",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo · 终端会话",
                workspacePath: "/tmp/repo",
                processIdentifier: 4200,
                terminalInfo: ternInfo,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        store.upsertAgent(
            AgentInstance(
                id: "agy:conv-42",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: nil,
                lastUpdated: fixedDate.addingTimeInterval(1),
                isDeepIntegrated: true,
                conversationID: "conv-42",
                conversationTitle: "Fix zero FP"
            ),
            now: fixedDate.addingTimeInterval(1)
        )
        store.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tc-42",
                agentID: "agy:conv-42",
                agentName: "agy CLI",
                company: .google,
                conversationID: "conv-42",
                toolName: "run_command",
                preview: "swift test",
                phase: .started,
                isCommandTool: true,
                mayRequireApproval: false,
                timestamp: fixedDate.addingTimeInterval(2)
            )
        )

        // Subagent on same pane must not dismiss parent's pane alert when it finishes.
        store.upsertAgent(
            AgentInstance(
                id: "agy:sub-42",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Subagent",
                workspacePath: "/tmp/repo",
                processIdentifier: nil,
                terminalInfo: ternInfo,
                lastUpdated: fixedDate.addingTimeInterval(2.5),
                isDeepIntegrated: true,
                conversationID: "sub-42",
                parentConversationID: "conv-42"
            ),
            now: fixedDate.addingTimeInterval(2.5)
        )

        let notice = store.handleTerminalPaneState(
            paneID: "p-42",
            multiplexer: "Tern",
            state: "waiting_input",
            now: fixedDate.addingTimeInterval(3)
        )
        XCTAssertEqual(notice?.id, IslandState.paneWaitNoticeID(for: "p-42"))
        XCTAssertEqual(notice?.actionPayload, "focus-agent:agy:conv-42")
        XCTAssertEqual(notice?.body, "run_command · swift test")
        XCTAssertEqual(notice?.persistUntilDismissed, true)
        XCTAssertEqual(store.allAgents["cli:agy:4200"]?.terminalInfo?.programState, "waiting_input")
        if case .extensionAlert(let active) = store.presentationMode {
            XCTAssertEqual(active.id, IslandState.paneWaitNoticeID(for: "p-42"))
        } else {
            XCTFail("Expected pane-wait alert to be presented")
        }

        // Subagent finishing does not clear parent's pane alert.
        store.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tc-sub-42",
                agentID: "agy:sub-42",
                agentName: "agy CLI",
                company: .google,
                conversationID: "sub-42",
                toolName: "read_file",
                preview: "/tmp/repo/a.swift",
                phase: .finished,
                isCommandTool: false,
                timestamp: fixedDate.addingTimeInterval(3.5)
            )
        )
        XCTAssertEqual(store.extensionNotices.first?.id, IslandState.paneWaitNoticeID(for: "p-42"))

        // Parent's PostToolUse dismisses the pane alert and collapses the island.
        store.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tc-42",
                agentID: "agy:conv-42",
                agentName: "agy CLI",
                company: .google,
                conversationID: "conv-42",
                toolName: "run_command",
                preview: "swift test",
                phase: .finished,
                isCommandTool: true,
                mayRequireApproval: false,
                timestamp: fixedDate.addingTimeInterval(4)
            )
        )
        XCTAssertTrue(store.extensionNotices.isEmpty)
        XCTAssertEqual(store.presentationMode, .collapsed)

        // Blocked alias also pops up, then closed clears and resets programState to idle.
        _ = store.handleTerminalPaneState(paneID: "p-42", multiplexer: "Tern", state: "blocked", detailOverride: "Awaiting confirmation", now: fixedDate.addingTimeInterval(5))
        XCTAssertEqual(store.extensionNotices.first?.body, "Awaiting confirmation")
        _ = store.handleTerminalPaneState(paneID: "p-42", multiplexer: "Tern", state: "closed", now: fixedDate.addingTimeInterval(6))
        XCTAssertTrue(store.extensionNotices.isEmpty)
        XCTAssertEqual(store.allAgents["cli:agy:4200"]?.terminalInfo?.programState, "idle")
    }

    func testResolvedAgentForFocusInheritsParentTernBucketTerminalInfo() {
        var state = IslandState()
        let ternInfo = TerminalSessionInfo(
            terminalApp: "Tern",
            terminalID: "tern-win-9",
            multiplexer: "Tern",
            multiplexerSession: "win-9",
            paneID: "p-9",
            paneTitle: "agy tern",
            isSplitPane: true,
            programTitle: "Shared Server Chat",
            programState: "working"
        )
        state.upsertAgent(
            AgentInstance(
                id: "cli:agy:900",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .active,
                subtitle: "repo",
                workspacePath: "/tmp/repo",
                processIdentifier: 900,
                terminalInfo: ternInfo,
                lastUpdated: fixedDate,
                isDeepIntegrated: false,
                isAgentViewSession: true
            ),
            now: fixedDate
        )
        let sharedDeep = AgentInstance(
            id: "agy:shared-9",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "Working",
            workspacePath: "/tmp/repo",
            processIdentifier: nil,
            terminalInfo: nil,
            lastUpdated: fixedDate.addingTimeInterval(1),
            isDeepIntegrated: true,
            conversationID: "shared-9",
            conversationTitle: "Shared Server Chat"
        )
        state.upsertAgent(sharedDeep, now: fixedDate.addingTimeInterval(1))

        let resolved = state.resolvedAgentForFocus(sharedDeep)
        XCTAssertEqual(resolved.terminalInfo?.terminalApp, "Tern")
        XCTAssertEqual(resolved.terminalInfo?.multiplexer, "Tern")
        XCTAssertEqual(resolved.terminalInfo?.paneID, "p-9")
        XCTAssertEqual(state.resolvedAgentForFocus(agentID: "agy:shared-9")?.terminalInfo?.paneID, "p-9")
    }

    @MainActor
    func testHandleTranscriptStepStatusWaitingAndTerminalCleanup() {
        let store = IslandStore(
            extensionAutoDismissDuration: .seconds(10),
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil
        )

        // Unknown agent with no in-flight tools never pops up.
        XCTAssertNil(
            store.handleTranscriptStepStatus(
                agentID: "agy:ghost",
                isWaitingForUser: true,
                isTerminalStep: false,
                toolName: "run_command",
                preview: "ls",
                now: fixedDate
            )
        )
        XCTAssertTrue(store.extensionNotices.isEmpty)

        store.upsertAgent(
            AgentInstance(
                id: "agy:tx-1",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "Running",
                workspacePath: "/tmp/repo",
                lastUpdated: fixedDate,
                isDeepIntegrated: true,
                conversationID: "tx-1"
            ),
            now: fixedDate
        )
        store.handleToolActivity(
            ToolActivityEvent(
                toolCallID: "tc-tx-1",
                agentID: "agy:tx-1",
                agentName: "agy CLI",
                company: .google,
                conversationID: "tx-1",
                toolName: "edit_file",
                preview: "/tmp/repo/File.swift",
                phase: .started,
                isCommandTool: false,
                mayRequireApproval: true,
                timestamp: fixedDate
            )
        )

        let waitingNotice = store.handleTranscriptStepStatus(
            agentID: "agy:tx-1",
            isWaitingForUser: true,
            isTerminalStep: false,
            toolName: "edit_file",
            preview: "/tmp/repo/File.swift",
            now: fixedDate.addingTimeInterval(1)
        )
        XCTAssertEqual(waitingNotice?.id, IslandState.transcriptWaitNoticeID(for: "agy:tx-1"))
        XCTAssertEqual(waitingNotice?.body, "edit_file · /tmp/repo/File.swift")
        if case .extensionAlert(let active) = store.presentationMode {
            XCTAssertEqual(active.id, IslandState.transcriptWaitNoticeID(for: "agy:tx-1"))
        } else {
            XCTFail("Expected transcript-wait alert")
        }

        // Terminal step clears in-flight tools and dismisses the waiting alert.
        XCTAssertNil(
            store.handleTranscriptStepStatus(
                agentID: "agy:tx-1",
                isWaitingForUser: false,
                isTerminalStep: true,
                now: fixedDate.addingTimeInterval(2)
            )
        )
        XCTAssertTrue(store.inFlightTools.isEmpty)
        XCTAssertTrue(store.extensionNotices.isEmpty)
        XCTAssertEqual(store.presentationMode, .collapsed)
    }
}
