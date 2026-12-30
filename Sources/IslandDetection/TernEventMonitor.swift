import AppKit
import Darwin
import Foundation

public enum TernPaneState: String, Hashable, Codable, Sendable {
    case working = "working"
    case waitingInput = "waiting_input"
    case idle = "idle"
    case exited = "exited"
}

public enum TernEvent: Equatable, Sendable {
    case statusChanged(paneID: String, state: TernPaneState, outcome: String?)
    case paneClosed(paneID: String)
}

public enum TernEventParser {
    private struct TernPaneIdentifier: Decodable {
        let stringValue: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let boolValue = try? container.decode(Bool.self) {
                throw DecodingError.typeMismatch(
                    String.self,
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "Unexpected boolean pane identifier: \(boolValue)"
                    )
                )
            }
            if let intValue = try? container.decode(Int64.self) {
                self.stringValue = String(intValue)
                return
            }
            let rawString = try container.decode(String.self)
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Empty pane identifier string"
                )
            }
            self.stringValue = trimmed
        }
    }

    private struct RawTernEvent: Decodable {
        let event: String
        let pane: TernPaneIdentifier
        let state: String?
        let outcome: String?
    }

    public static func parseLine(_ line: String) -> TernEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawTernEvent.self, from: data) else {
            return nil
        }

        let paneID = raw.pane.stringValue
        switch raw.event {
        case "status_changed":
            guard let rawState = raw.state?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let state = TernPaneState(rawValue: rawState) else {
                return nil
            }
            let outcome = raw.outcome?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedOutcome = (outcome?.isEmpty == false) ? outcome : nil
            return .statusChanged(paneID: paneID, state: state, outcome: cleanedOutcome)
        case "pane_exited", "pane_closed", "pane_hibernated":
            return .paneClosed(paneID: paneID)
        default:
            return nil
        }
    }
}

