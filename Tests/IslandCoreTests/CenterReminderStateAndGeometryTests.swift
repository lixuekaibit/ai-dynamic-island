import CoreGraphics
import Foundation
import XCTest
@testable import IslandCore

final class CenterReminderStateAndGeometryTests: XCTestCase {
    private func makeNotice(
        id: String,
        priority: NoticePriority,
        createdAt: Date
    ) -> ExtensionNotice {
        ExtensionNotice(
            id: id,
            source: "monitor",
            title: "Notice \(id)",
            body: "Body \(id)",
            badgeText: "提醒",
            company: .custom("提醒"),
            priority: priority,
            style: .info,
            autoExpand: false,
            createdAt: createdAt
        )
    }

    private func makeApproval(id: String = "req-1") -> ApprovalRequest {
        ApprovalRequest(
            id: id,
            agentID: "agy-1",
            agentName: "AGY CLI",
            company: .google,
            conversationID: "conv-1",
            toolName: "run_command",
            commandPreview: "swift test",
            createdAt: Date(timeIntervalSince1970: 1_798_000_000)
        )
    }

    func testCenterReminderPriorityAndRecencySelection() {
        var state = IslandState()
        XCTAssertFalse(state.hasUnhandledReminders)
        XCTAssertNil(state.centerReminderNotice)

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let normalOld = makeNotice(id: "normal-old", priority: .normal, createdAt: t1)
        let normalNew = makeNotice(id: "normal-new", priority: .normal, createdAt: t3)
        let highOlder = makeNotice(id: "high-older", priority: .high, createdAt: t2)
        let highNewer = makeNotice(id: "high-newer", priority: .high, createdAt: t3)
        let urgentOld = makeNotice(id: "urgent-old", priority: .urgent, createdAt: t1)

        state.extensionNotices = [normalOld, normalNew]
        XCTAssertTrue(state.hasUnhandledReminders)
        XCTAssertEqual(state.centerReminderNotice?.id, "normal-new")

        // Equal priority and timestamp keeps earlier (newest-first) array element
        let tieA = makeNotice(id: "tie-first", priority: .high, createdAt: t2)
        let tieB = makeNotice(id: "tie-second", priority: .high, createdAt: t2)
        state.extensionNotices = [tieA, tieB]
        XCTAssertEqual(state.centerReminderNotice?.id, "tie-first")

        state.extensionNotices = [normalNew, highOlder, highNewer]
        XCTAssertEqual(state.centerReminderNotice?.id, "high-newer")

        state.extensionNotices = [normalNew, highNewer, urgentOld]
        XCTAssertEqual(state.centerReminderNotice?.id, "urgent-old")
    }

