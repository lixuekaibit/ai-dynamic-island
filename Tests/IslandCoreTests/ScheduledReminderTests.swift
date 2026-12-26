import Foundation
import XCTest
@testable import IslandCore

final class ScheduledReminderTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        let components = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return components.date!
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scheduled-reminder-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testIslandPathsIncludeScheduledReminderFiles() {
        XCTAssertTrue(
            IslandPaths.scheduledRemindersConfigPath.hasSuffix(
                "Library/Application Support/AIDynamicIsland/scheduled-reminders.json"
            )
        )
        XCTAssertTrue(
            IslandPaths.scheduledRemindersStatePath.hasSuffix(
                "Library/Application Support/AIDynamicIsland/scheduled-reminders-state.json"
            )
        )
    }

    func testDefaultWzwJobAndMinimalJSONBackwardCompatibility() throws {
        let job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")
        XCTAssertEqual(job.id, "daily-search-wzw")
        XCTAssertEqual(job.name, "法院公告每日查询 (王紫薇)")
        XCTAssertTrue(job.enabled)
        XCTAssertEqual(job.hour, 8)
        XCTAssertEqual(job.minute, 0)
        XCTAssertEqual(job.executable, "/Users/alice/.venvs/tools/bin/python")
        XCTAssertEqual(job.arguments, ["/Users/lixuekaibit/workspace/test/search-wzw.py", "王紫薇", "2026-12"])
        XCTAssertEqual(job.workingDirectory, "/Users/lixuekaibit/workspace/test")
        XCTAssertEqual(job.timeoutSeconds, 60)
        XCTAssertEqual(job.noticeTitle, "法院公告新动态 · 王紫薇")
        XCTAssertEqual(job.badgeText, "每日提醒")
        XCTAssertEqual(job.source, "法院公告监控")
        XCTAssertEqual(job.company, .custom("提醒"))
        XCTAssertTrue(job.autoExpand)
        XCTAssertFalse(job.persistUntilDismissed)
        XCTAssertTrue(job.runMissedToday)
        XCTAssertTrue(job.skipIfEmptyOutput)
        XCTAssertEqual(job.errorOutputPatterns.count, 3)
        XCTAssertEqual(job.suppressOutputPatterns.count, 1)

        // Minimal JSON without optional fields decodes with sensible defaults
        let minimalJSON = """
        {
          "id": "custom-job",
          "name": "Custom",
          "hour": 9,
          "minute": 30,
          "executable": "/bin/echo",
          "noticeTitle": "Custom Notice",
          "source": "CustomSource"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ScheduledReminderJob.self, from: minimalJSON)
        XCTAssertEqual(decoded.id, "custom-job")
        XCTAssertTrue(decoded.enabled)
        XCTAssertEqual(decoded.arguments, [])
        XCTAssertNil(decoded.workingDirectory)
        XCTAssertEqual(decoded.timeoutSeconds, 60)
        XCTAssertEqual(decoded.badgeText, "每日提醒")
        XCTAssertEqual(decoded.company, .custom("定时"))
        XCTAssertTrue(decoded.autoExpand)
        XCTAssertFalse(decoded.persistUntilDismissed)
        XCTAssertTrue(decoded.runMissedToday)
        XCTAssertTrue(decoded.skipIfEmptyOutput)
        XCTAssertEqual(decoded.errorOutputPatterns, [])
        XCTAssertEqual(decoded.suppressOutputPatterns, [])
    }

    func testPersistenceSeedsSavesAndPreservesCorruptedConfig() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("nested/scheduled-reminders.json")
        let stateURL = dir.appendingPathComponent("nested/scheduled-reminders-state.json")
        let persistence = ScheduledReminderPersistence(configURL: configURL, stateURL: stateURL)

        // Seeds default job when missing
        let seeded = persistence.loadOrSeedJobs()
        XCTAssertEqual(seeded.count, 1)
        XCTAssertEqual(seeded.first?.id, "daily-search-wzw")
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))

        // Saves and reloads custom jobs
        var custom = seeded[0]
        custom.id = "custom-daily"
        custom.hour = 10
        custom.minute = 15
        try persistence.saveJobs([custom])
        let reloaded = persistence.loadOrSeedJobs()
        XCTAssertEqual(reloaded, [custom])

        // Corrupted file falls back gracefully without overwriting user's file
        let brokenContent = "{ not valid json"
        try brokenContent.write(to: configURL, atomically: true, encoding: .utf8)
        let fallback = persistence.loadOrSeedJobs()
        XCTAssertEqual(fallback.first?.id, "daily-search-wzw")
        let preserved = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertEqual(preserved, brokenContent)

        // Run records round-trip
        XCTAssertEqual(persistence.loadRunRecords(), [:])
        let runDate = Date(timeIntervalSince1970: 1_798_329_600.25)
        let records: [String: ScheduledReminderJobRunRecord] = [
            "daily-search-wzw": ScheduledReminderJobRunRecord(
                jobID: "daily-search-wzw",
                lastRunDay: "2026-12-27",
                lastRunAt: runDate,
                lastStatus: "suppressed",
                lastSummary: "无新增内容"
            )
        ]
        try persistence.saveRunRecords(records)
        XCTAssertEqual(persistence.loadRunRecords(), records)
    }

    func testEvaluatorNotifiesOnNewContent() {
        let job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")
        let executedAt = makeDate(2026, 12, 27, 8, 0, 5)
        let result = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            stdout: "发现新公告：2027-01-05 | 某法院 | 公告",
            stderr: "",
            timedOut: false,
            launchError: nil,
            executedAt: executedAt
        )

        let evaluation = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: result,
            calendar: utcCalendar
        )
        guard case .notify(let notice) = evaluation else {
            return XCTFail("Expected notify, got \(evaluation)")
        }
        XCTAssertEqual(notice.id, "scheduled:daily-search-wzw:2026-12-27")
        XCTAssertEqual(notice.style, .info)
        XCTAssertEqual(notice.priority, .high)
        XCTAssertEqual(notice.title, job.noticeTitle)
        XCTAssertEqual(notice.body, "发现新公告：2027-01-05 | 某法院 | 公告")
        XCTAssertEqual(notice.badgeText, "每日提醒")
        XCTAssertEqual(notice.source, "法院公告监控")
        XCTAssertEqual(notice.company, .custom("提醒"))
        XCTAssertTrue(notice.autoExpand)
        XCTAssertFalse(notice.persistUntilDismissed)
        XCTAssertEqual(notice.createdAt, executedAt)
    }

    func testEvaluatorSuppressesNoNewContent() {
        let job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")
        let executedAt = makeDate(2026, 12, 27, 8, 0, 2)
        let output = """
        [2026-12-27T08:00:00] 「王紫薇」总公告数: 3（本页 3 条，筛选 > 2026-12-31）
        暂无 2026-12-31 之后的新增公告。
        """
        let result = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            stdout: output,
            executedAt: executedAt
        )

        let evaluation = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: result,
            calendar: utcCalendar
        )
        XCTAssertEqual(evaluation, .suppressed(reason: "无新增内容"))
    }

    func testEvaluatorTreatsSoftAndHardErrorsAsErrorNotices() {
        let job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")
        let executedAt = makeDate(2026, 12, 27, 8, 0, 3)

        // Soft error with exitCode 0
        let softResult = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            stdout: "[2026-12-27T08:00:00] 查询失败: timed out",
            executedAt: executedAt
        )
        guard case .notify(let softNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: softResult,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected error notification for soft error")
        }
        XCTAssertEqual(softNotice.id, "scheduled:daily-search-wzw:2026-12-27")
        XCTAssertEqual(softNotice.style, .error)
        XCTAssertEqual(softNotice.priority, .high)
        XCTAssertEqual(softNotice.title, "\(job.noticeTitle) · 执行失败")
        XCTAssertEqual(softNotice.badgeText, "定时任务异常")
        XCTAssertTrue(softNotice.autoExpand)
        XCTAssertTrue(softNotice.body.contains("查询失败"))

        // Non-zero exit code
        let exitResult = ScheduledReminderJobExecutionResult(
            exitCode: 2,
            stdout: "",
            stderr: "boom",
            executedAt: executedAt
        )
        guard case .notify(let exitNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: exitResult,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected error notification for exitCode != 0")
        }
        XCTAssertEqual(exitNotice.style, .error)
        XCTAssertTrue(exitNotice.body.contains("退出码：2"))
        XCTAssertTrue(exitNotice.body.contains("boom"))

        // Timeout
        let timeoutResult = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            timedOut: true,
            executedAt: executedAt
        )
        guard case .notify(let timeoutNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: timeoutResult,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected error notification for timeout")
        }
        XCTAssertEqual(timeoutNotice.style, .error)
        XCTAssertTrue(timeoutNotice.body.contains("执行超时"))

        // Launch error
        let launchResult = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            launchError: "No such file",
            executedAt: executedAt
        )
        guard case .notify(let launchNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: launchResult,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected error notification for launchError")
        }
        XCTAssertEqual(launchNotice.style, .error)
        XCTAssertTrue(launchNotice.body.contains("启动失败：No such file"))

        // Same day error + info produce identical deterministic notice ID
        XCTAssertEqual(
            ScheduledReminderEvaluator.noticeID(for: job, dayKey: "2026-12-27", isError: false),
            ScheduledReminderEvaluator.noticeID(for: job, dayKey: "2026-12-27", isError: true)
        )
    }

    func testEvaluatorEmptyOutputAndForceNotify() {
        var job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")
        let executedAt = makeDate(2026, 12, 27, 8, 0, 0)

        let emptyResult = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            stdout: "   \n\t  ",
            executedAt: executedAt
        )
        XCTAssertEqual(
            ScheduledReminderEvaluator.evaluate(job: job, result: emptyResult, calendar: utcCalendar),
            .suppressed(reason: "输出为空")
        )

        // forceNotify overrides empty output suppression
        guard case .notify(let forcedEmptyNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: emptyResult,
            forceNotify: true,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected notify when forceNotify is true")
        }
        XCTAssertEqual(forcedEmptyNotice.body, "任务执行成功（无输出）")
        XCTAssertEqual(forcedEmptyNotice.style, .info)

        // forceNotify overrides pattern suppression
        let suppressedResult = ScheduledReminderJobExecutionResult(
            exitCode: 0,
            stdout: "暂无 2026-12-31 之后的新增公告。",
            executedAt: executedAt
        )
        guard case .notify(let forcedPatternNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: suppressedResult,
            forceNotify: true,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected notify when forceNotify overrides suppression pattern")
        }
        XCTAssertEqual(forcedPatternNotice.body, "暂无 2026-12-31 之后的新增公告。")

        // skipIfEmptyOutput == false notifies even when forceNotify is false
        job.skipIfEmptyOutput = false
        guard case .notify(let allowEmptyNotice) = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: emptyResult,
            forceNotify: false,
            calendar: utcCalendar
        ) else {
            return XCTFail("Expected notify when skipIfEmptyOutput is false")
        }
        XCTAssertEqual(allowEmptyNotice.body, "任务执行成功（无输出）")
    }

    func testStripANSICodesAndTruncateOutput() {
        let raw = "\u{001B}[32m发现新公告\u{001B}[0m · \u{001B}]0;title\u{0007}王紫薇"
        XCTAssertEqual(ScheduledReminderEvaluator.stripANSICodes(raw), "发现新公告 · 王紫薇")

        let manyLines = (1...100).map { "line \($0)" }.joined(separator: "\n")
        let lineTruncated = ScheduledReminderEvaluator.truncateOutput(manyLines, maxCharacters: 10_000, maxLines: 10)
        XCTAssertTrue(lineTruncated.hasPrefix("line 1\n"))
        XCTAssertTrue(lineTruncated.contains("line 10"))
        XCTAssertFalse(lineTruncated.contains("line 11"))
        XCTAssertTrue(lineTruncated.contains("截断"))

        let longText = String(repeating: "A", count: 200)
        let charTruncated = ScheduledReminderEvaluator.truncateOutput(longText, maxCharacters: 50, maxLines: 80)
        XCTAssertTrue(charTruncated.hasPrefix(String(repeating: "A", count: 50)))
        XCTAssertTrue(charTruncated.contains("截断"))
        XCTAssertLessThan(charTruncated.count, longText.count)
    }

    func testScheduleCalculatorNextFireAndMissedToday() {
        let job = ScheduledReminderJob.defaultWzwDailyCourtNoticeJob(homeDirectory: "/Users/alice")

        // Before 08:00 -> same day 08:00
        let before = makeDate(2026, 12, 27, 7, 30, 0)
        XCTAssertEqual(
            ScheduledReminderScheduleCalculator.nextFireDate(for: job, after: before, calendar: utcCalendar),
            makeDate(2026, 12, 27, 8, 0, 0)
        )

        // Exactly at 08:00 -> next day 08:00
        let exact = makeDate(2026, 12, 27, 8, 0, 0)
        XCTAssertEqual(
            ScheduledReminderScheduleCalculator.nextFireDate(for: job, after: exact, calendar: utcCalendar),
            makeDate(2026, 12, 28, 8, 0, 0)
        )

        // After 08:00 -> next day 08:00
        let after = makeDate(2026, 12, 27, 9, 15, 0)
        XCTAssertEqual(
            ScheduledReminderScheduleCalculator.nextFireDate(for: job, after: after, calendar: utcCalendar),
            makeDate(2026, 12, 28, 8, 0, 0)
        )

        // Disabled job -> nil
        var disabled = job
        disabled.enabled = false
        XCTAssertNil(
            ScheduledReminderScheduleCalculator.nextFireDate(for: disabled, after: before, calendar: utcCalendar)
        )

        // shouldRunMissedToday checks
        XCTAssertFalse(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: before,
                lastRunDay: nil,
                calendar: utcCalendar
            )
        )
        XCTAssertTrue(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: exact,
                lastRunDay: nil,
                calendar: utcCalendar
            )
        )
        XCTAssertTrue(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: after,
                lastRunDay: "2026-12-26",
                calendar: utcCalendar
            )
        )
        XCTAssertFalse(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: after,
                lastRunDay: "2026-12-27",
                calendar: utcCalendar
            )
        )
        XCTAssertFalse(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: disabled,
                now: after,
                lastRunDay: nil,
                calendar: utcCalendar
            )
        )
        var noCatchup = job
        noCatchup.runMissedToday = false
        XCTAssertFalse(
            ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: noCatchup,
                now: after,
                lastRunDay: nil,
                calendar: utcCalendar
            )
        )

        // Earliest fire date across multiple jobs
        var earlierJob = job
        earlierJob.id = "early"
        earlierJob.hour = 7
        earlierJob.minute = 45
        XCTAssertEqual(
            ScheduledReminderScheduleCalculator.nextEarliestFireDate(
                for: [disabled, job, earlierJob],
                after: before,
                calendar: utcCalendar
            ),
            makeDate(2026, 12, 27, 7, 45, 0)
        )
    }
}
