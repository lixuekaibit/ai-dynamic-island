import Darwin
import Foundation

public struct ResolvedMultiplexerPane: Hashable, Sendable {
    public var paneID: String
    public var paneTitle: String?
    public var tabName: String?
    public var sessionName: String?
    public var isSplitPane: Bool
    public var programTitle: String?
    public var programState: String?

    public init(
        paneID: String,
        paneTitle: String? = nil,
        tabName: String? = nil,
        sessionName: String? = nil,
        isSplitPane: Bool = false,
        programTitle: String? = nil,
        programState: String? = nil
    ) {
        self.paneID = paneID
        self.paneTitle = paneTitle
        self.tabName = tabName
        self.sessionName = sessionName
        self.isSplitPane = isSplitPane
        self.programTitle = programTitle
        self.programState = programState
    }
}

public protocol TerminalMetadataResolving: Sendable {
    func resolveZellijPanes(
        sessionName: String,
        zellijExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane]

    func resolveTmuxPanes(
        socketPath: String?,
        tmuxExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane]

    func resolveTernPanes(
        ternExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane]
}

public extension TerminalMetadataResolving {
    func resolveTernPanes(
        ternExecutableHint: String?
    ) -> [String: ResolvedMultiplexerPane] {
        [:]
    }
}

public enum TerminalMetadataParser {
    private static let ternAntigravityTitlePrefixes = [
        "antigravity cli · ",
        "antigravity · "
    ]

