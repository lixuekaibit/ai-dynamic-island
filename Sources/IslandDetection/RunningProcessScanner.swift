import AppKit
import Darwin
import Foundation
import IslandCore

public struct ObservedDesktopApp: Hashable, Sendable {
    public let processIdentifier: Int32
    public let bundleIdentifier: String?
    public let localizedName: String?
    public let executableName: String?

    public init(
        processIdentifier: Int32,
        bundleIdentifier: String? = nil,
        localizedName: String? = nil,
        executableName: String? = nil
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.executableName = executableName
    }
}

public struct ObservedProcess: Hashable, Sendable {
    public let pid: Int32
    public let parentPID: Int32?
    public let executableName: String
    public let executablePath: String
    public let arguments: [String]
    public let workingDirectory: String?

    public init(
        pid: Int32,
        parentPID: Int32? = nil,
        executableName: String,
        executablePath: String,
        arguments: [String] = [],
        workingDirectory: String? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.executableName = executableName
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectory = workingDirectory
    }
}

public protocol SystemProcessQuerying: Sendable {
    func runningDesktopApps() -> [ObservedDesktopApp]
    func runningCLIProcesses() -> [ObservedProcess]
}

public struct MacOSSystemProcessQuery: SystemProcessQuerying {
    private static let maxPIDPathLength = Int(MAXPATHLEN) * 4

    public init() {}

    public func runningDesktopApps() -> [ObservedDesktopApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated else {
                return nil
            }
            return ObservedDesktopApp(
                processIdentifier: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                executableName: app.executableURL?.lastPathComponent
            )
        }
    }

    public func runningCLIProcesses() -> [ObservedProcess] {
        let estimatedCount = Darwin.proc_listallpids(nil, 0)
        guard estimatedCount > 0 else {
            return []
        }

        let capacity = max(Int(estimatedCount) * 2, 256)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferByteSize = Int32(capacity * MemoryLayout<pid_t>.stride)

        let returnedCount = pids.withUnsafeMutableBytes { rawBuffer -> Int32 in
            guard let baseAddress = rawBuffer.baseAddress else {
                return 0
            }
            return Darwin.proc_listallpids(baseAddress, bufferByteSize)
        }

        guard returnedCount > 0 else {
            return []
        }

        let validCount = min(Int(returnedCount), pids.count)
        var pathBuffer = [CChar](repeating: 0, count: Self.maxPIDPathLength)
        var processes: [ObservedProcess] = []
        processes.reserveCapacity(validCount)

        for index in 0..<validCount {
            let pid = pids[index]
            guard pid > 0 else {
                continue
            }

            let pathLength = pathBuffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return Darwin.proc_pidpath(pid, baseAddress, UInt32(rawBuffer.count))
            }

            // Skip exited or permission-denied PIDs gracefully.
            guard pathLength > 0 else {
                continue
            }

            let byteCount = min(Int(pathLength), pathBuffer.count)
            let bytes = pathBuffer.prefix(byteCount).map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            guard !path.isEmpty else {
                continue
            }

            let executableName = (path as NSString).lastPathComponent
            guard !executableName.isEmpty else {
                continue
            }

            let shouldInspectDetails = InstalledAICatalog.matchCLIAgent(executableName: executableName) != nil
            let parentPID = Self.readParentPID(pid: pid)
            let arguments = shouldInspectDetails ? Self.readProcessArguments(pid: pid) : []
            let workingDirectory = shouldInspectDetails ? Self.readWorkingDirectory(pid: pid) : nil

            processes.append(
                ObservedProcess(
                    pid: pid,
                    parentPID: parentPID,
                    executableName: executableName,
                    executablePath: path,
                    arguments: arguments,
                    workingDirectory: workingDirectory
                )
            )
        }

        return processes
    }

    private static func readParentPID(pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let result = Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard result == size else {
            return nil
        }
        return Int32(info.pbi_ppid)
    }

    private static func readWorkingDirectory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        let result = Darwin.proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(size))
        guard result == size else {
            return nil
        }
        return withUnsafePointer(to: info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cString in
                let path = String(cString: cString)
                return path.isEmpty ? nil : path
            }
        }
    }

    private static func readProcessArguments(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard Darwin.sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return []
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard Darwin.sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return []
        }

        let argc = buffer.withUnsafeBytes { rawBuffer -> Int32 in
            rawBuffer.load(as: Int32.self)
        }
        guard argc > 0 else {
            return []
        }

        var index = MemoryLayout<Int32>.size
        // Skip executable path stored before argv[0].
        while index < size && buffer[index] != 0 {
            index += 1
        }
        while index < size && buffer[index] == 0 {
            index += 1
        }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 16))
        while index < size && args.count < Int(argc) {
            let start = index
            while index < size && buffer[index] != 0 {
                index += 1
            }
            let slice = Array(buffer[start..<index])
            args.append(String(decoding: slice, as: UTF8.self))
            index += 1
        }
        return args
    }
}

