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
}