    private struct TernIdentifier: Decodable {
        let stringValue: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let boolValue = try? container.decode(Bool.self) {
                throw DecodingError.typeMismatch(
                    String.self,
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "Unexpected boolean identifier: \(boolValue)"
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
                    debugDescription: "Empty identifier string"
                )
            }
            self.stringValue = trimmed
        }
    }

    private struct TernExitedField: Decodable {
        let isExited: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self.isExited = false
            } else if let boolValue = try? container.decode(Bool.self) {
                self.isExited = boolValue
            } else {
                self.isExited = true
            }
        }
    }

    private struct TernInspectSnapshot: Decodable {
        let sessions: [TernSessionRecord]?
        let panes: [TernPaneRecord]?
    }

    private struct TernSessionRecord: Decodable {
        let name: String?
        let tabs: [TernTabRecord]?
    }

    private struct TernTabRecord: Decodable {
        let number: Int?
        let name: String?
        let blocks: [TernBlockRecord]?
    }

    private struct TernBlockRecord: Decodable {
        let id: TernIdentifier
        let title: String?
        let exited: TernExitedField?
        let hibernated: Bool?
        let live: Bool?
    }

    private struct TernPaneRecord: Decodable {
        let pane: TernIdentifier
        let title: String?
        let working: Bool?
        let exited: TernExitedField?
        let hibernated: Bool?
    }
    private struct ProgramStatusRecord: Decodable {
        let app: String?
        let state: String?
        let title: String?
    }

    private struct ZellijPaneRecord: Decodable {
        let id: Int
        let isPlugin: Bool?
        let title: String?
        let tabID: Int?
        let tabPosition: Int?
        let tabName: String?
        let exited: Bool?
        let programStatus: [ProgramStatusRecord]?

        private enum CodingKeys: String, CodingKey {
            case id
            case isPlugin = "is_plugin"
            case title
            case tabID = "tab_id"
            case tabPosition = "tab_position"
            case tabName = "tab_name"
            case exited
            case programStatus = "program_status"
        }
    }

    public static func parseZellijListPanesJSON(_ data: Data) -> [String: ResolvedMultiplexerPane] {
        guard !data.isEmpty,
              let records = try? JSONDecoder().decode([ZellijPaneRecord].self, from: data) else {
            return [:]
        }

        let liveTerminalRecords = records.filter { record in
            record.isPlugin != true && record.exited != true
        }

        var paneCountsByTab: [Int: Int] = [:]
        for record in liveTerminalRecords {
            let tabKey = record.tabID ?? record.tabPosition ?? -1
            paneCountsByTab[tabKey, default: 0] += 1
        }

        var resolved: [String: ResolvedMultiplexerPane] = [:]
        resolved.reserveCapacity(liveTerminalRecords.count)

        for record in liveTerminalRecords {
            let paneID = String(record.id)
            let tabKey = record.tabID ?? record.tabPosition ?? -1
            let panesInTab = paneCountsByTab[tabKey] ?? 1
            let program = extractProgramStatus(from: record.programStatus)
            resolved[paneID] = ResolvedMultiplexerPane(
                paneID: paneID,
                paneTitle: trimmedNonEmpty(record.title),
                tabName: trimmedNonEmpty(record.tabName),
                sessionName: nil,
                isSplitPane: panesInTab > 1,
                programTitle: program.title,
                programState: program.state
            )
        }

        return resolved
    }

    public static func parseTmuxListPanesOutput(_ output: String) -> [String: ResolvedMultiplexerPane] {
        guard !output.isEmpty else {
            return [:]
        }

        var resolved: [String: ResolvedMultiplexerPane] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let fields = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5,
                  let paneID = trimmedNonEmpty(String(fields[0])) else {
                continue
            }

            let paneTitle = trimmedNonEmpty(String(fields[1]))
            let tabName = trimmedNonEmpty(String(fields[2]))
            let sessionName = trimmedNonEmpty(String(fields[3]))
            let windowPanes = Int(fields[4].trimmingCharacters(in: .whitespaces)) ?? 1

            resolved[paneID] = ResolvedMultiplexerPane(
                paneID: paneID,
                paneTitle: paneTitle,
                tabName: tabName,
                sessionName: sessionName,
                isSplitPane: windowPanes > 1
            )
        }

        return resolved
    }

    public static func parseTernInspectJSON(_ data: Data) -> [String: ResolvedMultiplexerPane] {
        guard !data.isEmpty,
              let snapshot = try? JSONDecoder().decode(TernInspectSnapshot.self, from: data) else {
            return [:]
        }

        var paneRecordsByID: [String: TernPaneRecord] = [:]
        for record in snapshot.panes ?? [] {
            paneRecordsByID[record.pane.stringValue] = record
        }

        var resolved: [String: ResolvedMultiplexerPane] = [:]
        for session in snapshot.sessions ?? [] {
            let sessionName = trimmedNonEmpty(session.name)
            for tab in session.tabs ?? [] {
                let tabName = trimmedNonEmpty(tab.name) ?? tab.number.map { "Tab \($0)" }
                let liveBlocks = (tab.blocks ?? []).filter { block in
                    guard block.exited?.isExited != true,
                          block.hibernated != true,
                          block.live != false else {
                        return false
                    }
                    if let paneRecord = paneRecordsByID[block.id.stringValue],
                       paneRecord.exited?.isExited == true || paneRecord.hibernated == true {
                        return false
                    }
                    return true
                }
                let isSplitPane = liveBlocks.count > 1

                for block in liveBlocks {
                    let paneID = block.id.stringValue
                    let paneRecord = paneRecordsByID[paneID]
                    let paneTitle = trimmedNonEmpty(block.title) ?? trimmedNonEmpty(paneRecord?.title)
                    let programTitle = extractTernProgramTitle(from: paneTitle)
                    let programState = paneRecord.map { $0.working == true ? "working" : "idle" }

                    resolved[paneID] = ResolvedMultiplexerPane(
                        paneID: paneID,
                        paneTitle: paneTitle,
                        tabName: tabName,
                        sessionName: sessionName,
                        isSplitPane: isSplitPane,
                        programTitle: programTitle,
                        programState: programState
                    )
                }
            }
        }

        return resolved
    }

    public static func extractTmuxSocketPath(from rawTMUX: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(rawTMUX),
              let firstField = trimmed.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return nil
        }
        return trimmedNonEmpty(String(firstField))
    }

    private static func extractProgramStatus(
        from statuses: [ProgramStatusRecord]?
    ) -> (title: String?, state: String?) {
        guard let statuses, !statuses.isEmpty else {
            return (nil, nil)
        }
        let preferred = statuses.first {
            trimmedNonEmpty($0.app)?.lowercased() == "antigravity"
        } ?? statuses.first {
            trimmedNonEmpty($0.title) != nil
        }
        guard let preferred else {
            return (nil, nil)
        }
        return (
            title: trimmedNonEmpty(preferred.title),
            state: trimmedNonEmpty(preferred.state)
        )
    }

    private static func extractTernProgramTitle(from paneTitle: String?) -> String? {
        guard let title = trimmedNonEmpty(paneTitle) else {
            return nil
        }
        let lowered = title.lowercased()
        for prefix in ternAntigravityTitlePrefixes {
            if lowered.hasPrefix(prefix) {
                let stripped = String(title.dropFirst(prefix.count))
                return trimmedNonEmpty(stripped)
            }
            let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
            if lowered == trimmedPrefix {
                return nil
            }
        }
        return title
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public struct LiveTerminalMetadataResolver: TerminalMetadataResolving {
    public static let defaultCommandTimeout: TimeInterval = 0.8
    private static let maxOutputBytes = 4 * 1024 * 1024

    public let timeout: TimeInterval

    public init(timeout: TimeInterval = defaultCommandTimeout) {
        self.timeout = max(0.1, timeout)
    }

    public static func resolveZellijExecutable(hint: String? = nil) -> String? {
        let candidates: [String?] = [
            hint,
            "/opt/homebrew/bin/zellij",
            "/usr/local/bin/zellij",
            "\(NSHomeDirectory())/.cargo/bin/zellij",
            "/usr/bin/zellij"
        ]
        return firstExecutablePath(in: candidates)
    }

    public static func resolveTmuxExecutable(hint: String? = nil) -> String? {
        let candidates: [String?] = [
            hint,
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
            "/usr/bin/tmux"
        ]
        return firstExecutablePath(in: candidates)
    }

    public static func resolveTernExecutable(hint: String? = nil) -> String? {
        let candidates: [String?] = [
            hint,
            "/Applications/Tern.app/Contents/MacOS/tern",
            "\(NSHomeDirectory())/Applications/Tern.app/Contents/MacOS/tern",
            "/opt/homebrew/bin/tern",
            "/usr/local/bin/tern"
        ]
        return firstExecutablePath(in: candidates)
    }

    public func resolveZellijPanes(
        sessionName: String,
        zellijExecutableHint: String? = nil
    ) -> [String: ResolvedMultiplexerPane] {
        let trimmedSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSession.isEmpty,
              let executable = Self.resolveZellijExecutable(hint: zellijExecutableHint),
              let data = Self.runCommand(
                executable: executable,
                arguments: ["-s", trimmedSession, "action", "list-panes", "--tab", "--json"],
                timeout: timeout
              ) else {
            return [:]
        }

        var parsed = TerminalMetadataParser.parseZellijListPanesJSON(data)
        for key in parsed.keys {
            if parsed[key]?.sessionName == nil {
                parsed[key]?.sessionName = trimmedSession
            }
        }
        return parsed
    }

    public func resolveTmuxPanes(
        socketPath: String? = nil,
        tmuxExecutableHint: String? = nil
    ) -> [String: ResolvedMultiplexerPane] {
        guard let executable = Self.resolveTmuxExecutable(hint: tmuxExecutableHint) else {
            return [:]
        }

        var arguments: [String] = []
        if let socketPath = socketPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !socketPath.isEmpty {
            arguments.append(contentsOf: ["-S", socketPath])
        }
        arguments.append(contentsOf: [
            "list-panes",
            "-a",
            "-F",
            "#{pane_id}\t#{pane_title}\t#{window_name}\t#{session_name}\t#{window_panes}"
        ])

        guard let data = Self.runCommand(
            executable: executable,
            arguments: arguments,
            timeout: timeout
        ) else {
            return [:]
        }

        let output = String(decoding: data, as: UTF8.self)
        return TerminalMetadataParser.parseTmuxListPanesOutput(output)
    }

    public func resolveTernPanes(
        ternExecutableHint: String? = nil
    ) -> [String: ResolvedMultiplexerPane] {
        guard let executable = Self.resolveTernExecutable(hint: ternExecutableHint),
              let data = Self.runCommand(
                executable: executable,
                arguments: ["inspect", "--json"],
                timeout: timeout
              ) else {
            return [:]
        }

        return TerminalMetadataParser.parseTernInspectJSON(data)
    }

    static func runCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            return nil
        }

        try? stdoutPipe.fileHandleForWriting.close()

        let readHandle = stdoutPipe.fileHandleForReading
        let stdoutFD = readHandle.fileDescriptor
        defer {
            try? readHandle.close()
        }

        let existingFlags = Darwin.fcntl(stdoutFD, F_GETFL)
        if existingFlags >= 0 {
            _ = Darwin.fcntl(stdoutFD, F_SETFL, existingFlags | O_NONBLOCK)
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, timeout)
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var reachedEOF = false
        var timedOut = false

        while !reachedEOF {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                timedOut = true
                break
            }

            var pollDescriptor = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
            let pollTimeoutMS = max(1, min(50, Int32(remaining * 1000)))
            let pollResult = Darwin.poll(&pollDescriptor, 1, pollTimeoutMS)

            if pollResult > 0 {
                if (pollDescriptor.revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0 {
                    reachedEOF = drainNonBlocking(fd: stdoutFD, buffer: &chunk, into: &output)
                }
            } else if pollResult == 0 {
                if !process.isRunning {
                    reachedEOF = drainNonBlocking(fd: stdoutFD, buffer: &chunk, into: &output)
                    break
                }
            } else if errno != EINTR {
                break
            }
        }

        if timedOut {
            terminateAndReap(process)
            return nil
        }

        while process.isRunning {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                terminateAndReap(process)
                return nil
            }
            usleep(5_000)
        }

        guard process.terminationStatus == 0 else {
            return nil
        }
        return output
    }

    private static func drainNonBlocking(
        fd: Int32,
        buffer: inout [UInt8],
        into output: inout Data
    ) -> Bool {
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return Darwin.read(fd, baseAddress, rawBuffer.count)
            }

            if bytesRead > 0 {
                if output.count < maxOutputBytes {
                    let appendCount = min(bytesRead, maxOutputBytes - output.count)
                    output.append(contentsOf: buffer[0..<appendCount])
                }
            } else if bytesRead == 0 {
                return true
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return false
            } else {
                return true
            }
        }
    }

    private static func terminateAndReap(_ process: Process) {
        if process.isRunning {
            process.terminate()
            let graceDeadline = ProcessInfo.processInfo.systemUptime + 0.05
            while process.isRunning && ProcessInfo.processInfo.systemUptime < graceDeadline {
                usleep(5_000)
            }
            if process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
    }

    private static func firstExecutablePath(in candidates: [String?]) -> String? {
        let fileManager = FileManager.default
        for candidate in candidates {
            guard let path = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty,
                  fileManager.isExecutableFile(atPath: path) else {
                continue
            }
            return path
        }
        return nil
    }
}