    func testOpenUnhandledNoticeAndFocusLifecycle() {
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let notice1 = makeNotice(id: "n1", priority: .high, createdAt: t1)
        let notice2 = makeNotice(id: "n2", priority: .normal, createdAt: t2)

        // Single notice auto-focuses when id is omitted
        var state = IslandState(extensionNotices: [notice1])
        state.openUnhandledNotice()
        XCTAssertEqual(state.selectedTab, .unhandled)
        XCTAssertEqual(state.focusedNoticeID, "n1")
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))

        // Switching away from .unhandled clears focus
        state.selectTab(.running)
        XCTAssertNil(state.focusedNoticeID)
        XCTAssertEqual(state.presentationMode, .expanded(.running))

        // Multiple notices with nil id leaves focus nil; explicit id focuses that notice
        state.extensionNotices = [notice2, notice1]
        state.openUnhandledNotice()
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))
        XCTAssertNil(state.focusedNoticeID)

        state.openUnhandledNotice(id: "n1")
        XCTAssertEqual(state.focusedNoticeID, "n1")

        // Staying on .unhandled keeps focus
        state.selectTab(.unhandled)
        XCTAssertEqual(state.focusedNoticeID, "n1")

        // Dismissing another notice preserves focusedNoticeID
        state.dismissExtensionNotice(id: "n2")
        XCTAssertEqual(state.focusedNoticeID, "n1")

        // Dismissing focused notice clears focusedNoticeID
        state.dismissExtensionNotice(id: "n1")
        XCTAssertNil(state.focusedNoticeID)

        // Clearing notices clears focus
        state.extensionNotices = [notice1, notice2]
        state.openUnhandledNotice(id: "n2")
        state.clearUnhandledNotices()
        XCTAssertNil(state.focusedNoticeID)

        // Collapsing clears focus
        state.extensionNotices = [notice1]
        state.openUnhandledNotice(id: "n1")
        state.collapse()
        XCTAssertNil(state.focusedNoticeID)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Toggling collapsed from expanded clears focus
        state.openUnhandledNotice(id: "n1")
        state.toggleExpanded()
        XCTAssertNil(state.focusedNoticeID)
        XCTAssertEqual(state.presentationMode, .collapsed)

        // Explicit clearFocusedNotice
        state.openUnhandledNotice(id: "n1")
        state.clearFocusedNotice()
        XCTAssertNil(state.focusedNoticeID)

        // Active extensionAlert can be overridden by openUnhandledNotice
        state.presentationMode = .extensionAlert(notice1)
        state.openUnhandledNotice(id: "n1")
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))
        XCTAssertEqual(state.focusedNoticeID, "n1")

        // Does NOT override active approval or confirmation
        let approval = makeApproval()
        state.presentationMode = .approval(approval)
        state.focusedNoticeID = nil
        state.openUnhandledNotice(id: "n1")
        XCTAssertEqual(state.presentationMode, .approval(approval))
        XCTAssertNil(state.focusedNoticeID)

        let banner = ConfirmationBanner(title: "Done", subtitle: "OK", isApproved: true)
        state.presentationMode = .confirmation(banner)
        state.openUnhandledNotice(id: "n1")
        XCTAssertEqual(state.presentationMode, .confirmation(banner))
        XCTAssertNil(state.focusedNoticeID)
    }

    @MainActor
    func testIslandStoreForwardsCenterReminderAPIs() {
        let store = IslandStore()
        XCTAssertFalse(store.hasUnhandledReminders)
        XCTAssertNil(store.centerReminderNotice)
        XCTAssertNil(store.focusedNoticeID)

        let notice = ExtensionNotice(
            id: "daily-1",
            source: "法院公告监控",
            title: "法院公告新动态 · 王紫薇",
            body: "发现新公告",
            badgeText: "每日提醒",
            company: .custom("提醒"),
            priority: .high,
            autoExpand: true,
            createdAt: Date(timeIntervalSince1970: 1_798_000_000)
        )
        store.pushExtensionNotice(notice)

        XCTAssertTrue(store.hasUnhandledReminders)
        XCTAssertEqual(store.centerReminderNotice?.id, "daily-1")
        XCTAssertEqual(store.presentationMode, .extensionAlert(notice))

        store.openUnhandledNotice(id: "daily-1")
        XCTAssertEqual(store.presentationMode, .expanded(.unhandled))
        XCTAssertEqual(store.selectedTab, .unhandled)
        XCTAssertEqual(store.focusedNoticeID, "daily-1")

        store.clearFocusedNotice()
        XCTAssertNil(store.focusedNoticeID)
        store.cancelPendingTransitions()
    }

    func testGeometryOnNonNotchDisplayWithUnhandledReminders() {
        let nonNotch = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            backingScaleFactor: 2.0
        )

        // Baseline unchanged when hasUnhandledReminders == false
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 0,
                hasPhysicalNotch: false,
                hasUnhandledReminders: false
            ),
            CGSize(width: 148, height: 34)
        )

        // Idle + reminders
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 0,
                hasPhysicalNotch: false,
                hasUnhandledReminders: true
            ),
            CGSize(width: 276, height: 34)
        )

        // Pending approvals + reminders (no running companies)
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 0,
                hasPhysicalNotch: false,
                hasPendingApprovals: true,
                hasUnhandledReminders: true
            ),
            CGSize(width: 368, height: 34)
        )

        // Running companies + reminders
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 1,
                hasPhysicalNotch: false,
                hasUnhandledReminders: true
            ),
            CGSize(width: 388, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 2,
                hasPhysicalNotch: false,
                hasUnhandledReminders: true
            ),
            CGSize(width: 400, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 6,
                hasPhysicalNotch: false,
                hasUnhandledReminders: true
            ),
            CGSize(width: 424, height: 34)
        )

        let layout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: nonNotch,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(layout.contentSize.width, 388)
        // menuBarHeight is 25 -> max(32, min(36, 27)) = 32 (standard non-notch height, no extra chin)
        XCTAssertEqual(layout.contentSize.height, 32)
        XCTAssertEqual(layout.windowFrame.midX, nonNotch.frame.midX, accuracy: 0.001)
        XCTAssertEqual(layout.windowFrame.maxY, nonNotch.frame.maxY, accuracy: 0.001)
    }

    func testGeometryOnPhysicalNotchDisplayWithUnhandledReminders() {
        let notch = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 650,
            auxiliaryTopRightWidth: 650,
            backingScaleFactor: 2.0
        )

        // Baseline unchanged when hasUnhandledReminders == false
        let baseline = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 0,
            screen: notch,
            hasUnhandledReminders: false
        )
        XCTAssertEqual(baseline.contentSize, CGSize(width: 148, height: 34))

        // Base contentSize keeps height at 34 on physical notch
        let baseSize = IslandGeometryCalculator.contentSize(
            for: .collapsed,
            runningCompanyCount: 0,
            hasPhysicalNotch: true,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(baseSize.height, 34)

        // Idle + reminders on 212pt physical notch: height = max(34, 32) + 26 = 60, width = max(212 + 68, 260) = 280
        let idleNotchLayout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 0,
            screen: notch,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(idleNotchLayout.contentSize.width, 280)
        XCTAssertEqual(idleNotchLayout.contentSize.height, 34 + IslandGeometryCalculator.notchReminderChinHeight)
        XCTAssertEqual(idleNotchLayout.windowFrame.midX, notch.frame.midX, accuracy: 0.001)
        XCTAssertEqual(idleNotchLayout.windowFrame.maxY, notch.frame.maxY, accuracy: 0.001)

        // Taller safeAreaTop (38pt): height = 38 + 26 = 64
        let tallNotch = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 880),
            safeAreaTop: 38,
            auxiliaryTopLeftWidth: 660,
            auxiliaryTopRightWidth: 660,
            backingScaleFactor: 2.0
        )
        let tallLayout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: tallNotch,
            hasWorkingAgent: true,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(tallLayout.contentSize.height, 38 + IslandGeometryCalculator.notchReminderChinHeight)
        // notchWidth = 1512 - 1320 = 192, padding = 124 -> 316
        XCTAssertEqual(tallLayout.contentSize.width, 316)

        // Physical notch with missing auxiliary widths still gets minimum 260pt width
        let notchNoAux = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 0,
            auxiliaryTopRightWidth: 0,
            backingScaleFactor: 2.0
        )
        let noAuxLayout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 0,
            screen: notchNoAux,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(noAuxLayout.contentSize.width, 260)
        XCTAssertEqual(noAuxLayout.contentSize.height, 60)

        // Wide notch is capped at 460pt
        let hugeNotch = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 556,
            auxiliaryTopRightWidth: 556,
            backingScaleFactor: 2.0
        )
        let cappedLayout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: hugeNotch,
            hasWorkingAgent: true,
            hasUnhandledReminders: true
        )
        XCTAssertEqual(cappedLayout.contentSize.width, 460)
        XCTAssertEqual(cappedLayout.contentSize.height, 60)
    }
}
