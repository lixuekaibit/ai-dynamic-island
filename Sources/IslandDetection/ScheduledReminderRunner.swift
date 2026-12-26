import AppKit
import Darwin
import Foundation
import IslandCore

public protocol ScheduledReminderCommandExecutor: Sendable {
    func execute(_ job: ScheduledReminderJob) async -> ScheduledReminderJobExecutionResult
}

public struct ProcessScheduledReminderExecutor: ScheduledReminderCommandExecutor, Sendable {
    public init() {}

    public func execute(_ job: ScheduledReminderJob) async -> ScheduledReminderJobExecutionResult {
        let executedAt = Date()
        let rawExecutable = job.executable.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedExecutable = Self.expandTilde(rawExecutable)

        guard !expandedExecutable.isEmpty else {
            return ScheduledReminderJobExecutionResult(
                exitCode: -1,
                stdout: "",
                stderr: "",
                timedOut: false,
                launchError: "找不到可执行文件：",
                executedAt: executedAt
            )
        }

        let environment = Self.augmentedEnvironment(from: ProcessInfo.processInfo.environment)
        let executableURL: URL
        let arguments: [String]

        if expandedExecutable.contains("/") {
            guard Self.isExecutableRegularFile(atPath: expandedExecutable) else {
                return ScheduledReminderJobExecutionResult(
                    exitCode: -1,
                    stdout: "",
                    stderr: "",
                    timedOut: false,
                    launchError: "找不到可执行文件：\(expandedExecutable)",
                    executedAt: executedAt
                )
            }
            executableURL = URL(fileURLWithPath: expandedExecutable)
            arguments = job.arguments
        } else {
            guard Self.findExecutableInPATH(expandedExecutable, pathValue: environment["PATH"]) != nil else {
                return ScheduledReminderJobExecutionResult(
                    exitCode: -1,
                    stdout: "",
                    stderr: "",
                    timedOut: false,
                    launchError: "找不到可执行文件：\(expandedExecutable)",
                    executedAt: executedAt
                )
            }
            executableURL = URL(fileURLWithPath: "/usr/bin/env")
            arguments = [expandedExecutable] + job.arguments
        }

        let workingDirectoryURL = Self.resolveWorkingDirectory(job.workingDirectory)
        let timeoutSeconds = max(1, job.timeoutSeconds)

        return await withCheckedContinuation { continuation in
            let runnerQueue = DispatchQueue.global(qos: .utility)
            runnerQueue.async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments
                process.environment = environment
                if let workingDirectoryURL {
                    process.currentDirectoryURL = workingDirectoryURL
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                process.standardInput = FileHandle.nullDevice

                let state = ProcessExecutionState()
                let exitGroup = DispatchGroup()
                exitGroup.enter()

                process.terminationHandler = { _ in
                    if state.markTerminated() {
                        exitGroup.leave()
                    }
                }

                do {
                    try process.run()
                } catch {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    process.terminationHandler = nil
                    continuation.resume(
                        returning: ScheduledReminderJobExecutionResult(
                            exitCode: -1,
                            stdout: "",
                            stderr: "",
                            timedOut: false,
                            launchError: error.localizedDescription,
                            executedAt: executedAt
                        )
                    )
                    return
                }

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer {
                        try? stdoutPipe.fileHandleForReading.close()
                        readGroup.leave()
                    }
                    do {
                        let data = try stdoutPipe.fileHandleForReading.readToEnd() ?? Data()
                        state.setStdout(data)
                    } catch {
                        // Leave stdout empty/partial if stream closed unexpectedly.
                    }
                }

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer {
                        try? stderrPipe.fileHandleForReading.close()
                        readGroup.leave()
                    }
                    do {
                        let data = try stderrPipe.fileHandleForReading.readToEnd() ?? Data()
                        state.setStderr(data)
                    } catch {
                        // Leave stderr empty/partial if stream closed unexpectedly.
                    }
                }

                let timeoutWorkItem = DispatchWorkItem {
                    guard !state.isTerminated() else {
                        return
                    }
                    state.markTimedOut()
                    process.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(500)) {
                        guard !state.isTerminated(), process.isRunning else {
                            return
                        }
                        let pid = process.processIdentifier
                        if pid > 1 {
                            _ = Darwin.kill(pid, SIGKILL)
                        }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + .seconds(timeoutSeconds),
                    execute: timeoutWorkItem
                )

                exitGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                    timeoutWorkItem.cancel()
                    let timedOut = state.didTimeOut()
                    if timedOut {
                        _ = readGroup.wait(timeout: .now() + .seconds(1))
                        guard state.claimResume() else { return }
                        let snapshot = state.snapshot()
                        continuation.resume(
                            returning: ScheduledReminderJobExecutionResult(
                                exitCode: process.terminationStatus,
                                stdout: String(decoding: snapshot.stdout, as: UTF8.self),
                                stderr: String(decoding: snapshot.stderr, as: UTF8.self),
                                timedOut: snapshot.timedOut,
                                launchError: nil,
                                executedAt: executedAt
                            )
                        )
                    } else {
                        readGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                            guard state.claimResume() else { return }
                            let snapshot = state.snapshot()
                            continuation.resume(
                                returning: ScheduledReminderJobExecutionResult(
                                    exitCode: process.terminationStatus,
                                    stdout: String(decoding: snapshot.stdout, as: UTF8.self),
                                    stderr: String(decoding: snapshot.stderr, as: UTF8.self),
                                    timedOut: snapshot.timedOut,
                                    launchError: nil,
                                    executedAt: executedAt
                                )
                            )
                        }
                    }
                }
            }
        }
    }

    private static func expandTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fm.isExecutableFile(atPath: path)
    }

    private static func findExecutableInPATH(_ name: String, pathValue: String?) -> String? {
        guard let pathValue, !pathValue.isEmpty else {
            return nil
        }
        for directory in pathValue.split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
                .path
            if isExecutableRegularFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func resolveWorkingDirectory(_ rawPath: String?) -> URL? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = expandTilde(trimmed)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    private static func augmentedEnvironment(from base: [String: String]) -> [String: String] {
        var env = base
        let home = NSHomeDirectory()
        let fallbackPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var entries = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var seen = Set(entries)
        for path in fallbackPaths where !seen.contains(path) {
            entries.append(path)
            seen.insert(path)
        }
        env["PATH"] = entries.joined(separator: ":")
        return env
    }
}

