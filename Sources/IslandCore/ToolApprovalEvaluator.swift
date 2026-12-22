import Foundation

public struct ToolCallContext: Equatable, Sendable {
    public var toolName: String
    public var commandPreview: String
    public var targetPath: String?
    public var targetURL: String?
    public var mcpServer: String?
    public var mcpTool: String?
    public var bypassSandbox: Bool
    public var workspacePaths: [String]
    public var cwd: String?
    public var artifactDirectoryPath: String?

    public init(
        toolName: String,
        commandPreview: String = "",
        targetPath: String? = nil,
        targetURL: String? = nil,
        mcpServer: String? = nil,
        mcpTool: String? = nil,
        bypassSandbox: Bool = false,
        workspacePaths: [String] = [],
        cwd: String? = nil,
        artifactDirectoryPath: String? = nil
    ) {
        self.toolName = toolName
        self.commandPreview = commandPreview
        self.targetPath = targetPath
        self.targetURL = targetURL
        self.mcpServer = mcpServer
        self.mcpTool = mcpTool
        self.bypassSandbox = bypassSandbox
        self.workspacePaths = workspacePaths
        self.cwd = cwd
        self.artifactDirectoryPath = artifactDirectoryPath
    }
}

public enum ToolPreCheckDecision: Equatable, Sendable {
    case passThrough
    case requireApproval(riskLevel: ApprovalRiskLevel, reason: String)
}

public enum ToolApprovalEvaluator {
    public static func evaluate(
        _ context: ToolCallContext,
        mode: ApprovalManagementMode,
        nativeSettings: AgyPermissionSettings = AgyPermissionSettings()
    ) -> ToolPreCheckDecision {
        // 1. Notify-only mode never pre-intercepts; Layer 3 stall watchdog handles all terminal waits.
        if mode == .notifyOnly {
            return .passThrough
        }

        let normalizedTool = context.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTool.isEmpty else {
            return .passThrough
        }

        let allowedRoots = buildAllowedRoots(from: context)
        let risk = ApprovalRiskClassifier.classify(
            toolName: context.toolName,
            commandPreview: context.commandPreview,
            targetPath: context.targetPath,
            workspacePaths: allowedRoots,
            cwd: context.cwd,
            bypassSandbox: context.bypassSandbox
        )

        let nativeVerdict = nativeSettings.evaluate(
            toolName: context.toolName,
            commandPreview: context.commandPreview,
            targetPath: context.targetPath,
            targetURL: context.targetURL,
            mcpServer: context.mcpServer,
            mcpTool: context.mcpTool,
            workspacePaths: context.workspacePaths,
            cwd: context.cwd
        )

        // 2. Respect explicit native deny (agy denies immediately) and ask rules.
        if nativeVerdict == .deny {
            return .passThrough
        }
        if nativeVerdict == .ask {
            return .requireApproval(riskLevel: risk, reason: "命中终端权限询问规则")
        }

        // 3. Provably safe internal/meta tools always pass through (ask_question relies on Layer 3 stall alert).
        if ApprovalRiskClassifier.isInternalSafeTool(normalizedTool) {
            return .passThrough
        }

        // 4. Workspace-bounded read-only file/search tools pass through; out-of-workspace reads require approval.
        if ApprovalRiskClassifier.isFileReadTool(normalizedTool) {
            let trimmedPath = context.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmedPath.isEmpty || ApprovalRiskClassifier.isPathInsideRoots(trimmedPath, roots: allowedRoots) {
                return .passThrough
            }
            if nativeVerdict == .allow {
                return .passThrough
            }
            return .requireApproval(riskLevel: .fileAccess, reason: "访问工作区外文件")
        }

        // 5. Explicit native allow bypasses prompt unless BypassSandbox or destructive risk is present.
        if nativeVerdict == .allow && !context.bypassSandbox && risk != .destructive {
            return .passThrough
        }

        // 6. Destructive or file edit/write tools.
        if ApprovalRiskClassifier.isDestructiveTool(normalizedTool) {
            return .requireApproval(riskLevel: .destructive, reason: "删除或破坏性文件操作")
        }

        if ApprovalRiskClassifier.isFileWriteTool(normalizedTool) {
            let trimmedPath = context.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isInsideWorkspace = trimmedPath.isEmpty
                || ApprovalRiskClassifier.isPathInsideRoots(trimmedPath, roots: allowedRoots)
            if mode == .smartManaged
                && (nativeSettings.permissionMode == .acceptEdits || nativeSettings.permissionMode == .auto)
                && isInsideWorkspace {
                return .passThrough
            }
            return .requireApproval(riskLevel: .fileWrite, reason: "文件编辑权限审批")
        }

        // 7. Command tools.
        if ApprovalRiskClassifier.isCommandTool(normalizedTool) {
            if context.bypassSandbox {
                let effectiveRisk: ApprovalRiskLevel = (risk == .destructive || risk == .externalPush)
                    ? risk
                    : .shellCommand
                return .requireApproval(riskLevel: effectiveRisk, reason: "请求跳出沙箱执行命令")
            }
            if risk == .destructive {
                return .requireApproval(riskLevel: .destructive, reason: "高风险破坏性终端命令")
            }
            if risk == .externalPush {
                return .requireApproval(riskLevel: .externalPush, reason: "外部推送或网络发布命令")
            }
            if mode == .strict {
                return .requireApproval(riskLevel: .shellCommand, reason: "终端命令执行审批")
            }
            return .passThrough
        }

        // 8. MCP, URL, and browser tools.
        if ApprovalRiskClassifier.isMCPTool(normalizedTool) {
            return .requireApproval(riskLevel: .externalTool, reason: "调用外部 MCP 工具")
        }
        if ApprovalRiskClassifier.isURLOrBrowserTool(normalizedTool) {
            return .requireApproval(riskLevel: .externalTool, reason: "外部网络或浏览器操作")
        }

        // 9. Inverted safe-list default: any unknown future tool triggers approval automatically.
        let effectiveRisk: ApprovalRiskLevel = (risk == .normal) ? .externalTool : risk
        return .requireApproval(riskLevel: effectiveRisk, reason: "未知工具权限审批")
    }