private final class TernStreamSession: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let readHandle: FileHandle
    private let readFD: Int32
    private let startedAt: TimeInterval
    private let onEvents: @Sendable ([TernEvent]) -> Void
    private let onExit: @Sendable (_ session: TernStreamSession, _ receivedOutput: Bool, _ uptime: TimeInterval, _ terminatedByCaller: Bool) -> Void
    private var lineBuffer = Data()
    private var readBuffer = [UInt8](repeating: 0, count: 4096)
    private var didReceiveOutput = false
    private var didEOF = false
    private var didCloseHandle = false
    private var didTerminate = false
    private var didNotifyExit = false
    private var terminatedByCaller = false
    private var cancelled = false
    private var launched = false
    private var didRequestProcessKill = false

    init(
        process: Process,
        readHandle: FileHandle,
        onEvents: @escaping @Sendable ([TernEvent]) -> Void,
        onExit: @escaping @Sendable (_ session: TernStreamSession, _ receivedOutput: Bool, _ uptime: TimeInterval, _ terminatedByCaller: Bool) -> Void
    ) {
        self.process = process
        self.readHandle = readHandle
        self.readFD = readHandle.fileDescriptor
        self.startedAt = ProcessInfo.processInfo.systemUptime
        self.onEvents = onEvents
        self.onExit = onExit
    }

    func attachHandlers(on workQueue: DispatchQueue) {
        let existingFlags = Darwin.fcntl(readFD, F_GETFL)
        if existingFlags >= 0 {
            _ = Darwin.fcntl(readFD, F_SETFL, existingFlags | O_NONBLOCK)
        }

        readHandle.readabilityHandler = { [weak self] _ in
            self?.drainAvailableBytes()
        }

        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            let shouldScheduleEOFGrace = self.markTerminatedAndCheckGrace()
            if shouldScheduleEOFGrace {
                workQueue.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
                    self?.forceEOFAndFinalize()
                }
            }
        }
    }

    func launch(writeHandle: FileHandle, on workQueue: DispatchQueue) throws -> Bool {
        lock.lock()
        if cancelled || terminatedByCaller {
            closeHandleLocked()
            lock.unlock()
            try? writeHandle.close()
            return false
        }
        lock.unlock()

        do {
            try process.run()
        } catch {
            try? writeHandle.close()
            throw error
        }

        try? writeHandle.close()

        var shouldTerminateProcess = false
        lock.lock()
        launched = true
        if (cancelled || terminatedByCaller) && !didRequestProcessKill {
            didRequestProcessKill = true
            shouldTerminateProcess = true
        }
        lock.unlock()

        if shouldTerminateProcess {
            terminateProcess(on: workQueue)
            return false
        }
        return true
    }

    func terminate(on workQueue: DispatchQueue? = nil) {
        var exitInfo: (Bool, TimeInterval, Bool)?
        var shouldTerminateProcess = false

        lock.lock()
        if !cancelled {
            cancelled = true
            terminatedByCaller = true
            closeHandleLocked()
            lineBuffer.removeAll(keepingCapacity: false)
            didEOF = true
            if !didNotifyExit {
                didNotifyExit = true
                exitInfo = (didReceiveOutput, ProcessInfo.processInfo.systemUptime - startedAt, true)
            }
        }
        if launched && !didRequestProcessKill {
            didRequestProcessKill = true
            shouldTerminateProcess = true
        }
        lock.unlock()

        if shouldTerminateProcess {
            terminateProcess(on: workQueue)
        }

        if let exitInfo {
            onExit(self, exitInfo.0, exitInfo.1, exitInfo.2)
        }
    }

    private func terminateProcess(on workQueue: DispatchQueue?) {
        guard process.isRunning else {
            return
        }
        process.terminate()
        if let workQueue {
            let proc = process
            workQueue.asyncAfter(deadline: .now() + .milliseconds(200)) {
                if proc.isRunning && proc.processIdentifier > 0 {
                    Darwin.kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
    }

    private func drainAvailableBytes() {
        var eventsToForward: [TernEvent] = []
        var exitInfo: (Bool, TimeInterval, Bool)?

        lock.lock()
        if didCloseHandle || terminatedByCaller {
            lock.unlock()
            return
        }

        var reachedEOF = false
        while true {
            let bytesRead = readBuffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return Darwin.read(readFD, baseAddress, rawBuffer.count)
            }
            if bytesRead > 0 {
                didReceiveOutput = true
                lineBuffer.append(contentsOf: readBuffer[0..<bytesRead])
            } else if bytesRead == 0 {
                reachedEOF = true
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                reachedEOF = true
                break
            }
        }

        if reachedEOF {
            closeHandleLocked()
            eventsToForward = drainCompleteLinesLocked(includeTrailing: true)
            didEOF = true
            if didTerminate && !didNotifyExit {
                didNotifyExit = true
                exitInfo = (didReceiveOutput, ProcessInfo.processInfo.systemUptime - startedAt, terminatedByCaller)
            }
        } else {
            eventsToForward = drainCompleteLinesLocked(includeTrailing: false)
        }
        lock.unlock()

        if !eventsToForward.isEmpty {
            onEvents(eventsToForward)
        }
        if let exitInfo {
            onExit(self, exitInfo.0, exitInfo.1, exitInfo.2)
        }
    }

    private func markTerminatedAndCheckGrace() -> Bool {
        var exitInfo: (Bool, TimeInterval, Bool)?
        var shouldScheduleGrace = false

        lock.lock()
        didTerminate = true
        if didEOF && !didNotifyExit {
            didNotifyExit = true
            exitInfo = (didReceiveOutput, ProcessInfo.processInfo.systemUptime - startedAt, terminatedByCaller)
        } else if !didEOF && !terminatedByCaller {
            shouldScheduleGrace = true
        }
        lock.unlock()

        if let exitInfo {
            onExit(self, exitInfo.0, exitInfo.1, exitInfo.2)
        }
        return shouldScheduleGrace
    }

    private func forceEOFAndFinalize() {
        var trailingEvents: [TernEvent] = []
        var exitInfo: (Bool, TimeInterval, Bool)?

        lock.lock()
        closeHandleLocked()
        if !terminatedByCaller {
            trailingEvents = drainCompleteLinesLocked(includeTrailing: true)
        } else {
            lineBuffer.removeAll(keepingCapacity: false)
        }
        didEOF = true
        if (didTerminate || terminatedByCaller) && !didNotifyExit {
            didNotifyExit = true
            exitInfo = (didReceiveOutput, ProcessInfo.processInfo.systemUptime - startedAt, terminatedByCaller)
        }
        lock.unlock()

        if !trailingEvents.isEmpty {
            onEvents(trailingEvents)
        }
        if let exitInfo {
            onExit(self, exitInfo.0, exitInfo.1, exitInfo.2)
        }
    }

    private func closeHandleLocked() {
        guard !didCloseHandle else {
            return
        }
        didCloseHandle = true
        readHandle.readabilityHandler = nil
        try? readHandle.close()
    }

    private func drainCompleteLinesLocked(includeTrailing: Bool) -> [TernEvent] {
        var parsed: [TernEvent] = []
        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            let rawLineData = lineBuffer[..<newlineIndex]
            lineBuffer.removeSubrange(...newlineIndex)
            if let event = parseLineData(rawLineData) {
                parsed.append(event)
            }
        }
        if includeTrailing && !lineBuffer.isEmpty {
            let trailingData = lineBuffer
            lineBuffer.removeAll(keepingCapacity: false)
            if let event = parseLineData(trailingData) {
                parsed.append(event)
            }
        }
        return parsed
    }

    private func parseLineData(_ data: Data) -> TernEvent? {
        guard !data.isEmpty else {
            return nil
        }
        var slice = data
        if slice.last == 0x0D {
            slice.removeLast()
        }
        guard !slice.isEmpty else {
            return nil
        }
        let line = String(decoding: slice, as: UTF8.self)
        return TernEventParser.parseLine(line)
    }
}

