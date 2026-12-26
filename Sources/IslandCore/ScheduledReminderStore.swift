import Foundation

public enum ScheduledReminderEvaluator {
    private static let ansiEscapePattern = "\u{001B}\\[[0-9;?]*[ -/]*[@-~]|\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)"
    private static let truncationSuffix = "\n…（输出过长，已截断）"

    public static func stripANSICodes(_ text: String) -> String {
        guard text.contains("\u{001B}") else { return text }
        return text.replacingOccurrences(
            of: ansiEscapePattern,
            with: "",
            options: .regularExpression
        )
    }

    public static func truncateOutput(
        _ text: String,
        maxCharacters: Int = 3500,
        maxLines: Int = 80
    ) -> String {
        guard maxCharacters > 0, maxLines > 0 else { return "" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var truncated = false
        var working: String
        if lines.count > maxLines {
            working = lines.prefix(maxLines).joined(separator: "\n")
            truncated = true
        } else {
            working = text
        }
        if working.count > maxCharacters {
            working = String(working.prefix(maxCharacters))
            truncated = true
        }
        if truncated {
            return working + truncationSuffix
        }
        return working
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func noticeID(
        for job: ScheduledReminderJob,
        dayKey: String,
        isError: Bool = false
    ) -> String {
        _ = isError
        return "scheduled:\(job.id):\(dayKey)"
    }

    public static func evaluate(
        job: ScheduledReminderJob,
        result: ScheduledReminderJobExecutionResult,
        forceNotify: Bool = false,
        calendar: Calendar = .current
    ) -> ScheduledReminderEvaluation {
        let cleanStdout = stripANSICodes(result.stdout)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStderr = stripANSICodes(result.stderr)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [cleanStdout, cleanStderr]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let day = dayKey(for: result.executedAt, calendar: calendar)

        let matchedErrorPattern = !combined.isEmpty
            && matchesAnyPattern(combined, patterns: job.errorOutputPatterns)
        let isError = result.launchError != nil
            || result.timedOut
            || result.exitCode != 0
            || matchedErrorPattern

        if isError {
            var bodyParts: [String] = []
            if let launchError = result.launchError?.trimmingCharacters(in: .whitespacesAndNewlines),
               !launchError.isEmpty {
                bodyParts.append("启动失败：\(launchError)")
            }
            if result.timedOut {
                bodyParts.append("执行超时（超过 \(job.timeoutSeconds) 秒）")
            }
            if result.exitCode != 0 {
                bodyParts.append("退出码：\(result.exitCode)")
            }
            if !combined.isEmpty {
                bodyParts.append(truncateOutput(combined))
            } else if bodyParts.isEmpty {
                bodyParts.append("任务输出匹配异常规则，请检查日志。")
            }
            let notice = ExtensionNotice(
                id: noticeID(for: job, dayKey: day, isError: true),
                source: job.source,
                title: "\(job.noticeTitle) · 执行失败",
                body: bodyParts.joined(separator: "\n"),
                badgeText: "定时任务异常",
                company: job.company,
                priority: .high,
                style: .error,
                autoExpand: true,
                persistUntilDismissed: job.persistUntilDismissed,
                createdAt: result.executedAt
            )
            return .notify(notice)
        }

        if !forceNotify {
            if job.skipIfEmptyOutput && cleanStdout.isEmpty {
                return .suppressed(reason: "输出为空")
            }
            if !cleanStdout.isEmpty && matchesAnyPattern(cleanStdout, patterns: job.suppressOutputPatterns) {
                return .suppressed(reason: "无新增内容")
            }
        }

        let body = cleanStdout.isEmpty
            ? "任务执行成功（无输出）"
            : truncateOutput(cleanStdout)
        let notice = ExtensionNotice(
            id: noticeID(for: job, dayKey: day, isError: false),
            source: job.source,
            title: job.noticeTitle,
            body: body,
            badgeText: job.badgeText,
            company: job.company,
            priority: .high,
            style: .info,
            autoExpand: job.autoExpand,
            persistUntilDismissed: job.persistUntilDismissed,
            createdAt: result.executedAt
        )
        return .notify(notice)
    }

    private static func matchesAnyPattern(_ text: String, patterns: [String]) -> Bool {
        guard !text.isEmpty else { return false }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for pattern in patterns where !pattern.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                continue
            }
            if regex.firstMatch(in: text, range: fullRange) != nil {
                return true
            }
        }
        return false
    }
}

