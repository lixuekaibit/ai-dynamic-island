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
    public let environment: [String: String]
    public let controllingTTY: String?

    public init(
        pid: Int32,
        parentPID: Int32? = nil,
        executableName: String,
        executablePath: String,
        arguments: [String] = [],
        workingDirectory: String? = nil,
        environment: [String: String] = [:],
        controllingTTY: String? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.executableName = executableName
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.controllingTTY = controllingTTY
    }
}

public protocol SystemProcessQuerying: Sendable {
    func runningDesktopApps() -> [ObservedDesktopApp]
    func runningCLIProcesses() -> [ObservedProcess]
}

public struct MacOSSystemProcessQuery: SystemProcessQuerying {
    private static let maxPIDPathLength = Int(MAXPATHLEN) * 4
    private static let capturedEnvironmentKeys: Set<String> = [
        "TERM_PROGRAM",
        "TERM_PROGRAM_VERSION",
        "TERMINAL",
        "__CFBundleIdentifier",
        "GHOSTTY_SURFACE_ID",
        "ZELLIJ",
        "ZELLIJ_PANE_ID",
        "ZELLIJ_SESSION_NAME",
        "ZELLIJ_SESSION_ID",
        "TMUX",
        "TMUX_PANE",
        "ITERM_SESSION_ID",
        "TERM_SESSION_ID",
        "WEZTERM_PANE",
        "KITTY_WINDOW_ID",
        "WARP_SESSION_ID",
        "VSCODE_IPC_HOOK_CLI"
    ]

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
            let bsdInfo = Self.readBSDInfo(pid: pid, includeTTY: shouldInspectDetails)
            let procArgs = shouldInspectDetails ? Self.readProcessArgumentsAndEnvironment(pid: pid) : (arguments: [], environment: [:])
            let workingDirectory = shouldInspectDetails ? Self.readWorkingDirectory(pid: pid) : nil

            processes.append(
                ObservedProcess(
                    pid: pid,
                    parentPID: bsdInfo.parentPID,
                    executableName: executableName,
                    executablePath: path,
                    arguments: procArgs.arguments,
                    workingDirectory: workingDirectory,
                    environment: procArgs.environment,
                    controllingTTY: bsdInfo.tty
                )
            )
        }

        return processes
    }

    private static func readBSDInfo(pid: Int32, includeTTY: Bool) -> (parentPID: Int32?, tty: String?) {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let result = Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard result == size else {
            return (nil, nil)
        }

        let parentPID = Int32(info.pbi_ppid)
        guard includeTTY else {
            return (parentPID, nil)
        }

        let rawDevice = info.e_tdev
        guard rawDevice != 0 && rawDevice != UInt32.max else {
            return (parentPID, nil)
        }

        let major = (rawDevice >> 24) & 0xff
        let minor = rawDevice & 0xffffff
        let tty: String?
        if major == 16 {
            tty = String(format: "ttys%03d", minor)
        } else {
            var nameBuffer = [CChar](repeating: 0, count: 64)
            let device = dev_t(bitPattern: rawDevice)
            if Darwin.devname_r(device, mode_t(S_IFCHR), &nameBuffer, Int32(nameBuffer.count)) != nil {
                let decoded = nameBuffer.withUnsafeBufferPointer { bufferPointer -> String in
                    guard let baseAddress = bufferPointer.baseAddress else {
                        return ""
                    }
                    return String(cString: baseAddress)
                }
                tty = (decoded.isEmpty || decoded == "??") ? nil : decoded
            } else {
                tty = nil
            }
        }

        return (parentPID, tty)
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

    private static func readProcessArgumentsAndEnvironment(pid: Int32) -> (arguments: [String], environment: [String: String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard Darwin.sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return ([], [:])
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard Darwin.sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return ([], [:])
        }

        let actualSize = min(size, buffer.count)
        let argc = buffer.withUnsafeBytes { rawBuffer -> Int32 in
            rawBuffer.load(as: Int32.self)
        }
        guard argc > 0 else {
            return ([], [:])
        }

        var index = MemoryLayout<Int32>.size
        // Skip executable path stored before argv[0].
        while index < actualSize && buffer[index] != 0 {
            index += 1
        }
        while index < actualSize && buffer[index] == 0 {
            index += 1
        }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 16))
        while index < actualSize && args.count < Int(argc) {
            let start = index
            while index < actualSize && buffer[index] != 0 {
                index += 1
            }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }

        var environment: [String: String] = [:]
        while index < actualSize && buffer[index] == 0 {
            index += 1
        }

        while index < actualSize {
            let start = index
            while index < actualSize && buffer[index] != 0 {
                index += 1
            }
            if index == start {
                break
            }
            let entry = String(decoding: buffer[start..<index], as: UTF8.self)
            if let equalsIndex = entry.firstIndex(of: "=") {
                let key = String(entry[..<equalsIndex])
                if Self.capturedEnvironmentKeys.contains(key) {
                    environment[key] = String(entry[entry.index(after: equalsIndex)...])
                }
            }
            index += 1
        }

        return (args, environment)
    }
}