private final class TernProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var activeSession: TernStreamSession?

    func replaceActive(_ session: TernStreamSession?, workQueue: DispatchQueue? = nil) {
        lock.lock()
        let previous = activeSession
        activeSession = session
        lock.unlock()
        previous?.terminate(on: workQueue)
    }

    func clearIfMatching(_ session: TernStreamSession) {
        lock.lock()
        if activeSession === session {
            activeSession = nil
        }
        lock.unlock()
    }

    func terminateActive(workQueue: DispatchQueue? = nil) {
        replaceActive(nil, workQueue: workQueue)
    }
}

@MainActor
public final class TernEventMonitor {
    public nonisolated static let eventFilterArguments: [String] = [
        "events",
        "--filter",
        "status_changed,pane_exited,pane_closed,pane_hibernated"
    ]

    private nonisolated static let reconnectBackoffSeconds: [TimeInterval] = [1.0, 2.0, 5.0, 15.0]
    private nonisolated static let missingExecutableBackoffSeconds: [TimeInterval] = [5.0, 15.0, 30.0, 60.0]
    private nonisolated static let healthySessionResetThreshold: TimeInterval = 5.0

    public var onEvent: ((TernEvent) -> Void)?
    public private(set) var isRunning = false
    public private(set) var isScreenAsleep = false

    private let executableResolver: @Sendable () -> String?
    private let notificationCenter: NotificationCenter
    private let workQueue = DispatchQueue(label: "ai-dynamic-island.tern-event-monitor", qos: .utility)
    private let processBox = TernProcessBox()
    private nonisolated(unsafe) var observerTokens: [NSObjectProtocol] = []
    private var reconnectTask: Task<Void, Never>?
    private var streamGeneration: UInt64 = 0
    private var backoffIndex = 0
    private var missingExecutableBackoffIndex = 0

    public init(
        executableResolver: @escaping @Sendable () -> String? = { LiveTerminalMetadataResolver.resolveTernExecutable() },
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.executableResolver = executableResolver
        self.notificationCenter = notificationCenter
    }

    deinit {
        reconnectTask?.cancel()
        processBox.terminateActive()
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
    }

    public func start() {
        guard !isRunning else {
            return
        }

        isRunning = true
        backoffIndex = 0
        missingExecutableBackoffIndex = 0
        registerWorkspaceObservers()

        if !isScreenAsleep {
            beginStream()
        }
    }

    public func stop() {
        guard isRunning else {
            return
        }

        isRunning = false
        streamGeneration &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
        processBox.terminateActive(workQueue: workQueue)
        unregisterWorkspaceObservers()
    }

