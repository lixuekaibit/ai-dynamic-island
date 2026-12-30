import AppKit
import Foundation
import IslandCore

@MainActor
public final class WindowFocusActivator {
    public static let preferredTerminalBundleIdentifiers: [String] = [
        "so.stencil.tern",
        "com.mitchellh.ghostty",
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm"
    ]

    public nonisolated static func terminalBundleIdentifier(for terminalApp: String?) -> String? {
        guard let normalized = terminalApp?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !normalized.isEmpty else {
            return nil
        }

        switch normalized {
        case "tern", "so.stencil.tern":
            return "so.stencil.tern"
        case "ghostty":
            return "com.mitchellh.ghostty"
        case "iterm2", "iterm", "iterm.app":
            return "com.googlecode.iterm2"
        case "terminal", "terminal.app", "apple_terminal":
            return "com.apple.Terminal"
        case "warp", "warpterminal":
            return "dev.warp.Warp-Stable"
        case "wezterm":
            return "com.github.wez.wezterm"
        case "kitty":
            return "net.kovidgoyal.kitty"
        case "vs code", "vscode", "visual studio code":
            return "com.microsoft.VSCode"
        default:
            return nil
        }
    }

    public init() {}

    @discardableResult
    public func focus(agent: AgentInstance) -> Bool {
        if let pid = agent.processIdentifier,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           app.activationPolicy == .regular {
            return app.activate()
        }

        if let bundleID = agent.bundleIdentifier,
           let app = bestRunningApplication(bundleIdentifier: bundleID) {
            return app.activate()
        }

        if agent.source == .agyCLI || agent.source == .cliProcess {
            if let mappedBundleID = Self.terminalBundleIdentifier(for: agent.terminalInfo?.terminalApp),
               let app = bestRunningApplication(bundleIdentifier: mappedBundleID) {
                let activated = app.activate()
                focusMultiplexerPaneIfNeeded(agent.terminalInfo)
                return activated
            }

            for terminalBundleID in Self.preferredTerminalBundleIdentifiers {
                if let app = bestRunningApplication(bundleIdentifier: terminalBundleID) {
                    let activated = app.activate()
                    focusMultiplexerPaneIfNeeded(agent.terminalInfo)
                    return activated
                }
            }
        }

        return false
    }

    public nonisolated static func focusArguments(
        for terminalInfo: TerminalSessionInfo?
    ) -> (executableKind: String, arguments: [String])? {
        guard let paneID = terminalInfo?.paneID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !paneID.isEmpty else {
            return nil
        }

        let multiplexer = terminalInfo?.multiplexer?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let terminalApp = terminalInfo?.terminalApp?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if multiplexer == "tern" {
            return (executableKind: "tern", arguments: ["focus", paneID])
        }
        if multiplexer == "zellij" {
            guard let session = terminalInfo?.multiplexerSession?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !session.isEmpty else {
                return nil
            }
            return (executableKind: "zellij", arguments: ["-s", session, "action", "focus-pane-id", paneID])
        }
        if multiplexer == "tmux" {
            let session = terminalInfo?.multiplexerSession?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let session, session.hasPrefix("/") {
                return (executableKind: "tmux", arguments: ["-S", session, "select-pane", "-t", paneID])
            }
            return (executableKind: "tmux", arguments: ["select-pane", "-t", paneID])
        }
        if terminalApp == "tern" || terminalApp == "so.stencil.tern" {
            return (executableKind: "tern", arguments: ["focus", paneID])
        }
        return nil
    }

    private func focusMultiplexerPaneIfNeeded(_ terminalInfo: TerminalSessionInfo?) {
        guard let focusCommand = Self.focusArguments(for: terminalInfo) else {
            return
        }

        Task.detached(priority: .userInitiated) {
            let executable: String?
            switch focusCommand.executableKind {
            case "tern":
                executable = LiveTerminalMetadataResolver.resolveTernExecutable()
            case "zellij":
                executable = LiveTerminalMetadataResolver.resolveZellijExecutable()
            case "tmux":
                executable = LiveTerminalMetadataResolver.resolveTmuxExecutable()
            default:
                executable = nil
            }
            guard let executable else {
                return
            }
            _ = LiveTerminalMetadataResolver.runCommand(
                executable: executable,
                arguments: focusCommand.arguments,
                timeout: LiveTerminalMetadataResolver.defaultCommandTimeout
            )
        }
    }

    private func bestRunningApplication(bundleIdentifier: String) -> NSRunningApplication? {
        let candidates = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }

        return candidates.first(where: { $0.activationPolicy == .regular }) ?? candidates.first
    }
}