public struct RunningAIDetector: Sendable {
    public static let excludedCLIExecutableNames: Set<String> = [
        "aidynamicisland",
        "aidi-hook-bridge"
    ]

    public let query: any SystemProcessQuerying
    public let terminalMetadataResolver: any TerminalMetadataResolving

    public init(
        query: any SystemProcessQuerying = MacOSSystemProcessQuery(),
        terminalMetadataResolver: any TerminalMetadataResolving = LiveTerminalMetadataResolver()
    ) {
        self.query = query
        self.terminalMetadataResolver = terminalMetadataResolver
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

    private static let agySpaceSeparatedValueFlags: Set<String> = [
        "--add-dir",
        "--agent",
        "--conversation",
        "-r",
        "--resume",
        "--effort",
        "--hub-port",
        "-i",
        "--prompt-interactive",
        "--input-format",
        "--json-schema",
        "--log-file",
        "--mode",
        "--model",
        "--output-format",
        "-p",
        "--print",
        "--prompt",
        "--print-timeout",
        "--project",
        "--settings"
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
        let allProcesses = query.runningCLIProcesses()
        var zellijExecutableHint: String?
        var tmuxExecutableHint: String?

        for process in allProcesses {
            let loweredName = process.executableName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if loweredName == "zellij", zellijExecutableHint == nil {
                zellijExecutableHint = process.executablePath
            } else if loweredName == "tmux", tmuxExecutableHint == nil {
                tmuxExecutableHint = process.executablePath
            }
        }

        var zellijPaneCache: [String: [String: ResolvedMultiplexerPane]] = [:]
        var tmuxPaneCache: [String: [String: ResolvedMultiplexerPane]] = [:]
        var singleServiceMatches: [String: (entry: KnownCLIAgent, representativePID: Int32, count: Int)] = [:]
        var sessionAgents: [AgentInstance] = []

        for process in allProcesses {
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
            let isAgentView = (entry.id == "agy" && Self.firstPositionalSubcommand(in: process.arguments, entryID: entry.id) == "agentview")
            let subtitle: String
            if isAgentView {
                if let folder = Self.folderName(from: process.workingDirectory) {
                    subtitle = "\(folder) · agentview 会话"
                } else {
                    subtitle = "Antigravity Agent View"
                }
            } else {
                subtitle = Self.sessionSubtitle(for: entry, workingDirectory: process.workingDirectory)
            }
            var terminalInfo = TerminalSessionInfo.fromEnvironment(
                process.environment,
                tty: process.controllingTTY
            )

            if var info = terminalInfo {
                let mux = info.multiplexer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let paneID = info.paneID?.trimmingCharacters(in: .whitespacesAndNewlines)

                if mux == "zellij",
                   let sessionName = info.multiplexerSession?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !sessionName.isEmpty {
                    let panes: [String: ResolvedMultiplexerPane]
                    if let cached = zellijPaneCache[sessionName] {
                        panes = cached
                    } else {
                        let resolved = terminalMetadataResolver.resolveZellijPanes(
                            sessionName: sessionName,
                            zellijExecutableHint: zellijExecutableHint
                        )
                        zellijPaneCache[sessionName] = resolved
                        panes = resolved
                    }

                    if let paneID, !paneID.isEmpty, let matchedPane = panes[paneID] {
                        info.paneTitle = matchedPane.paneTitle
                        info.tabName = matchedPane.tabName
                        if let resolvedSession = matchedPane.sessionName, !resolvedSession.isEmpty {
                            info.multiplexerSession = resolvedSession
                        }
                        info.isSplitPane = matchedPane.isSplitPane
                        info.programTitle = matchedPane.programTitle
                        info.programState = matchedPane.programState
                    }
                } else if mux == "tmux" {
                    let socketPath = TerminalMetadataParser.extractTmuxSocketPath(from: process.environment["TMUX"])
                    let cacheKey = socketPath ?? ""
                    let panes: [String: ResolvedMultiplexerPane]
                    if let cached = tmuxPaneCache[cacheKey] {
                        panes = cached
                    } else {
                        let resolved = terminalMetadataResolver.resolveTmuxPanes(
                            socketPath: socketPath,
                            tmuxExecutableHint: tmuxExecutableHint
                        )
                        tmuxPaneCache[cacheKey] = resolved
                        panes = resolved
                    }

                    if let paneID, !paneID.isEmpty, let matchedPane = panes[paneID] {
                        info.paneTitle = matchedPane.paneTitle
                        info.tabName = matchedPane.tabName
                        if let resolvedSession = matchedPane.sessionName, !resolvedSession.isEmpty {
                            info.multiplexerSession = resolvedSession
                        }
                        info.isSplitPane = matchedPane.isSplitPane
                    }
                }

                terminalInfo = info
            }

            let status: AgentRunStatus
            if entry.id == "agy",
               terminalInfo?.programState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "working" {
                status = .running
            } else {
                status = .active
            }

            sessionAgents.append(
                AgentInstance(
                    id: "cli:\(entry.id):\(process.pid)",
                    name: entry.name,
                    company: entry.company,
                    source: source,
                    status: status,
                    subtitle: subtitle,
                    workspacePath: process.workingDirectory,
                    processIdentifier: process.pid,
                    bundleIdentifier: nil,
                    terminalInfo: terminalInfo,
                    lastUpdated: now,
                    isDeepIntegrated: false,
                    quickActionLabel: entry.quickActionLabel,
                    isAgentViewSession: isAgentView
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
        let validParentPIDs = parentPIDs.filter { $0 > 0 }
        guard !validParentPIDs.isEmpty else {
            return []
        }

        var childrenByPPID: [Int32: [ObservedProcess]] = [:]
        for process in query.runningCLIProcesses() {
            guard let ppid = process.parentPID, ppid > 0 else {
                continue
            }
            childrenByPPID[ppid, default: []].append(process)
        }

        var visited = parentPIDs
        var queue = Array(validParentPIDs)
        var head = 0
        var descendantPIDs = Set<Int32>()

        while head < queue.count {
            let currentPID = queue[head]
            head += 1

            guard let children = childrenByPPID[currentPID] else {
                continue
            }

            for child in children {
                guard child.pid > 0, visited.insert(child.pid).inserted else {
                    continue
                }
                if Self.isExcludedCLIExecutable(child) {
                    continue
                }
                descendantPIDs.insert(child.pid)
                queue.append(child.pid)
            }
        }

        return descendantPIDs
    }

    private static func isExcludedCLIExecutable(_ process: ObservedProcess) -> Bool {
        let normalizedName = process.executableName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let pathLastComponent = (process.executablePath as NSString)
            .lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return excludedCLIExecutableNames.contains(normalizedName)
            || excludedCLIExecutableNames.contains(pathLastComponent)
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
        let subcommand = firstPositionalSubcommand(in: arguments, entryID: entryID)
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

    private static func firstPositionalSubcommand(in arguments: [String], entryID: String) -> String? {
        guard arguments.count > 1 else {
            return nil
        }
        let isAgy = (entryID == "agy")
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--" {
                return nil
            }
            if isAgy && !arg.contains("=") && agySpaceSeparatedValueFlags.contains(arg) {
                index += 2
                continue
            }
            if arg.hasPrefix("-") {
                index += 1
                continue
            }
            return arg.lowercased()
        }
        return nil
    }

    private static func folderName(from workingDirectory: String?) -> String? {
        guard let dir = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dir.isEmpty else {
            return nil
        }
        let folder = URL(fileURLWithPath: dir).lastPathComponent
        return (folder.isEmpty || folder == "/") ? nil : folder
    }

    private static func sessionSubtitle(for entry: KnownCLIAgent, workingDirectory: String?) -> String {
        guard let folderName = folderName(from: workingDirectory) else {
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
