import Darwin
import Foundation
import IslandCore
import IslandIPC

@main
struct HookBridgeMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else {
            writeStderr(usageText)
            exit(2)
        }

        let rest = Array(arguments.dropFirst())
        switch command {
        case "--help", "-h", "help":
            writeStdout(Data(usageText.utf8))
        case "agy-hook":
            runAgyHook(arguments: rest)
        case "ping":
            runPing(arguments: rest)
        case "demo-approval":
            runDemoApproval(arguments: rest)
        case "demo-notice":
            runDemoNotice(arguments: rest)
        case "push-notice":
            runPushNotice(arguments: rest)
        case "demo-complete":
            runDemoComplete(arguments: rest)
        case "demo-working":
            runDemoWorking(arguments: rest)
        case "demo-stall":
            runDemoStall(arguments: rest)
        default:
            writeStderr("Unknown command: \(command)\n\n\(usageText)")
            exit(2)
        }
    }

    private static var usageText: String {
        """
        Usage: aidi-hook-bridge <command> [options]

        Commands:
          agy-hook       [--event <SessionStart|PreInvocation|PreToolUse|PostToolUse|PostInvocation|Stop>]
                         [--socket <path>] [--timeout <seconds>] [--mode <smart|notify-only|strict>] [--always-ask]
          ping           [--socket <path>]
          demo-approval  [--command "..."] [--tool run_command] [--workspace "..."]
                         [--agent "..."] [--id "..."] [--socket <path>] [--timeout <seconds>]
          demo-notice    [--title "..."] [--body "..."] [--auto-expand] [--socket <path>]
          push-notice    --title "..." [--body "..." | --body - | --stdin] [--id "..."] [--source "..."]
                         [--badge "..."] [--company <google|openai|anthropic|ollama|custom>]
                         [--priority <normal|high|urgent>] [--style <info|completion|warning|error>]
                         [--auto-expand | --no-auto-expand] [--persist]
                         [--action-label "..."] [--action-payload "..."] [--socket <path>]
          demo-complete  [--workspace "..."] [--task "..."] [--error] [--socket <path>]
          demo-working   [--workspace "..."] [--duration <seconds>] [--socket <path>]
          demo-stall     [--tool read_file] [--command "..."] [--workspace "..."] [--duration <seconds>] [--socket <path>]
          --help         Show this help message
        
        """
    }

    private static func runAgyHook(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--event", "--socket", "--timeout", "--mode"],
                boolFlags: ["--always-ask"]
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let timeout: Int
        if let rawTimeout = parsed.values["--timeout"] {
            guard let parsedTimeout = Int(rawTimeout), parsedTimeout >= 1 else {
                writeStderr("[aidi-hook-bridge] Invalid --timeout value: \(rawTimeout)\n")
                writeStdout(AgyHookTranslator.encodePassThroughOutput())
                return
            }
            timeout = parsedTimeout
        } else {
            timeout = 115
        }

        let stdinData = (try? FileHandle.standardInput.readToEnd()) ?? Data()
        guard !stdinData.isEmpty else {
            writeStderr("[aidi-hook-bridge] Empty stdin payload; passing through.\n")
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        let input: AgyHookInput
        do {
            input = try AgyHookTranslator.decodeInput(from: stdinData)
        } catch {
            writeStderr("[aidi-hook-bridge] Failed to decode agy hook input: \(error.localizedDescription)\n")
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        let rawEvent = parsed.values["--event"] ?? input.hookEventName
        guard let rawEvent, let event = AgyHookEvent(rawValue: rawEvent) else {
            writeStderr("[aidi-hook-bridge] Missing or unknown hook event: \(rawEvent ?? "<none>")\n")
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        let mode: ApprovalManagementMode
        if parsed.flags.contains("--always-ask") {
            mode = .strict
        } else if let rawMode = parsed.values["--mode"] {
            mode = ApprovalManagementMode(rawValue: rawMode.lowercased()) ?? .notifyOnly
        } else {
            mode = .notifyOnly
        }

        let environment = ProcessInfo.processInfo.environment
        let ancestorResolution = resolveAncestorAgyContext()
        let ancestorAgyPID: Int32?
        let isAgentViewSession: Bool
        let parentConversationID: String?
        let terminalInfo: TerminalSessionInfo?
        let rawConversationID = input.conversationId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedConversationID = (rawConversationID?.isEmpty == false) ? rawConversationID! : "default"

        switch ancestorResolution {
        case .interactive(let pid, let isAgentView):
            ancestorAgyPID = pid
            isAgentViewSession = isAgentView
            parentConversationID = AgyHookTranslator.resolveParentConversationID(
                conversationID: resolvedConversationID,
                environment: environment
            )
            let tty = resolveControllingTTY(for: pid) ?? resolveControllingTTY(for: Darwin.getpid())
            terminalInfo = TerminalSessionInfo.fromEnvironment(environment, tty: tty)
        case .sharedServer:
            ancestorAgyPID = nil
            isAgentViewSession = false
            parentConversationID = AgyHookTranslator.resolveParentConversationID(
                conversationID: resolvedConversationID,
                environment: environment
            )
            // Do not read stale ZELLIJ_* / GHOSTTY_* / tty from the shared server daemon's environment.
            terminalInfo = nil
        case .nonSession:
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        case .unknown:
            ancestorAgyPID = nil
            isAgentViewSession = false
            parentConversationID = nil
            let tty = resolveControllingTTY(for: Darwin.getpid())
            terminalInfo = TerminalSessionInfo.fromEnvironment(environment, tty: tty)
        }

        let client = IslandSocketClient(socketPath: socketPath)
        var agent = AgyHookTranslator.makeAgentInstance(
            from: input,
            event: event,
            agentPID: ancestorAgyPID,
            terminalInfo: terminalInfo,
            parentConversationID: parentConversationID,
            isAgentViewSession: isAgentViewSession
        )
        let runtimeInfo = AgyHookTranslator.makeSessionRuntimeInfo(
            from: input,
            environment: environment,
            agentPID: ancestorAgyPID
        )

        if event != .PreToolUse {
            do {
                if event == .PostToolUse,
                   let finishedEvent = AgyHookTranslator.makeToolActivityEvent(
                       from: input,
                       phase: .finished,
                       agentPID: ancestorAgyPID
                   ) {
                    try client.sendOneWay(.toolActivity(finishedEvent), connectTimeout: 0.5)
                }
                try client.sendOneWay(.agentUpsert(agent), connectTimeout: 0.5)
                if let runtimeInfo {
                    try? client.sendOneWay(.sessionRuntimeInfo(runtimeInfo), connectTimeout: 0.5)
                }
                if event == .Stop,
                   let notice = AgyHookTranslator.makeCompletionNotice(
                       from: input,
                       isSubagent: parentConversationID != nil
                   ) {
                    try client.sendOneWay(.extensionNotice(notice), connectTimeout: 0.5)
                }
            } catch {
                writeStderr("[aidi-hook-bridge] Island IPC unavailable (\(event.rawValue)): \(error.localizedDescription)\n")
            }
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        let nativeSettings = AgyPermissionSettings.loadMerged(
            workspacePaths: input.workspacePaths ?? [],
            cwd: input.cwd
        )
        let decision = AgyHookTranslator.evaluatePreToolUse(
            input: input,
            mode: mode,
            nativeSettings: nativeSettings
        )

        guard case .requireApproval(let riskLevel, let evalReason) = decision else {
            agent.status = .running
            do {
                try client.sendOneWay(.agentUpsert(agent), connectTimeout: 0.5)
                if let runtimeInfo {
                    try? client.sendOneWay(.sessionRuntimeInfo(runtimeInfo), connectTimeout: 0.5)
                }
                let mayRequireApproval = AgyHookTranslator.mayRequireTerminalConfirmation(
                    input: input,
                    mode: mode,
                    nativeSettings: nativeSettings
                )
                if let startedEvent = AgyHookTranslator.makeToolActivityEvent(
                    from: input,
                    phase: .started,
                    agentPID: ancestorAgyPID,
                    mayRequireApproval: mayRequireApproval
                ) {
                    try client.sendOneWay(.toolActivity(startedEvent), connectTimeout: 0.5)
                }
            } catch {
                writeStderr("[aidi-hook-bridge] Island IPC unavailable (PreToolUse): \(error.localizedDescription)\n")
            }
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        guard let request = AgyHookTranslator.makeApprovalRequest(
            from: input,
            riskLevel: riskLevel,
            reason: evalReason,
            timeoutSeconds: timeout
        ) else {
            writeStderr("[aidi-hook-bridge] Missing toolCall.name in PreToolUse payload; passing through.\n")
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
            return
        }

        var waitingAgent = agent
        waitingAgent.status = .waitingApproval
        try? client.sendOneWay(.agentUpsert(waitingAgent), connectTimeout: 0.5)
        if let runtimeInfo {
            try? client.sendOneWay(.sessionRuntimeInfo(runtimeInfo), connectTimeout: 0.5)
        }

        do {
            let response = try client.requestApproval(request, timeout: TimeInterval(timeout))
            var resumedAgent = waitingAgent
            resumedAgent.status = .running
            resumedAgent.lastUpdated = Date()
            try? client.sendOneWay(.agentUpsert(resumedAgent), connectTimeout: 0.5)

            if response.decision != .deny,
               let startedEvent = AgyHookTranslator.makeToolActivityEvent(
                   from: input,
                   phase: .started,
                   agentPID: ancestorAgyPID,
                   mayRequireApproval: response.permissionOverrides.allSatisfy {
                       $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                   }
               ) {
                try? client.sendOneWay(.toolActivity(startedEvent), connectTimeout: 0.5)
            }

            let output = try AgyHookTranslator.encodePreToolUseOutput(for: response)
            writeStdout(output)
        } catch {
            writeStderr("[aidi-hook-bridge] PreToolUse fail-open: \(error.localizedDescription)\n")
            if shouldEmitToolStartedAfterApprovalError(error) {
                if let startedEvent = AgyHookTranslator.makeToolActivityEvent(
                    from: input,
                    phase: .started,
                    agentPID: ancestorAgyPID,
                    mayRequireApproval: true
                ) {
                    try? client.sendOneWay(.toolActivity(startedEvent), connectTimeout: 0.5)
                }
            } else if isConnectionClosedError(error) {
                var idleAgent = waitingAgent
                idleAgent.status = .idle
                idleAgent.subtitle = "已中断"
                idleAgent.lastUpdated = Date()
                try? client.sendOneWay(.agentUpsert(idleAgent), connectTimeout: 0.5)
            }
            writeStdout(AgyHookTranslator.encodePassThroughOutput())
        }
    }

    private static func runPing(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(arguments, valueFlags: ["--socket"], boolFlags: [])
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let client = IslandSocketClient(socketPath: socketPath)
        do {
            let version = try client.ping(timeout: 1.0)
            writeStdout(Data("pong \(version)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] ping failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runDemoApproval(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--command", "--tool", "--workspace", "--agent", "--id", "--socket", "--timeout"],
                boolFlags: []
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let toolName = parsed.values["--tool"] ?? "run_command"
        let command = parsed.values["--command"] ?? "git status"
        let workspace = parsed.values["--workspace"] ?? FileManager.default.currentDirectoryPath
        let agentID = parsed.values["--agent"] ?? "agy:demo"
        let requestID = parsed.values["--id"] ?? UUID().uuidString
        let timeout: Int
        if let rawTimeout = parsed.values["--timeout"] {
            guard let parsedTimeout = Int(rawTimeout), parsedTimeout >= 1 else {
                writeStderr("[aidi-hook-bridge] Invalid --timeout value: \(rawTimeout)\n")
                exit(2)
            }
            timeout = parsedTimeout
        } else {
            timeout = 115
        }

        let request = ApprovalRequest(
            id: requestID,
            agentID: agentID,
            agentName: "agy CLI",
            company: .google,
            conversationID: "demo",
            toolName: toolName,
            commandPreview: command,
            workingDirectory: workspace,
            reason: "Demo approval request from aidi-hook-bridge",
            timeoutSeconds: timeout
        )

        let waitingAgent = AgentInstance(
            id: agentID,
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .waitingApproval,
            subtitle: "\(toolName): \(command)",
            workspacePath: workspace,
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )

        let client = IslandSocketClient(socketPath: socketPath)
        try? client.sendOneWay(.agentUpsert(waitingAgent), connectTimeout: 0.5)

        do {
            let response = try client.requestApproval(request, timeout: TimeInterval(timeout))
            var resumedAgent = waitingAgent
            resumedAgent.status = .running
            resumedAgent.lastUpdated = Date()
            try? client.sendOneWay(.agentUpsert(resumedAgent), connectTimeout: 0.5)

            let output = try AgyHookTranslator.encodePreToolUseOutput(for: response)
            writeStdout(output)
        } catch {
            writeStderr("[aidi-hook-bridge] demo-approval failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runDemoNotice(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--title", "--body", "--socket"],
                boolFlags: ["--auto-expand"]
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let title = parsed.values["--title"] ?? "Demo Extension Notice"
        let body = parsed.values["--body"] ?? "Hello from aidi-hook-bridge"
        let autoExpand = parsed.flags.contains("--auto-expand")

        let notice = ExtensionNotice(
            id: UUID().uuidString,
            source: "aidi-hook-bridge",
            title: title,
            body: body,
            company: .google,
            priority: autoExpand ? .high : .normal,
            autoExpand: autoExpand
        )

        let client = IslandSocketClient(socketPath: socketPath)
        do {
            try client.sendOneWay(.extensionNotice(notice), connectTimeout: 1.0)
            writeStdout(Data("sent notice \(notice.id)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] demo-notice failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runPushNotice(arguments: [String]) {
        let stdinBody: String?
        if PushNoticeCLIParser.shouldReadStdin(
            arguments: arguments,
            stdinIsTTY: Darwin.isatty(STDIN_FILENO) != 0
        ) {
            let stdinData = (try? FileHandle.standardInput.readToEnd()) ?? Data()
            stdinBody = stdinData.isEmpty ? nil : String(decoding: stdinData, as: UTF8.self)
        } else {
            stdinBody = nil
        }

        let request: PushNoticeRequest
        do {
            request = try PushNoticeCLIParser.parse(arguments: arguments, stdinBody: stdinBody)
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let client = IslandSocketClient(socketPath: request.socketPath)
        do {
            try client.sendOneWay(.extensionNotice(request.notice), connectTimeout: 1.0)
            writeStdout(Data("sent notice \(request.notice.id)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] push-notice failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runDemoComplete(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--workspace", "--task", "--socket"],
                boolFlags: ["--error"]
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let workspace = parsed.values["--workspace"] ?? FileManager.default.currentDirectoryPath
        let isError = parsed.flags.contains("--error")
        let task = parsed.values["--task"] ?? (isError ? "构建失败: 请检查编译日志" : "已完成代码修改并通过测试")

        let input = AgyHookInput(
            conversationId: "demo",
            lastUserInput: isError ? nil : task,
            hookEventName: AgyHookEvent.Stop.rawValue,
            cwd: workspace,
            error: isError ? task : nil,
            terminationReason: isError ? "ERROR" : "NO_TOOL_CALL"
        )
        guard let notice = AgyHookTranslator.makeCompletionNotice(from: input) else {
            writeStderr("[aidi-hook-bridge] demo-complete failed to construct notice\n")
            exit(1)
        }

        let client = IslandSocketClient(socketPath: socketPath)
        do {
            try client.sendOneWay(.extensionNotice(notice), connectTimeout: 1.0)
            writeStdout(Data("sent completion notice \(notice.id)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] demo-complete failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runDemoWorking(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--workspace", "--duration", "--socket"],
                boolFlags: []
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let workspace = parsed.values["--workspace"] ?? FileManager.default.currentDirectoryPath
        let duration: TimeInterval
        if let rawDuration = parsed.values["--duration"] {
            guard let parsedDuration = TimeInterval(rawDuration),
                  parsedDuration.isFinite,
                  parsedDuration >= 0 else {
                writeStderr("[aidi-hook-bridge] Invalid --duration value: \(rawDuration)\n")
                exit(2)
            }
            duration = parsedDuration
        } else {
            duration = 4
        }

        let folderName = URL(fileURLWithPath: workspace).lastPathComponent
        let workingSubtitle = (folderName.isEmpty || folderName == "/")
            ? "正在分析代码并执行任务"
            : "\(folderName) · 正在分析代码并执行任务"

        let workingAgent = AgentInstance(
            id: "agy:demo",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: workingSubtitle,
            workspacePath: workspace,
            lastUpdated: Date(),
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )

        let client = IslandSocketClient(socketPath: socketPath)
        do {
            try client.sendOneWay(.agentUpsert(workingAgent), connectTimeout: 1.0)
        } catch {
            writeStderr("[aidi-hook-bridge] demo-working failed: \(error.localizedDescription)\n")
            exit(1)
        }

        guard duration > 0 else {
            writeStdout(Data("sent working agent \(workingAgent.id)\n".utf8))
            return
        }

        Thread.sleep(forTimeInterval: duration)

        let taskSummary = "已完成代码修改并通过测试"
        let completedInput = AgyHookInput(
            conversationId: "demo",
            lastUserInput: taskSummary,
            hookEventName: AgyHookEvent.Stop.rawValue,
            cwd: workspace,
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true
        )
        var completedAgent = AgyHookTranslator.makeAgentInstance(from: completedInput, event: .Stop)
        completedAgent.subtitle = taskSummary

        do {
            try client.sendOneWay(.agentUpsert(completedAgent), connectTimeout: 1.0)
            if let notice = AgyHookTranslator.makeCompletionNotice(from: completedInput) {
                try client.sendOneWay(.extensionNotice(notice), connectTimeout: 1.0)
            }
            writeStdout(Data("completed demo-working \(completedAgent.id)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] demo-working completion failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func runDemoStall(arguments: [String]) {
        let parsed: ParsedFlags
        do {
            parsed = try parseFlags(
                arguments,
                valueFlags: ["--tool", "--command", "--workspace", "--duration", "--socket"],
                boolFlags: []
            )
        } catch {
            writeStderr("[aidi-hook-bridge] \(error.localizedDescription)\n")
            exit(2)
        }

        let socketPath = parsed.values["--socket"] ?? IslandPaths.defaultSocketPath
        let toolName = parsed.values["--tool"] ?? "read_file"
        let preview = parsed.values["--command"] ?? "~/.gemini/config/hooks.json"
        let workspace = parsed.values["--workspace"] ?? FileManager.default.currentDirectoryPath
        let duration: TimeInterval
        if let rawDuration = parsed.values["--duration"],
           let parsedDuration = TimeInterval(rawDuration),
           parsedDuration.isFinite,
           parsedDuration >= 0 {
            duration = parsedDuration
        } else {
            duration = 6
        }

        let toolCallID = "demo-stall-\(UUID().uuidString.prefix(8))"
        let startedEvent = ToolActivityEvent(
            toolCallID: toolCallID,
            agentID: "agy:demo",
            agentName: "agy CLI",
            company: .google,
            conversationID: "demo",
            toolName: toolName,
            preview: preview,
            workingDirectory: workspace,
            phase: .started,
            isCommandTool: ApprovalRiskClassifier.isCommandTool(toolName),
            timestamp: Date()
        )

        let client = IslandSocketClient(socketPath: socketPath)
        do {
            try client.sendOneWay(.toolActivity(startedEvent), connectTimeout: 1.0)
            writeStdout(Data("started stall demo \(toolCallID)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] demo-stall failed: \(error.localizedDescription)\n")
            exit(1)
        }

        guard duration > 0 else { return }
        Thread.sleep(forTimeInterval: duration)

        var finishedEvent = startedEvent
        finishedEvent.phase = .finished
        finishedEvent.timestamp = Date()
        do {
            try client.sendOneWay(.toolActivity(finishedEvent), connectTimeout: 1.0)
            writeStdout(Data("finished stall demo \(toolCallID)\n".utf8))
        } catch {
            writeStderr("[aidi-hook-bridge] demo-stall finish failed: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private struct ParsedFlags {
        var values: [String: String] = [:]
        var flags: Set<String> = []
    }

    private struct FlagError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func parseFlags(
        _ arguments: [String],
        valueFlags: Set<String>,
        boolFlags: Set<String>
    ) throws -> ParsedFlags {
        var result = ParsedFlags()
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if let equalsIndex = arg.firstIndex(of: "=") {
                let key = String(arg[..<equalsIndex])
                let value = String(arg[arg.index(after: equalsIndex)...])
                guard valueFlags.contains(key) else {
                    throw FlagError(message: "Unknown option: \(key)")
                }
                result.values[key] = value
                index += 1
                continue
            }

            if boolFlags.contains(arg) {
                result.flags.insert(arg)
                index += 1
                continue
            }

            if valueFlags.contains(arg) {
                guard index + 1 < arguments.count else {
                    throw FlagError(message: "Missing value for option: \(arg)")
                }
                result.values[arg] = arguments[index + 1]
                index += 2
                continue
            }

            throw FlagError(message: "Unknown option: \(arg)")
        }
        return result
    }

    private enum AncestorAgyResolution {
        case interactive(pid: Int32, isAgentView: Bool)
        case sharedServer
        case nonSession(subcommand: String)
        case unknown
    }

    private static let nonSessionDaemonFlags: Set<String> = [
        "--daemon",
        "--managed-daemon"
    ]

    private static let nonSessionAgySubcommands: Set<String> = [
        "acp",
        "daemon",
        "mcp",
        "help",
        "version",
        "remote-control",
        "mic-serve"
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

    private static func shouldEmitToolStartedAfterApprovalError(_ error: Error) -> Bool {
        guard let socketError = error as? IslandSocketError else {
            return false
        }
        switch socketError {
        case .timedOut, .connectionFailed, .socketPathTooLong:
            return true
        case .writeFailed, .readFailed, .unexpectedResponse, .invalidPayload:
            return false
        }
    }

    private static func isConnectionClosedError(_ error: Error) -> Bool {
        guard let socketError = error as? IslandSocketError else {
            return false
        }
        switch socketError {
        case .readFailed, .writeFailed, .unexpectedResponse:
            return true
        case .timedOut, .connectionFailed, .socketPathTooLong, .invalidPayload:
            return false
        }
    }

    private static func resolveAncestorAgyContext() -> AncestorAgyResolution {
        var currentPID = Darwin.getppid()
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var sawSharedServer = false
        var firstNonSessionSubcommand: String?

        for _ in 0..<8 {
            guard currentPID > 1 else { break }
            let pathLen = pathBuffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.proc_pidpath(currentPID, base, UInt32(rawBuffer.count))
            }
            if pathLen > 0 {
                let bytes = pathBuffer.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }
                let path = String(decoding: bytes, as: UTF8.self)
                let exeName = CLIExecutableNameNormalizer.normalize((path as NSString).lastPathComponent)
                if exeName == "agy" {
                    let classification = classifyAgyProcess(pid: currentPID)
                    switch classification {
                    case .interactive(let isAgentView):
                        return .interactive(pid: currentPID, isAgentView: isAgentView)
                    case .sharedServer:
                        sawSharedServer = true
                    case .nonSession(let subcommand):
                        if firstNonSessionSubcommand == nil {
                            firstNonSessionSubcommand = subcommand
                        }
                    }
                }
            }

            var bsdInfo = proc_bsdinfo()
            let size = MemoryLayout<proc_bsdinfo>.size
            guard Darwin.proc_pidinfo(currentPID, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(size)) == size else {
                break
            }
            let parent = Int32(bsdInfo.pbi_ppid)
            if parent <= 1 || parent == currentPID {
                break
            }
            currentPID = parent
        }
        if sawSharedServer {
            return .sharedServer
        }
        if let firstNonSessionSubcommand {
            return .nonSession(subcommand: firstNonSessionSubcommand)
        }
        return .unknown
    }

    private enum AgyProcessClassification {
        case interactive(isAgentView: Bool)
        case sharedServer
        case nonSession(subcommand: String)
    }

    private static func classifyAgyProcess(pid: Int32) -> AgyProcessClassification {
        let arguments = readProcessArguments(pid: pid)
        guard arguments.count > 1 else {
            return .interactive(isAgentView: false)
        }
        let subcommand = firstAgyPositionalSubcommand(in: arguments)
        if subcommand == "server" {
            return .sharedServer
        }
        let tail = arguments.dropFirst()
        if let daemonFlag = tail.first(where: { nonSessionDaemonFlags.contains($0.lowercased()) }) {
            return .nonSession(subcommand: daemonFlag.lowercased())
        }
        if let subcommand, nonSessionAgySubcommands.contains(subcommand) {
            return .nonSession(subcommand: subcommand)
        }
        return .interactive(isAgentView: subcommand == "agentview")
    }

    private static func firstAgyPositionalSubcommand(in arguments: [String]) -> String? {
        guard arguments.count > 1 else {
            return nil
        }
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--" {
                return nil
            }
            if !arg.contains("=") && agySpaceSeparatedValueFlags.contains(arg) {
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
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }

    private static func resolveControllingTTY(for pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var bsdInfo = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(size)) == size else {
            return nil
        }
        let tdev = bsdInfo.e_tdev
        guard tdev != 0, tdev != UInt32.max else {
            return nil
        }
        if ((tdev >> 24) & 0xff) == 16 {
            return String(format: "ttys%03d", tdev & 0xffffff)
        }
        var nameBuffer = [CChar](repeating: 0, count: 64)
        let dev = dev_t(bitPattern: tdev)
        guard Darwin.devname_r(dev, mode_t(S_IFCHR), &nameBuffer, Int32(nameBuffer.count)) != nil else {
            return nil
        }
        let rawName = nameBuffer.withUnsafeBufferPointer { buffer -> String in
            guard let base = buffer.baseAddress else { return "" }
            return String(cString: base)
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "?", trimmed != "??" else {
            return nil
        }
        return trimmed
    }

    private static func writeStdout(_ data: Data) {
        FileHandle.standardOutput.write(data)
    }

    private static func writeStderr(_ message: String) {
        if let data = message.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