public enum ScheduledReminderScheduleCalculator {
    public static func nextFireDate(
        for job: ScheduledReminderJob,
        after now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        guard job.enabled,
              (0...23).contains(job.hour),
              (0...59).contains(job.minute) else {
            return nil
        }
        let target = DateComponents(hour: job.hour, minute: job.minute, second: 0)
        return calendar.nextDate(
            after: now,
            matching: target,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        )
    }

    public static func shouldRunMissedToday(
        job: ScheduledReminderJob,
        now: Date,
        lastRunDay: String?,
        calendar: Calendar = .current
    ) -> Bool {
        guard job.enabled,
              job.runMissedToday,
              (0...23).contains(job.hour),
              (0...59).contains(job.minute) else {
            return false
        }
        let todayKey = ScheduledReminderEvaluator.dayKey(for: now, calendar: calendar)
        guard lastRunDay != todayKey else {
            return false
        }
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = job.hour
        components.minute = job.minute
        components.second = 0
        guard let scheduledToday = calendar.date(from: components) else {
            return false
        }
        return now >= scheduledToday
    }

    public static func nextEarliestFireDate(
        for jobs: [ScheduledReminderJob],
        after now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        jobs.compactMap { nextFireDate(for: $0, after: now, calendar: calendar) }.min()
    }
}

public struct ScheduledReminderPersistence: Sendable {
    public let configURL: URL
    public let stateURL: URL

    public init(
        configURL: URL = URL(fileURLWithPath: IslandPaths.scheduledRemindersConfigPath),
        stateURL: URL = URL(fileURLWithPath: IslandPaths.scheduledRemindersStatePath)
    ) {
        self.configURL = configURL
        self.stateURL = stateURL
    }

    public func loadOrSeedJobs() -> [ScheduledReminderJob] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configURL.path) {
            let defaults = [ScheduledReminderJob.defaultWzwDailyCourtNoticeJob()]
            try? saveJobs(defaults)
            return defaults
        }
        guard let data = try? Data(contentsOf: configURL) else {
            return [ScheduledReminderJob.defaultWzwDailyCourtNoticeJob()]
        }
        let decoder = makeDecoder()
        if let jobs = try? decoder.decode([ScheduledReminderJob].self, from: data) {
            return jobs
        }
        return [ScheduledReminderJob.defaultWzwDailyCourtNoticeJob()]
    }

    public func saveJobs(_ jobs: [ScheduledReminderJob]) throws {
        try ensureParentDirectory(for: configURL)
        let data = try makeEncoder().encode(jobs)
        try data.write(to: configURL, options: [.atomic])
    }

    public func loadRunRecords() -> [String: ScheduledReminderJobRunRecord] {
        guard FileManager.default.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL) else {
            return [:]
        }
        let decoder = makeDecoder()
        return (try? decoder.decode([String: ScheduledReminderJobRunRecord].self, from: data)) ?? [:]
    }

    public func saveRunRecords(_ records: [String: ScheduledReminderJobRunRecord]) throws {
        try ensureParentDirectory(for: stateURL)
        let data = try makeEncoder().encode(records)
        try data.write(to: stateURL, options: [.atomic])
    }

    private func ensureParentDirectory(for url: URL) throws {
        let parentURL = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            try container.encode(style.format(date))
        }
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = try? fractionalStyle.parse(raw) {
                return date
            }
            let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            if let date = try? standardStyle.parse(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(raw)"
            )
        }
        return decoder
    }
}