    public static func mayRequireTerminalConfirmation(
        _ context: ToolCallContext,
        mode: ApprovalManagementMode,
        nativeSettings: AgyPermissionSettings = AgyPermissionSettings()
    ) -> Bool {
        let normalizedTool = context.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTool.isEmpty else {
            return false
        }

        let allowedRoots = buildAllowedRoots(from: context)
        let risk = ApprovalRiskClassifier.classify(
            toolName: context.toolName,
            commandPreview: context.commandPreview,
            targetPath: context.targetPath,
            workspacePaths: allowedRoots,
            cwd: context.cwd,
            bypassSandbox: context.bypassSandbox
        )

        let nativeVerdict = nativeSettings.evaluate(
            toolName: context.toolName,
            commandPreview: context.commandPreview,
            targetPath: context.targetPath,
            targetURL: context.targetURL,
            mcpServer: context.mcpServer,
            mcpTool: context.mcpTool,
            workspacePaths: context.workspacePaths,
            cwd: context.cwd
        )

        if nativeVerdict == .deny {
            return false
        }
        if nativeVerdict == .ask {
            return true
        }

        if ApprovalRiskClassifier.isInteractiveUserPromptTool(normalizedTool) {
            return true
        }
        if ApprovalRiskClassifier.isNonInteractiveSafeTool(normalizedTool) {
            return false
        }

        if ApprovalRiskClassifier.isFileReadTool(normalizedTool) {
            let trimmedPath = context.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmedPath.isEmpty || ApprovalRiskClassifier.isPathInsideRoots(trimmedPath, roots: allowedRoots) {
                return false
            }
            return nativeVerdict != .allow
        }

        if nativeVerdict == .allow && !context.bypassSandbox && risk != .destructive {
            return false
        }

        if ApprovalRiskClassifier.isDestructiveTool(normalizedTool) {
            return true
        }

        if ApprovalRiskClassifier.isFileWriteTool(normalizedTool) {
            let trimmedPath = context.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isInsideWorkspace = trimmedPath.isEmpty
                || ApprovalRiskClassifier.isPathInsideRoots(trimmedPath, roots: allowedRoots)
            if mode != .strict
                && (nativeSettings.permissionMode == .acceptEdits || nativeSettings.permissionMode == .auto)
                && isInsideWorkspace {
                return false
            }
            return true
        }

        if ApprovalRiskClassifier.isCommandTool(normalizedTool) {
            if context.bypassSandbox || risk == .destructive || risk == .externalPush || mode == .strict {
                return true
            }
            return false
        }

        return true
    }

    private static func buildAllowedRoots(from context: ToolCallContext) -> [String] {
        var roots: [String] = []
        for path in context.workspacePaths {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                roots.append(trimmed)
            }
        }
        if let cwd = context.cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !cwd.isEmpty {
            roots.append(cwd)
        }
        if let artifactDir = context.artifactDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !artifactDir.isEmpty {
            roots.append(artifactDir)
        }
        return roots
    }
}