public struct RunningAIDetector: Sendable {
    public static let excludedCLIExecutableNames: Set<String> = [
        "aidynamicisland",
        "aidi-hook-bridge"
    ]

    public let query: any SystemProcessQuerying

    public init(query: any SystemProcessQuerying = MacOSSystemProcessQuery()) {
        self.query = query
    }

    public func detectRunningDesktopAgents(now: Date = Date()) -> [AgentInstance] {
        var matchesByCatalogID: [String: (entry: KnownDesktopAI, app: ObservedDesktopApp, matchedByBundleID: Bool)] = [:]

        for app in query.runningDesktopApps() {
            guard let match = InstalledAICatalog.matchDesktopApp(
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                executableName: app.executableName
            ) else {
                continue
            }

            let catalogID = match.entry.id
            if let existing = matchesByCatalogID[catalogID] {
                let shouldReplace: Bool
                if match.matchedByBundleID != existing.matchedByBundleID {
                    shouldReplace = match.matchedByBundleID
                } else {
                    shouldReplace = app.processIdentifier < existing.app.processIdentifier
                }
                if !shouldReplace {
                    continue
                }
            }

            matchesByCatalogID[catalogID] = (match.entry, app, match.matchedByBundleID)
        }

        return matchesByCatalogID.values
            .map { match in
                AgentInstance(
                    id: "desktop:\(match.entry.id)",
                    name: match.entry.name,
                    company: match.entry.company,
                    source: .macApp,
                    status: .active,
                    subtitle: match.entry.subtitle,
                    workspacePath: nil,
                    processIdentifier: match.app.processIdentifier,
                    bundleIdentifier: match.app.bundleIdentifier,
                    lastUpdated: now,
                    isDeepIntegrated: false,
                    quickActionLabel: match.entry.quickActionLabel
                )
            }
            .sorted(by: Self.sortAgents)
    }

    private static let nonSessionDaemonFlags: Set<String> = [
        "--daemon",
        "--managed-daemon"
    ]

    private static let nonSessionAgySubcommands: Set<String> = [
        "server",
        "agentview",
        "help",
        "version",
        "usage",
        "models",
        "login",
        "logout",
        "install",
        "update",
        "changelog",
        "mcp",
        "plugin",
        "plugins",
        "conversations",
        "agent",
        "agents",
        "remote-control",
        "mic-serve",
        "acp"
    ]

    private static let nonSessionCodexSubcommands: Set<String> = [
        "app-server",
        "daemon",
        "mcp",
        "mcp-server",
        "help",
        "version",
        "login",
        "logout",
        "completion",
        "features",
        "sandbox",
        "debug",
        "cloud",
        "fork"
    ]

    private static let nonSessionGeneralCLISubcommands: Set<String> = [
        "mcp",
        "mcp-server",
        "server",
        "daemon",
        "help",
        "version",
        "update",
        "install",
        "login",
        "logout",
        "auth",
        "config",
        "doctor",
        "setup-token"
    ]

    private static let deduplicatedServiceCatalogIDs: Set<String> = [
        "ollama"
    ]