private final class ProcessExecutionState: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var timedOut = false
    private var terminated = false
    private var resumed = false

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    func didTimeOut() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    func markTerminated() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !terminated else { return false }
        terminated = true
        return true
    }

    func isTerminated() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func claimResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        return true
    }

    func snapshot() -> (stdout: Data, stderr: Data, timedOut: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (stdoutData, stderrData, timedOut)
    }
}

@MainActor
public final class ScheduledReminderScheduler {
    private let persistence: ScheduledReminderPersistence
    private let executor: any ScheduledReminderCommandExecutor
    private let calendar: Calendar
    private let nowProvider: @Sendable () -> Date
    private let wakeCatchUpDelay: Duration
    private let workspaceNotificationCenter: NotificationCenter
    private let notificationCenter: NotificationCenter

    public private(set) var jobs: [ScheduledReminderJob] = []
    public private(set) var runRecords: [String: ScheduledReminderJobRunRecord] = [:]
    public private(set) var runningJobIDs: Set<String> = []
    public var onNoticeGenerated: (@MainActor (ExtensionNotice) -> Void)?

    private var isRunning = false
    private var scheduleTask: Task<Void, Never>?
    private var wakeCatchUpTask: Task<Void, Never>?
    private var launchCatchUpTask: Task<Void, Never>?
    private nonisolated(unsafe) var workspaceObserverTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var systemObserverTokens: [NSObjectProtocol] = []