    private func registerWorkspaceObservers() {
        guard observerTokens.isEmpty else {
            return
        }

        let sleepToken = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenSleep()
            }
        }

        let wakeToken = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenWake()
            }
        }

        observerTokens = [sleepToken, wakeToken]
    }

    private func unregisterWorkspaceObservers() {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    private func handleScreenSleep() {
        isScreenAsleep = true
        streamGeneration &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
        processBox.terminateActive(workQueue: workQueue)
    }

    private func handleScreenWake() {
        isScreenAsleep = false
        guard isRunning else {
            return
        }

        backoffIndex = 0
        missingExecutableBackoffIndex = 0
        beginStream()
    }

    private func beginStream() {
        guard isRunning, !isScreenAsleep else {
            return
        }

        streamGeneration &+= 1
        let generation = streamGeneration
        reconnectTask?.cancel()
        reconnectTask = nil
        processBox.terminateActive(workQueue: workQueue)

        let resolver = executableResolver
        let processBox = self.processBox
        let workQueue = self.workQueue

        workQueue.async { [weak self] in
            guard let executable = resolver()?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !executable.isEmpty else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handleStreamEnded(
                            generation: generation,
                            resetBackoff: false,
                            executableMissing: true
                        )
                    }
                }
                return
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = Self.eventFilterArguments

            let stdoutPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            let session = TernStreamSession(
                process: process,
                readHandle: stdoutPipe.fileHandleForReading,
                onEvents: { [weak self] events in
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.deliverEvents(events, generation: generation)
                        }
                    }
                },
                onExit: { [weak self] finishedSession, receivedOutput, uptime, terminatedByCaller in
                    processBox.clearIfMatching(finishedSession)
                    guard !terminatedByCaller else {
                        return
                    }
                    let shouldReset = receivedOutput || uptime >= Self.healthySessionResetThreshold
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.handleStreamEnded(generation: generation, resetBackoff: shouldReset)
                        }
                    }
                }
            )

            let didLaunch: Bool
            do {
                session.attachHandlers(on: workQueue)
                processBox.replaceActive(session, workQueue: workQueue)
                didLaunch = try session.launch(
                    writeHandle: stdoutPipe.fileHandleForWriting,
                    on: workQueue
                )
            } catch {
                processBox.clearIfMatching(session)
                session.terminate(on: workQueue)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.handleStreamEnded(generation: generation, resetBackoff: false)
                    }
                }
                return
            }

            guard didLaunch else {
                processBox.clearIfMatching(session)
                return
            }

            // Re-check if stopped/slept while spawning off-main.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else {
                        processBox.clearIfMatching(session)
                        session.terminate(on: workQueue)
                        return
                    }
                    guard self.isRunning, !self.isScreenAsleep, self.streamGeneration == generation else {
                        processBox.clearIfMatching(session)
                        session.terminate(on: workQueue)
                        return
                    }
                }
            }
        }
    }

    private func deliverEvents(_ events: [TernEvent], generation: UInt64) {
        guard isRunning, !isScreenAsleep, streamGeneration == generation else {
            return
        }
        for event in events {
            guard isRunning, !isScreenAsleep, streamGeneration == generation else {
                break
            }
            onEvent?(event)
        }
    }

    private func handleStreamEnded(
        generation: UInt64,
        resetBackoff: Bool,
        executableMissing: Bool = false
    ) {
        guard isRunning, !isScreenAsleep, streamGeneration == generation else {
            return
        }

        let delay: TimeInterval
        if executableMissing {
            delay = Self.missingExecutableBackoffSeconds[
                min(missingExecutableBackoffIndex, Self.missingExecutableBackoffSeconds.count - 1)
            ]
            if missingExecutableBackoffIndex < Self.missingExecutableBackoffSeconds.count - 1 {
                missingExecutableBackoffIndex += 1
            }
        } else {
            missingExecutableBackoffIndex = 0
            if resetBackoff {
                backoffIndex = 0
            }

            delay = Self.reconnectBackoffSeconds[min(backoffIndex, Self.reconnectBackoffSeconds.count - 1)]
            if backoffIndex < Self.reconnectBackoffSeconds.count - 1 {
                backoffIndex += 1
            }
        }

        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else {
                return
            }
            guard self.isRunning, !self.isScreenAsleep, self.streamGeneration == generation else {
                return
            }
            self.beginStream()
        }
    }
}