    public func detectRunningCLIAgents(now: Date = Date()) -> [AgentInstance] {
        var singleServiceMatches: [String: (entry: KnownCLIAgent, representativePID: Int32, count: Int)] = [:]
        var sessionAgents: [AgentInstance] = []

        for process in query.runningCLIProcesses() {
            let normalizedName = process.executableName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let pathLastComponent = (process.executablePath as NSString)
                .lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            if Self.excludedCLIExecutableNames.contains(normalizedName)
                || Self.excludedCLIExecutableNames.contains(pathLastComponent) {
                continue
            }

            // Skip GUI app main binaries (e.g. Claude.app/Contents/MacOS/Claude, Ollama.app/Contents/MacOS/Ollama).
            if process.executablePath.contains(".app/Contents/MacOS/") {
                continue
            }

            guard let entry = InstalledAICatalog.matchCLIAgent(executableName: process.executableName) else {
                continue
            }

            if Self.isNonSessionCLIProcess(
                entryID: entry.id,
                executablePath: process.executablePath,
                arguments: process.arguments
            ) {
                continue
            }

            if Self.deduplicatedServiceCatalogIDs.contains(entry.id) {
                if let existing = singleServiceMatches[entry.id] {
                    let representativePID = min(existing.representativePID, process.pid)
                    singleServiceMatches[entry.id] = (entry, representativePID, existing.count + 1)
                } else {
                    singleServiceMatches[entry.id] = (entry, process.pid, 1)
                }
                continue
            }

            // Emit one AgentInstance per running interactive CLI session so multi-terminal workflows are counted accurately.
            let source: AgentSourceKind = entry.id == "agy" ? .agyCLI : .cliProcess
            let subtitle = Self.sessionSubtitle(for: entry, workingDirectory: process.workingDirectory)

            sessionAgents.append(
                AgentInstance(
                    id: "cli:\(entry.id):\(process.pid)",
                    name: entry.name,
                    company: entry.company,
                    source: source,
                    status: .active,
                    subtitle: subtitle,
                    workspacePath: process.workingDirectory,
                    processIdentifier: process.pid,
                    bundleIdentifier: nil,
                    lastUpdated: now,
                    isDeepIntegrated: false,
                    quickActionLabel: entry.quickActionLabel
                )
            )
        }

        let serviceAgents: [AgentInstance] = singleServiceMatches.values.map { match in
            let subtitle = match.count > 1
                ? "\(match.entry.subtitle) · \(match.count) 个进程"
                : match.entry.subtitle

            return AgentInstance(
                id: "cli:\(match.entry.id)",
                name: match.entry.name,
                company: match.entry.company,
                source: .cliProcess,
                status: .active,
                subtitle: subtitle,
                workspacePath: nil,
                processIdentifier: match.representativePID,
                bundleIdentifier: nil,
                lastUpdated: now,
                isDeepIntegrated: false,
                quickActionLabel: match.entry.quickActionLabel
            )
        }

        return (sessionAgents + serviceAgents).sorted(by: Self.sortAgents)
    }

    public func activeChildPIDs(forParentPIDs parentPIDs: Set<Int32>) -> Set<Int32> {
        guard !parentPIDs.isEmpty else {
            return []
        }
        var childPIDs = Set<Int32>()
        for process in query.runningCLIProcesses() {
            guard let ppid = process.parentPID, parentPIDs.contains(ppid) else {
                continue
            }
            let normalizedName = process.executableName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if Self.excludedCLIExecutableNames.contains(normalizedName) {
                continue
            }
            childPIDs.insert(process.pid)
        }
        return childPIDs
    }

    public func hasActiveChildProcess(forParentPIDs parentPIDs: Set<Int32>) -> Bool {
        !activeChildPIDs(forParentPIDs: parentPIDs).isEmpty
    }

    public func hasNewChildProcess(
        forParentPIDs parentPIDs: Set<Int32>,
        excludingBaselinePIDs baseline: Set<Int32>
    ) -> Bool {
        let current = activeChildPIDs(forParentPIDs: parentPIDs)
        return !current.subtracting(baseline).isEmpty
    }

    private static func isNonSessionCLIProcess(
        entryID: String,
        executablePath: String,
        arguments: [String]
    ) -> Bool {
        let subcommand = firstPositionalSubcommand(in: arguments)
        let hasDaemonFlag = arguments.dropFirst().contains {
            nonSessionDaemonFlags.contains($0.lowercased())
        }

        switch entryID {
        case "agy":
            guard let subcommand else {
                return false
            }
            return nonSessionAgySubcommands.contains(subcommand)
        case "codex":
            if executablePath.lowercased().contains("/app-server-daemon/") || hasDaemonFlag {
                return true
            }
            guard let subcommand else {
                return false
            }
            return nonSessionCodexSubcommands.contains(subcommand)
        case "claude", "gemini", "openai":
            if hasDaemonFlag {
                return true
            }
            guard let subcommand else {
                return false
            }
            return nonSessionGeneralCLISubcommands.contains(subcommand)
        default:
            return false
        }
    }

    private static func firstPositionalSubcommand(in arguments: [String]) -> String? {
        guard arguments.count > 1 else {
            return nil
        }
        // Inspect positional subcommand tokens (ignoring leading flags like --log-file=...).
        for arg in arguments.dropFirst() {
            if arg.hasPrefix("-") {
                continue
            }
            return arg.lowercased()
        }
        return nil
    }

    private static func sessionSubtitle(for entry: KnownCLIAgent, workingDirectory: String?) -> String {
        guard let dir = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dir.isEmpty else {
            return entry.subtitle
        }
        let folderName = URL(fileURLWithPath: dir).lastPathComponent
        if folderName.isEmpty || folderName == "/" {
            return entry.subtitle
        }
        return "\(folderName) · 终端会话"
    }

    private static func sortAgents(lhs: AgentInstance, rhs: AgentInstance) -> Bool {
        if lhs.company.sortPriority != rhs.company.sortPriority {
            return lhs.company.sortPriority < rhs.company.sortPriority
        }
        let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}