    public init(
        persistence: ScheduledReminderPersistence = ScheduledReminderPersistence(),
        executor: any ScheduledReminderCommandExecutor = ProcessScheduledReminderExecutor(),
        calendar: Calendar = .current,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        wakeCatchUpDelay: Duration = .seconds(5),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        notificationCenter: NotificationCenter = .default
    ) {
        self.persistence = persistence
        self.executor = executor
        self.calendar = calendar
        self.nowProvider = nowProvider
        self.wakeCatchUpDelay = wakeCatchUpDelay
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.notificationCenter = notificationCenter
    }

    deinit {
        for token in workspaceObserverTokens {
            workspaceNotificationCenter.removeObserver(token)
        }
        for token in systemObserverTokens {
            notificationCenter.removeObserver(token)
        }
    }

    public func start() {
        guard !isRunning else {
            return
        }
        isRunning = true
        jobs = persistence.loadOrSeedJobs()
        runRecords = persistence.loadRunRecords()
        registerObservers()
        rescheduleNextFire(after: nowProvider())

        launchCatchUpTask?.cancel()
        launchCatchUpTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.isRunning else { return }
            await self.runMissedJobs()
            guard !Task.isCancelled, self.isRunning else { return }
            self.rescheduleNextFire(after: self.nowProvider())
        }
    }

    public func stop() {
        isRunning = false
        scheduleTask?.cancel()
        scheduleTask = nil
        wakeCatchUpTask?.cancel()
        wakeCatchUpTask = nil
        launchCatchUpTask?.cancel()
        launchCatchUpTask = nil
        unregisterObservers()
    }

    public func reloadJobs() {
        jobs = persistence.loadOrSeedJobs()
        runRecords = persistence.loadRunRecords()
        if isRunning {
            rescheduleNextFire(after: nowProvider())
        }
    }

    public func setJobEnabled(id: String, enabled: Bool) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else {
            return
        }
        jobs[index].enabled = enabled
        do {
            try persistence.saveJobs(jobs)
        } catch {
            fputs("AIDynamicIsland: failed to save scheduled reminder jobs: \(error)\n", stderr)
        }
        if isRunning {
            rescheduleNextFire(after: nowProvider())
        }
    }

    @discardableResult
    public func runJobNow(id: String, forceNotify: Bool = false) async -> ScheduledReminderEvaluation? {
        guard let job = jobs.first(where: { $0.id == id }) else {
            return nil
        }
        guard !runningJobIDs.contains(id) else {
            return nil
        }
        runningJobIDs.insert(id)
        defer { runningJobIDs.remove(id) }

        let result = await executor.execute(job)
        let evaluation = ScheduledReminderEvaluator.evaluate(
            job: job,
            result: result,
            forceNotify: forceNotify,
            calendar: calendar
        )

        let recordTime = nowProvider()
        let todayKey = ScheduledReminderEvaluator.dayKey(for: recordTime, calendar: calendar)
        let (status, summary): (String, String?) = {
            switch evaluation {
            case .notify(let notice):
                let status = notice.style == .error ? "error" : "notified"
                return (status, Self.summarize(notice.body))
            case .suppressed(let reason):
                return ("suppressed", reason)
            }
        }()

        if !forceNotify {
            runRecords[id] = ScheduledReminderJobRunRecord(
                jobID: id,
                lastRunDay: todayKey,
                lastRunAt: recordTime,
                lastStatus: status,
                lastSummary: summary
            )
            saveRunRecords()
        } else {
            // Preserve previous lastRunDay so previewing before scheduled time will not skip the real daily run.
            let preservedDay = runRecords[id]?.lastRunDay ?? ""
            runRecords[id] = ScheduledReminderJobRunRecord(
                jobID: id,
                lastRunDay: preservedDay,
                lastRunAt: recordTime,
                lastStatus: status,
                lastSummary: summary
            )
            saveRunRecords()
        }

        if case .notify(let notice) = evaluation {
            onNoticeGenerated?(notice)
        }

        return evaluation
    }

    public func handleWakeOrClockChange() {
        wakeCatchUpTask?.cancel()
        wakeCatchUpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.wakeCatchUpDelay > .zero {
                try? await Task.sleep(for: self.wakeCatchUpDelay)
            }
            guard !Task.isCancelled else { return }
            await self.runMissedJobs()
            guard !Task.isCancelled, self.isRunning else { return }
            self.rescheduleNextFire(after: self.nowProvider())
        }
    }

    private func runMissedJobs() async {
        let now = nowProvider()
        let dueIDs = jobs.compactMap { job -> String? in
            let lastRunDay = runRecords[job.id]?.lastRunDay
            guard ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: now,
                lastRunDay: lastRunDay,
                calendar: calendar
            ) else {
                return nil
            }
            return job.id
        }

        for id in dueIDs {
            guard !Task.isCancelled else { return }
            _ = await runJobNow(id: id, forceNotify: false)
        }
    }

    private func runScheduledJobs(scheduledFrom: Date, firedAt: Date) async {
        let todayKey = ScheduledReminderEvaluator.dayKey(for: firedAt, calendar: calendar)
        let dueIDs = jobs.compactMap { job -> String? in
            guard job.enabled else { return nil }
            let lastRunDay = runRecords[job.id]?.lastRunDay
            guard lastRunDay != todayKey else { return nil }
            if ScheduledReminderScheduleCalculator.shouldRunMissedToday(
                job: job,
                now: firedAt,
                lastRunDay: lastRunDay,
                calendar: calendar
            ) {
                return job.id
            }
            if let scheduledFire = ScheduledReminderScheduleCalculator.nextFireDate(
                for: job,
                after: scheduledFrom,
                calendar: calendar
            ), scheduledFire <= firedAt {
                return job.id
            }
            return nil
        }

        for id in dueIDs {
            guard !Task.isCancelled else { return }
            _ = await runJobNow(id: id, forceNotify: false)
        }
    }

    private func rescheduleNextFire(after referenceDate: Date) {
        scheduleTask?.cancel()
        scheduleTask = nil

        guard isRunning,
              let nextFireDate = ScheduledReminderScheduleCalculator.nextEarliestFireDate(
                  for: jobs,
                  after: referenceDate,
                  calendar: calendar
              ) else {
            return
        }

        let waitSeconds = max(0, nextFireDate.timeIntervalSince(referenceDate))
        scheduleTask = Task { @MainActor [weak self] in
            if waitSeconds > 0 {
                try? await Task.sleep(for: .seconds(waitSeconds))
            }
            guard !Task.isCancelled, let self, self.isRunning else { return }
            let firedAt = self.nowProvider()
            let effectiveFiredAt = max(firedAt, nextFireDate)
            await self.runScheduledJobs(scheduledFrom: referenceDate, firedAt: effectiveFiredAt)
            guard !Task.isCancelled, self.isRunning else { return }
            self.rescheduleNextFire(after: effectiveFiredAt.addingTimeInterval(1))
        }
    }

    private func registerObservers() {
        if workspaceObserverTokens.isEmpty {
            let wakeToken = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWakeOrClockChange()
                }
            }
            workspaceObserverTokens = [wakeToken]
        }

        if systemObserverTokens.isEmpty {
            let clockToken = notificationCenter.addObserver(
                forName: NSNotification.Name.NSSystemClockDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWakeOrClockChange()
                }
            }
            systemObserverTokens = [clockToken]
        }
    }

    private func unregisterObservers() {
        for token in workspaceObserverTokens {
            workspaceNotificationCenter.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()

        for token in systemObserverTokens {
            notificationCenter.removeObserver(token)
        }
        systemObserverTokens.removeAll()
    }

    private func saveRunRecords() {
        do {
            try persistence.saveRunRecords(runRecords)
        } catch {
            fputs("AIDynamicIsland: failed to save scheduled reminder run records: \(error)\n", stderr)
        }
    }

    private static func summarize(_ text: String, maxCharacters: Int = 120) -> String? {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let firstLine, !firstLine.isEmpty else {
            return nil
        }
        if firstLine.count <= maxCharacters {
            return firstLine
        }
        return String(firstLine.prefix(maxCharacters)) + "…"
    }
}
