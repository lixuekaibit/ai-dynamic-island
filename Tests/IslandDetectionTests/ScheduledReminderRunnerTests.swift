import AppKit
import Foundation
import IslandCore
import XCTest
@testable import IslandDetection

private actor MockReminderExecutor: ScheduledReminderCommandExecutor {
    private var handler: @Sendable (ScheduledReminderJob) -> ScheduledReminderJobExecutionResult
    private var recordedJobIDs: [String] = []

    init(
        result: ScheduledReminderJobExecutionResult
    ) {
        self.handler = { _ in result }
    }

    init(
        handler: @escaping @Sendable (ScheduledReminderJob) -> ScheduledReminderJobExecutionResult
    ) {
        self.handler = handler
    }

    func executionCount() -> Int {
        recordedJobIDs.count
    }

    func waitForExecutionCount(_ target: Int, timeout: Duration = .seconds(2)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if recordedJobIDs.count >= target {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return recordedJobIDs.count >= target
    }

    func execute(_ job: ScheduledReminderJob) async -> ScheduledReminderJobExecutionResult {
        recordedJobIDs.append(job.id)
        return handler(job)
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ next: Date) {
        lock.lock()
        current = next
        lock.unlock()
    }
}

final class ScheduledReminderRunnerTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        let fm = FileManager.default
        for url in tempDirectories {
            try? fm.removeItem(at: url)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aidi-reminder-runner-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectories.append(dir)
        return dir
    }

    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
        let calendar = makeCalendar()
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return calendar.date(from: components)!
    }

    private func makeSampleJob(
        id: String = "job-test",
        enabled: Bool = true,
        hour: Int = 8,
        minute: Int = 0,
        executable: String = "/bin/sh",
        arguments: [String] = ["-c", "echo hello"],
        workingDirectory: String? = nil,
        timeoutSeconds: Int = 10
    ) -> ScheduledReminderJob {
        ScheduledReminderJob(
            id: id,
            name: "测试提醒任务",
            enabled: enabled,
            hour: hour,
            minute: minute,
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds,
            noticeTitle: "测试通知",
            badgeText: "每日提醒",
            source: "测试源",
            company: .custom("提醒"),
            autoExpand: true,
            persistUntilDismissed: false,
            runMissedToday: true,
            skipIfEmptyOutput: true,
            errorOutputPatterns: [
                "查询失败",
                "Traceback \\(most recent call last\\)"
            ],
            suppressOutputPatterns: [
                "暂无\\s+\\d{4}-\\d{2}-\\d{2}\\s+之后的新增公告"
            ]
        )
    }

    private func makePersistence(in directory: URL) -> ScheduledReminderPersistence {
        ScheduledReminderPersistence(
            configURL: directory.appendingPathComponent("scheduled-reminders.json"),
            stateURL: directory.appendingPathComponent("scheduled-reminders-state.json")
        )
    }

    // MARK: - ProcessScheduledReminderExecutor Tests

    func testExecutorCapturesStdout() async {
        let executor = ProcessScheduledReminderExecutor()
        let job = makeSampleJob(arguments: ["-c", "echo \"hello\""])

        let result = await executor.execute(job)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertEqual(result.stderr, "")
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.launchError)
    }

    func testExecutorCapturesNonZeroExitCodeAndStderr() async {
        let executor = ProcessScheduledReminderExecutor()
        let job = makeSampleJob(arguments: ["-c", "echo \"boom\" >&2; exit 42"])

        let result = await executor.execute(job)

        XCTAssertEqual(result.exitCode, 42)
        XCTAssertEqual(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "boom")
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.launchError)
    }

    func testExecutorEnforcesTimeout() async {
        let executor = ProcessScheduledReminderExecutor()
        let job = makeSampleJob(arguments: ["-c", "sleep 10"], timeoutSeconds: 1)

        let startedAt = Date()
        let result = await executor.execute(job)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertTrue(result.timedOut)
        XCTAssertNil(result.launchError)
        XCTAssertLessThan(elapsed, 3.5)
    }

    func testExecutorReportsMissingExecutable() async {
        let executor = ProcessScheduledReminderExecutor()
        let missingPath = "/nonexistent/aidi-missing-executable-\(UUID().uuidString)"
        let job = makeSampleJob(executable: missingPath, arguments: [])

        let result = await executor.execute(job)

        XCTAssertEqual(result.exitCode, -1)
        XCTAssertFalse(result.timedOut)
        XCTAssertNotNil(result.launchError)
        XCTAssertTrue(result.launchError?.contains(missingPath) == true)
    }

    func testExecutorReportsMissingBareExecutable() async {
        let executor = ProcessScheduledReminderExecutor()
        let missingName = "aidi-definitely-missing-cmd-\(UUID().uuidString)"
        let job = makeSampleJob(executable: missingName, arguments: [])

        let result = await executor.execute(job)

        XCTAssertEqual(result.exitCode, -1)
        XCTAssertFalse(result.timedOut)
        XCTAssertNotNil(result.launchError)
        XCTAssertTrue(result.launchError?.contains(missingName) == true)
    }

    func testExecutorHandlesLargeOutputWithoutDeadlock() async {
        let executor = ProcessScheduledReminderExecutor()
        // Produces > 100KB of stdout (> 64KB pipe buffer).
        let script = "i=0; while [ $i -lt 2600 ]; do printf 'line-%04d-0123456789abcdef0123456789\\n' \"$i\"; i=$((i+1)); done"
        let job = makeSampleJob(arguments: ["-c", script], timeoutSeconds: 10)

        let result = await executor.execute(job)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.launchError)
        XCTAssertGreaterThan(result.stdout.utf8.count, 80_000)
    }

    // MARK: - ScheduledReminderScheduler Tests

    @MainActor
    func testSchedulerRunsMissedTodayOnceAndDeduplicatesWakeCatchUp() async throws {
        let dir = try makeTempDirectory()
        let persistence = makePersistence(in: dir)
        let job = makeSampleJob(id: "court-daily", hour: 8, minute: 0)
        try persistence.saveJobs([job])

        let calendar = makeCalendar()
        let fixedNow = makeDate(year: 2026, month: 12, day: 27, hour: 9, minute: 30)
        let clock = MutableClock(fixedNow)
        let executor = MockReminderExecutor(
            result: ScheduledReminderJobExecutionResult(
                exitCode: 0,
                stdout: "发现新公告：2026-12-27 | 测试法院 | 开庭公告",
                executedAt: fixedNow
            )
        )
        let workspaceCenter = NotificationCenter()
        let systemCenter = NotificationCenter()

        let scheduler = ScheduledReminderScheduler(
            persistence: persistence,
            executor: executor,
            calendar: calendar,
            nowProvider: { clock.now() },
            wakeCatchUpDelay: .zero,
            workspaceNotificationCenter: workspaceCenter,
            notificationCenter: systemCenter
        )

        var emittedNotices: [ExtensionNotice] = []
        scheduler.onNoticeGenerated = { emittedNotices.append($0) }

        scheduler.start()
        defer { scheduler.stop() }

        let ranOnce = await executor.waitForExecutionCount(1)
        XCTAssertTrue(ranOnce)
        try await waitUntil { scheduler.runRecords["court-daily"] != nil && !scheduler.runningJobIDs.contains("court-daily") }
        XCTAssertEqual(emittedNotices.count, 1)
        XCTAssertEqual(emittedNotices.first?.style, .info)
        XCTAssertEqual(scheduler.runRecords["court-daily"]?.lastRunDay, "2026-12-27")
        XCTAssertEqual(scheduler.runRecords["court-daily"]?.lastStatus, "notified")

        let persistedRecords = persistence.loadRunRecords()
        XCTAssertEqual(persistedRecords["court-daily"]?.lastRunDay, "2026-12-27")
        XCTAssertEqual(persistedRecords["court-daily"]?.lastStatus, "notified")

        // Repeated wake/clock catch-up on the same day must not re-run.
        scheduler.handleWakeOrClockChange()
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))

        let finalCount = await executor.executionCount()
        XCTAssertEqual(finalCount, 1)
        XCTAssertEqual(emittedNotices.count, 1)
    }

    @MainActor
    func testSchedulerSuppressesNoChangeOutputAndRecordsSuppressedDay() async throws {
        let dir = try makeTempDirectory()
        let persistence = makePersistence(in: dir)
        let job = makeSampleJob(id: "court-suppress", hour: 8, minute: 0)
        try persistence.saveJobs([job])

        let fixedNow = makeDate(year: 2026, month: 12, day: 28, hour: 10, minute: 0)
        let executor = MockReminderExecutor(
            result: ScheduledReminderJobExecutionResult(
                exitCode: 0,
                stdout: "暂无 2026-12-31 之后的新增公告",
                executedAt: fixedNow
            )
        )

        let scheduler = ScheduledReminderScheduler(
            persistence: persistence,
            executor: executor,
            calendar: makeCalendar(),
            nowProvider: { fixedNow },
            wakeCatchUpDelay: .zero,
            workspaceNotificationCenter: NotificationCenter(),
            notificationCenter: NotificationCenter()
        )

        var emittedNotices: [ExtensionNotice] = []
        scheduler.onNoticeGenerated = { emittedNotices.append($0) }

        scheduler.start()
        defer { scheduler.stop() }

        let ranOnce = await executor.waitForExecutionCount(1)
        XCTAssertTrue(ranOnce)
        try await waitUntil { scheduler.runRecords["court-suppress"] != nil && !scheduler.runningJobIDs.contains("court-suppress") }
        XCTAssertTrue(emittedNotices.isEmpty)
        XCTAssertEqual(scheduler.runRecords["court-suppress"]?.lastRunDay, "2026-12-28")
        XCTAssertEqual(scheduler.runRecords["court-suppress"]?.lastStatus, "suppressed")
        XCTAssertEqual(persistence.loadRunRecords()["court-suppress"]?.lastRunDay, "2026-12-28")
    }

    @MainActor
    func testSchedulerEmitsErrorNoticeForSoftFailureWithZeroExitCode() async throws {
        let dir = try makeTempDirectory()
        let persistence = makePersistence(in: dir)
        let job = makeSampleJob(id: "court-soft-err", hour: 8, minute: 0)
        try persistence.saveJobs([job])

        let fixedNow = makeDate(year: 2026, month: 12, day: 29, hour: 9, minute: 0)
        let executor = MockReminderExecutor(
            result: ScheduledReminderJobExecutionResult(
                exitCode: 0,
                stdout: "查询失败: timeout",
                executedAt: fixedNow
            )
        )

        let scheduler = ScheduledReminderScheduler(
            persistence: persistence,
            executor: executor,
            calendar: makeCalendar(),
            nowProvider: { fixedNow },
            wakeCatchUpDelay: .zero,
            workspaceNotificationCenter: NotificationCenter(),
            notificationCenter: NotificationCenter()
        )

        var emittedNotices: [ExtensionNotice] = []
        scheduler.onNoticeGenerated = { emittedNotices.append($0) }

        scheduler.start()
        defer { scheduler.stop() }

        let ranOnce = await executor.waitForExecutionCount(1)
        XCTAssertTrue(ranOnce)
        try await waitUntil { scheduler.runRecords["court-soft-err"] != nil && !scheduler.runningJobIDs.contains("court-soft-err") }
        XCTAssertEqual(emittedNotices.count, 1)
        XCTAssertEqual(emittedNotices.first?.style, .error)
        XCTAssertEqual(scheduler.runRecords["court-soft-err"]?.lastStatus, "error")
    }

    @MainActor
    func testForceNotifyBeforeScheduledTimeDoesNotSkipDailyRun() async throws {
        let dir = try makeTempDirectory()
        let persistence = makePersistence(in: dir)
        let job = makeSampleJob(id: "court-preview", hour: 8, minute: 0)
        try persistence.saveJobs([job])

        let beforeSchedule = makeDate(year: 2026, month: 12, day: 30, hour: 7, minute: 30)
        let afterSchedule = makeDate(year: 2026, month: 12, day: 30, hour: 8, minute: 30)
        let clock = MutableClock(beforeSchedule)

        let executor = MockReminderExecutor { _ in
            ScheduledReminderJobExecutionResult(
                exitCode: 0,
                stdout: "暂无 2026-12-31 之后的新增公告",
                executedAt: clock.now()
            )
        }

        let scheduler = ScheduledReminderScheduler(
            persistence: persistence,
            executor: executor,
            calendar: makeCalendar(),
            nowProvider: { clock.now() },
            wakeCatchUpDelay: .zero,
            workspaceNotificationCenter: NotificationCenter(),
            notificationCenter: NotificationCenter()
        )

        var emittedNotices: [ExtensionNotice] = []
        scheduler.onNoticeGenerated = { emittedNotices.append($0) }

        scheduler.start()
        defer { scheduler.stop() }

        let eval = await scheduler.runJobNow(id: "court-preview", forceNotify: true)
        guard case .notify(let notice)? = eval else {
            return XCTFail("Expected forceNotify evaluation to emit a notice")
        }
        XCTAssertEqual(notice.style, .info)
        XCTAssertEqual(emittedNotices.count, 1)
        XCTAssertEqual(scheduler.runRecords["court-preview"]?.lastRunDay, "")

        // Moving past 08:00 should still execute the real scheduled run.
        clock.set(afterSchedule)
        scheduler.handleWakeOrClockChange()
        let ranSecondTime = await executor.waitForExecutionCount(2)
        XCTAssertTrue(ranSecondTime)
        try await waitUntil { scheduler.runRecords["court-preview"]?.lastRunDay == "2026-12-30" && !scheduler.runningJobIDs.contains("court-preview") }
        XCTAssertEqual(scheduler.runRecords["court-preview"]?.lastRunDay, "2026-12-30")
        XCTAssertEqual(scheduler.runRecords["court-preview"]?.lastStatus, "suppressed")
    }

    @MainActor
    func testDisablingJobPersistsAndSkipsWakeCatchUp() async throws {
        let dir = try makeTempDirectory()
        let persistence = makePersistence(in: dir)
        let job = makeSampleJob(id: "court-disable", enabled: true, hour: 8, minute: 0)
        try persistence.saveJobs([job])

        let beforeSchedule = makeDate(year: 2026, month: 12, day: 31, hour: 7, minute: 0)
        let afterSchedule = makeDate(year: 2026, month: 12, day: 31, hour: 9, minute: 0)
        let clock = MutableClock(beforeSchedule)
        let executor = MockReminderExecutor(
            result: ScheduledReminderJobExecutionResult(
                exitCode: 0,
                stdout: "发现新公告：2026-12-31 | 测试法院 | 开庭公告",
                executedAt: afterSchedule
            )
        )

        let scheduler = ScheduledReminderScheduler(
            persistence: persistence,
            executor: executor,
            calendar: makeCalendar(),
            nowProvider: { clock.now() },
            wakeCatchUpDelay: .zero,
            workspaceNotificationCenter: NotificationCenter(),
            notificationCenter: NotificationCenter()
        )

        var emittedNotices: [ExtensionNotice] = []
        scheduler.onNoticeGenerated = { emittedNotices.append($0) }

        scheduler.start()
        defer { scheduler.stop() }

        scheduler.setJobEnabled(id: "court-disable", enabled: false)

        let reloadedJobs = persistence.loadOrSeedJobs()
        XCTAssertEqual(reloadedJobs.first?.enabled, false)

        clock.set(afterSchedule)
        scheduler.handleWakeOrClockChange()
        try await Task.sleep(for: .milliseconds(100))

        let finalCount = await executor.executionCount()
        XCTAssertEqual(finalCount, 0)
        XCTAssertTrue(emittedNotices.isEmpty)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for condition")
    }
}
